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
///
/// What is there and cannot be read has not changed: it keeps its last
/// fingerprint, and the feed looks again by itself, soon at first and then
/// ever more seldom. A translation is the exception: a record that cannot be
/// read may be one just withdrawn, so it is served no longer until it can be.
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
    /// Each translation's record as the feed last read it, by which file it
    /// was: only one that was written is read again.
    private var translationRecords: [SHA256Digest: Translated]
    /// What readers get of the translations, as the feed last told of them.
    private(set) var translations: [ServedTranslations]
    /// How often that has changed, for their list as `analysesVersion` is.
    private var translationsVersion = 0
    /// Both at once, so that they belong together.
    var translationList: (version: Int, modules: [ServedTranslations]) { (translationsVersion, translations) }
    private(set) var seq = 0
    /// How often the analyses have changed since the feed began: what their
    /// list, made ready, is kept by (`ReadyLists`).
    private var analysesVersion = 0
    /// Both at once, so that they belong together.
    var analyses: (version: Int, fingerprints: [SHA256Digest: SHA256Digest]) { (analysesVersion, fingerprints) }
    /// The modules of each step, and whether the registry changed with them,
    /// oldest first; at most `memory` steps.
    private var steps: [(seq: Int, modules: Set<SHA256Digest>, library: Bool, guids: Bool, registers: Set<String>,
                         catalogue: Bool, translations: Bool)] = []
    private let memory: Int
    private let log: @Sendable (String) -> Void
    /// What could not be read the last time, by module or by file.
    private var unread: Set<SHA256Digest> = []
    private var unreadFiles: [String: String] = [:]
    /// The next look at it, and how long the one after that waits.
    private var retry: Task<Void, Never>?
    private let firstRetry: TimeInterval
    private var retryAfter: TimeInterval
    static let longestRetry: TimeInterval = 300
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    public init(store: ContentStore, memory: Int = 1000, firstRetry: TimeInterval = 1,
                log: @escaping @Sendable (String) -> Void = { _ in }) throws {
        self.store = store
        self.storeID = try store.identity()
        self.memory = memory
        self.log = log
        self.firstRetry = firstRetry
        self.retryAfter = firstRetry
        let seen = Self.look(at: store, last: Seen())
        self.fingerprints = seen.modules
        self.libraryFingerprint = seen.library
        self.guidsFingerprint = seen.guids
        self.registerFingerprints = seen.registers
        self.catalogueFingerprint = seen.catalogue
        self.translationRecords = seen.translations
        self.translations = Self.served(seen.translations)
        guard !seen.failures.isEmpty else { return }
        self.unread = seen.unread
        self.unreadFiles = seen.failures
        for (what, why) in seen.failures.sorted(by: { $0.key < $1.key }) { log("cannot read \(what) of the store: \(why)") }
        Task { await self.lookAgainSoon() }
    }

    public var current: Int { seq }

    /// Compare the store with what the feed last saw, and make a step of the
    /// modules that differ.
    @discardableResult
    public func rescan() -> [SHA256Digest] {
        let now = Self.look(at: store, last: Seen(modules: fingerprints, library: libraryFingerprint, guids: guidsFingerprint,
                                                  registers: registerFingerprints, catalogue: catalogueFingerprint,
                                                  translations: translationRecords, unread: unread))
        // One that can be read again is told as changed even where it is not:
        // a list given meanwhile was without it.
        let changed = Set(now.modules.keys.filter { now.modules[$0] != fingerprints[$0] })
            .union(fingerprints.keys.filter { now.modules[$0] == nil })
            .union(unread.subtracting(now.unread))
        fingerprints = now.modules
        unread = now.unread
        let libraryChanged = now.library != libraryFingerprint
        libraryFingerprint = now.library
        let guidsChanged = now.guids != guidsFingerprint
        guidsFingerprint = now.guids
        let chips = Set(now.registers.keys.filter { now.registers[$0] != registerFingerprints[$0] })
        registerFingerprints = now.registers
        let catalogueChanged = now.catalogue != catalogueFingerprint
        catalogueFingerprint = now.catalogue
        let translationsChanged = take(now.translations)
        settle(now.failures)
        guard !changed.isEmpty || libraryChanged || guidsChanged || !chips.isEmpty || catalogueChanged
                || translationsChanged else { return [] }
        if !changed.isEmpty { analysesVersion += 1 }
        step(changed, library: libraryChanged, guids: guidsChanged, registers: chips, catalogue: catalogueChanged,
             translations: translationsChanged)
        return changed.sorted()
    }

    /// The catalogue's folder changed: a step when the book did, and
    /// nothing else read. A write there — the book, a dump's composition or
    /// finds — never walks the modules, as `rescan` does.
    public func rescanCatalogue() {
        let catalogue: SHA256Digest?
        do {
            catalogue = try Self.print(store.catalogURL.appendingPathComponent("book.json"))
        } catch {
            settle(unreadFiles.merging(["catalog": "\(error)"]) { $1 })
            return
        }
        guard catalogue != catalogueFingerprint else { return }
        catalogueFingerprint = catalogue
        step([], catalogue: true)
    }

    /// The translations' folder changed: a step when what readers get did. A
    /// draft is none, and wakes nobody.
    public func rescanTranslations() {
        var failures: [String: String] = [:]
        let changed = take(Self.translations(in: store, last: translationRecords, failures: &failures))
        if !failures.isEmpty { settle(unreadFiles.merging(failures) { $1 }) }
        if changed { step([], translations: true) }
    }

    private func take(_ records: [SHA256Digest: Translated]) -> Bool {
        translationRecords = records
        let now = Self.served(records)
        guard now != translations else { return false }
        translations = now
        translationsVersion += 1
        return true
    }

    /// A list was given without these, which could not be read: they are looked
    /// at again and told of when they can be, though the feed itself saw no
    /// failure.
    func missed(_ modules: [SHA256Digest: String]) {
        guard !modules.isEmpty else { return }
        unread.formUnion(modules.keys)
        settle(unreadFiles.merging(modules.map { ("module \($0.key.hex)", $0.value) }) { $1 })
    }

    private func step(_ modules: Set<SHA256Digest>, library: Bool = false, guids: Bool = false,
                      registers: Set<String> = [], catalogue: Bool = false, translations: Bool = false) {
        seq += 1
        steps.append((seq, modules, library, guids, registers, catalogue, translations))
        if steps.count > memory { steps.removeFirst(steps.count - memory) }
        let woken = waiters
        waiters.removeAll()
        for continuation in woken.values { continuation.resume() }
    }

    // MARK: - What cannot be read

    /// Each failure is logged once while it lasts.
    private func settle(_ failures: [String: String]) {
        for (what, why) in failures.sorted(by: { $0.key < $1.key }) where unreadFiles[what] == nil {
            log("cannot read \(what) of the store: \(why)")
        }
        let new = failures.keys.contains { unreadFiles[$0] == nil }
        unreadFiles = failures
        if new || failures.isEmpty { retryAfter = firstRetry }
        guard !failures.isEmpty else {
            retry?.cancel()
            retry = nil
            return
        }
        lookAgainSoon()
    }

    private func lookAgainSoon() {
        guard retry == nil, !unreadFiles.isEmpty else { return }
        let wait = retryAfter
        retryAfter = min(wait * 2, Self.longestRetry)
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.lookAgain()
        }
    }

    private func lookAgain() {
        retry = nil
        rescan()
    }

    private struct Seen {
        var modules: [SHA256Digest: SHA256Digest] = [:]
        var library: SHA256Digest?
        var guids: SHA256Digest?
        var registers: [String: SHA256Digest] = [:]
        var catalogue: SHA256Digest?
        var translations: [SHA256Digest: Translated] = [:]
        var unread: Set<SHA256Digest> = []
        var failures: [String: String] = [:]
    }

    /// The store as it is now, and as it was `last` where it cannot be read.
    private static func look(at store: ContentStore, last: Seen) -> Seen {
        var seen = Seen()
        func reading<T>(_ what: String, or last: T, _ read: () throws -> T) -> T {
            do { return try read() } catch {
                seen.failures[what] = "\(error)"
                return last
            }
        }
        do {
            let (modules, unread) = try store.servedWhole()
            seen.modules = store.fingerprints(of: modules)
            for (module, why) in unread {
                seen.modules[module] = last.modules[module]
                seen.failures["module \(module.hex)"] = why
                seen.unread.insert(module)
            }
        } catch {
            // Those that could not be read before are no more readable now.
            seen.modules = last.modules
            seen.unread = last.unread
            seen.failures["modules"] = "\(error)"
        }
        seen.library = reading("library", or: last.library) { try print(store.libraryURL.appendingPathComponent("index.json")) }
        seen.guids = reading("guids", or: last.guids) { try print(store.guidsURL.appendingPathComponent("registry.json")) }
        seen.catalogue = reading("catalog", or: last.catalogue) { try print(store.catalogURL.appendingPathComponent("book.json")) }
        seen.translations = translations(in: store, last: last.translations, failures: &seen.failures)
        let names = reading("registers", or: nil) { () -> [String]? in try ContentStore.namesPresent(in: store.registersURL) }
        guard let names else {
            seen.registers = last.registers
            return seen
        }
        for name in names where name.hasSuffix(".json") {
            let chip = String(name.dropLast(5))
            guard ECRegisterChip.named(chip) != nil else { continue }
            seen.registers[chip] = reading("registers of \(chip)", or: last.registers[chip]) {
                try print(store.registersURL.appendingPathComponent(name))
            }
        }
        return seen
    }

    /// A record by the file it was read from.
    private struct Translated {
        var file: String
        var served: ServedTranslations
    }

    /// One that cannot be read is left out, and so is told of again when it
    /// can be: until then readers have the English.
    private static func translations(in store: ContentStore, last: [SHA256Digest: Translated],
                                     failures: inout [String: String]) -> [SHA256Digest: Translated] {
        let names: [String]
        do { names = try ContentStore.namesPresent(in: store.translationsURL) } catch {
            failures["translations"] = "\(error)"
            return last
        }
        var records: [SHA256Digest: Translated] = [:]
        for name in names where name.hasSuffix(".json") {
            guard let module = SHA256Digest(hex: String(name.dropLast(5))) else { continue }
            // Taken before the read: a write in between is read the next time.
            let file = ReadyLists.stamp(store.translationsURL.appendingPathComponent(name))
            if let held = last[module], held.file == file { records[module] = held; continue }
            do {
                records[module] = Translated(file: file, served: try store.servedTranslations(of: module, texts: false))
            } catch {
                failures["translations/\(name)"] = "\(error)"
            }
        }
        return records
    }

    private static func served(_ records: [SHA256Digest: Translated]) -> [ServedTranslations] {
        records.values.map(\.served).filter { !$0.languages.isEmpty }.sorted { $0.module < $1.module }
    }

    private static func print(_ url: URL) throws -> SHA256Digest? {
        try ContentStore.bytesPresent(at: url).map { SHA256Digest(data: $0) }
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
                     catalogue: after.contains(where: \.catalogue) ? true : nil,
                     translations: after.contains(where: \.translations) ? true : nil)
    }
}
