import CodeAnalysis
import Foundation

/// The served store's change feed: a sequence number, the modules each step
/// changed, and the long polls waiting for the next step.
///
/// A step is found, not announced: after a write the server serves, and on
/// every FSEvents change of the store's directory (a `byteripper-cas` run on
/// the server writes there directly), the feed compares each module's
/// fingerprint with the last one it saw. So a change is reported once,
/// whoever made it, and a write that changed nothing is no step.
public actor ChangeFeed {
    public nonisolated let epoch = UUID().uuidString.lowercased()
    public nonisolated let storeID: String

    private let store: ContentStore
    private var fingerprints: [SHA256Digest: SHA256Digest]
    /// The library registry's index as the feed last saw it: a registry change
    /// may come without any module's, when a conflict is taken.
    private var libraryFingerprint: SHA256Digest?
    /// The GUID registry as the feed last saw it.
    private var guidsFingerprint: SHA256Digest?
    /// Each chip's register registry as the feed last saw it.
    private var registerFingerprints: [String: SHA256Digest]
    /// The catalogue's book as the feed last saw it: a link, a device or a
    /// firmware changes it without any module's changing.
    private var catalogueFingerprint: SHA256Digest?
    private(set) var seq = 0
    /// How often the analyses have changed since the feed began: what their
    /// list, made ready, is kept by (`ReadyLists`).
    private var analysesVersion = 0
    /// Both at once, so that they belong together.
    var analyses: (version: Int, fingerprints: [SHA256Digest: SHA256Digest]) { (analysesVersion, fingerprints) }
    /// The modules of each step, and whether the registry changed with them,
    /// oldest first; at most `memory` steps.
    private var steps: [(seq: Int, modules: Set<SHA256Digest>, library: Bool, guids: Bool, registers: Set<String>,
                         catalogue: Bool)] = []
    private let memory: Int
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    public init(store: ContentStore, memory: Int = 1000) throws {
        self.store = store
        self.storeID = try store.identity()
        self.fingerprints = store.fingerprints()
        self.libraryFingerprint = Self.libraryFingerprint(store)
        self.guidsFingerprint = Self.guidsFingerprint(store)
        self.registerFingerprints = Self.registerFingerprints(store)
        self.catalogueFingerprint = Self.catalogueFingerprint(store)
        self.memory = memory
    }

    public var current: Int { seq }

    /// Compare the store with what the feed last saw, and make a step of the
    /// modules that differ.
    @discardableResult
    public func rescan() -> [SHA256Digest] {
        let now = store.fingerprints()
        let changed = Set(now.keys.filter { now[$0] != fingerprints[$0] })
            .union(fingerprints.keys.filter { now[$0] == nil })
        fingerprints = now
        let library = Self.libraryFingerprint(store)
        let libraryChanged = library != libraryFingerprint
        libraryFingerprint = library
        let guids = Self.guidsFingerprint(store)
        let guidsChanged = guids != guidsFingerprint
        guidsFingerprint = guids
        let registers = Self.registerFingerprints(store)
        let chips = Set(registers.keys.filter { registers[$0] != registerFingerprints[$0] })
        registerFingerprints = registers
        let catalogue = Self.catalogueFingerprint(store)
        let catalogueChanged = catalogue != catalogueFingerprint
        catalogueFingerprint = catalogue
        guard !changed.isEmpty || libraryChanged || guidsChanged || !chips.isEmpty || catalogueChanged else { return [] }
        seq += 1
        if !changed.isEmpty { analysesVersion += 1 }
        steps.append((seq, changed, libraryChanged, guidsChanged, chips, catalogueChanged))
        if steps.count > memory { steps.removeFirst(steps.count - memory) }
        let woken = waiters
        waiters.removeAll()
        for continuation in woken.values { continuation.resume() }
        return changed.sorted()
    }

    /// The catalogue's folder changed: a step when the book did, and
    /// nothing else read. A write there — the book, a dump's composition or
    /// finds — never walks the modules, as `rescan` does.
    public func rescanCatalogue() {
        let catalogue = Self.catalogueFingerprint(store)
        guard catalogue != catalogueFingerprint else { return }
        catalogueFingerprint = catalogue
        seq += 1
        steps.append((seq, [], false, false, [], true))
        if steps.count > memory { steps.removeFirst(steps.count - memory) }
        let woken = waiters
        waiters.removeAll()
        for continuation in woken.values { continuation.resume() }
    }

    /// What changed after `since`, waiting up to `wait` seconds for a change
    /// when nothing has yet.
    public func changes(since: Int, epoch: String?, wait: TimeInterval) async -> ServedStoreProtocol.Changes {
        if let answer = answer(since: since, epoch: epoch) { return answer }
        if wait > 0 {
            let id = UUID()
            let timeout = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                await self?.wake(id)
            }
            await withCheckedContinuation { continuation in
                waiters[id] = continuation
            }
            timeout.cancel()
        }
        return answer(since: since, epoch: epoch)
            ?? .init(store: storeID, epoch: self.epoch, seq: seq, modules: [], resync: false)
    }

    private func wake(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume()
    }

    /// An answer when there is one to give now: a resync, or the modules of
    /// the steps after `since`.
    private func answer(since: Int, epoch: String?) -> ServedStoreProtocol.Changes? {
        let oldest = steps.first.map { $0.seq - 1 } ?? seq
        if epoch != self.epoch || since > seq || since < oldest {
            return .init(store: storeID, epoch: self.epoch, seq: seq, modules: [], resync: true)
        }
        guard since < seq else { return nil }
        let after = steps.filter { $0.seq > since }
        let modules = after.reduce(into: Set<SHA256Digest>()) { $0.formUnion($1.modules) }
        let chips = after.reduce(into: Set<String>()) { $0.formUnion($1.registers) }
        return .init(store: storeID, epoch: self.epoch, seq: seq, modules: modules.sorted(), resync: false,
                     library: after.contains(where: \.library) ? true : nil,
                     guids: after.contains(where: \.guids) ? true : nil,
                     registers: chips.isEmpty ? nil : chips.sorted(),
                     catalogue: after.contains(where: \.catalogue) ? true : nil)
    }

    private static func catalogueFingerprint(_ store: ContentStore) -> SHA256Digest? {
        (try? Data(contentsOf: store.catalogURL.appendingPathComponent("book.json"))).map { SHA256Digest(data: $0) }
    }

    private static func guidsFingerprint(_ store: ContentStore) -> SHA256Digest? {
        (try? Data(contentsOf: store.guidsURL.appendingPathComponent("registry.json"))).map { SHA256Digest(data: $0) }
    }

    private static func registerFingerprints(_ store: ContentStore) -> [String: SHA256Digest] {
        var prints: [String: SHA256Digest] = [:]
        for chip in store.registerChips() {
            let url = store.registersURL.appendingPathComponent("\(chip).json")
            if let data = try? Data(contentsOf: url) { prints[chip] = SHA256Digest(data: data) }
        }
        return prints
    }

    private static func libraryFingerprint(_ store: ContentStore) -> SHA256Digest? {
        (try? Data(contentsOf: store.libraryURL.appendingPathComponent("index.json"))).map { SHA256Digest(data: $0) }
    }
}
