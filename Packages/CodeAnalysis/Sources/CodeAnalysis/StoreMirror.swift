import Foundation

/// A local copy of a served store, which the app reads as it reads its own
/// (`Design/SERVER_PLAN.md` §5).
///
/// The mirror is a `ContentStore` in a directory of its own, named by the
/// served store's identity. Manifests and histories are copied as the server
/// decided them; objects are fetched the first time something reads them and
/// kept, since they never change: of a cut artifact its root, and of its
/// functions those something asked for. A module's copy is an ordinary atomic
/// write in `analyses/` or `reviews/`, so the FSEvents stream the app already
/// follows announces a change on the server like a local one. The registries and
/// the translations (`served-translations/`) lie elsewhere, and that stream
/// says nothing of them.
public actor StoreMirror {
    public nonisolated let remote: RemoteStore
    public nonisolated let mirrorsRoot: URL

    private var mirror: ContentStore?
    private var storeID: String?
    private var epoch: String?
    private var seq = 0
    /// The tags of the lists the mirror holds as the server gave them, so that
    /// connecting again reads only what is new. Kept in the mirror for the next
    /// run of the same `writer`: another build may keep more of a list than the
    /// one that wrote the mirror, and reads it whole. They count only while the
    /// file there is this writer's: two builds may run on one mirror, and what
    /// the other wrote is not what these name.
    private var tags: [String: String] = [:]
    private let writer: String?

    private struct KeptTags: Codable {
        var writer: String
        var tags: [String: String]
    }

    static let tagsFile = "served-tags.json"

    private func tagsURL(_ root: URL) -> URL { root.appendingPathComponent(Self.tagsFile, isDirectory: false) }

    /// The tags this writer left in the mirror; nil where the file is not its own.
    private func keptTags(in root: URL) -> [String: String]? {
        guard let writer, let data = try? Data(contentsOf: tagsURL(root)),
              let kept = try? JSONDecoder().decode(KeptTags.self, from: data), kept.writer == writer else { return nil }
        return kept.tags
    }

    /// The tags to go on with in a mirror just opened. A file that is not this
    /// writer's goes before anything is written beside it.
    private func takeTags(in root: URL) throws -> [String: String] {
        if let kept = keptTags(in: root) { return kept }
        try removeTags(in: root)
        return [:]
    }

    private func removeTags(in root: URL) throws {
        let url = tagsURL(root)
        do { try FileManager.default.removeItem(at: url) } catch {
            if FileManager.default.fileExists(atPath: url.path) { throw error }
        }
    }

    /// Drops the tags in memory once another writer has taken the mirror over.
    private func dropTagsNotOurs() -> Bool {
        guard writer != nil, let mirror, keptTags(in: mirror.root) == nil else { return false }
        tags = [:]
        return true
    }

    /// A list's tag, kept at once: none before the list is written and its own
    /// after, so that a copy cut short is read again.
    private func setTag(_ tag: String?, of list: String) throws {
        let lost = dropTagsNotOurs()
        guard lost || tags[list] != tag else { return }
        tags[list] = tag
        guard let writer, let mirror else { return }
        do {
            try JSONEncoder().encode(KeptTags(writer: writer, tags: tags)).write(to: tagsURL(mirror.root), options: .atomic)
        } catch {
            // An older word left there would pass for this one's.
            try removeTags(in: mirror.root)
        }
    }

    /// Told the server's word on what an agent may be given
    /// (`ServedStoreProtocol.AgentTools`) as each answer brings it, before
    /// anything is copied; nil from a server that predates it.
    private let agentTools: @Sendable (String?) async -> Void

    /// Told whether the server gives a module's own bytes, as each `hello`
    /// brings it, before anything is copied; nil from a server that predates
    /// the word.
    private let givesModules: @Sendable (Bool?) async -> Void

    /// - Parameter mirrorsRoot: the folder holding one mirror per served
    ///   store; `CodeAnalysisPaths.mirrorsRoot` for the app.
    /// - Parameter writer: names the build that writes the mirror; nil keeps no
    ///   tags for the next run.
    public init(remote: RemoteStore, mirrorsRoot: URL, writer: String? = nil,
                agentTools: @escaping @Sendable (String?) async -> Void = { _ in },
                givesModules: @escaping @Sendable (Bool?) async -> Void = { _ in }) {
        self.givesModules = givesModules
        self.agentTools = agentTools
        self.writer = writer
        self.remote = remote
        self.mirrorsRoot = mirrorsRoot
    }

    public static func root(of storeID: String, in mirrorsRoot: URL) -> URL {
        mirrorsRoot.appendingPathComponent(storeID, isDirectory: true)
    }

    /// The mirror, made current: read the server's hello, open the mirror
    /// directory for its store and copy every module. `answered` is told the
    /// store's id once the server has taken the token, before the copying.
    @discardableResult
    public func connect(answered: @Sendable (String) async -> Void = { _ in }) async throws -> ContentStore {
        let hello = try await remote.hello()
        await agentTools(hello.agentTools)
        await givesModules(hello.givesModules)
        // Given up meanwhile for another server: its store may be the same one,
        // and must go on asking that other.
        try Task.checkCancellation()
        let store = try open(hello.store)
        await answered(hello.store)
        try await syncAll(into: store)
        epoch = hello.epoch
        seq = hello.seq
        return store
    }

    /// The mirror of the store this one last connected to, without the
    /// network: what the app reads while the server is out of reach.
    public func offline(storeID: String) throws -> ContentStore {
        try open(storeID)
    }

    /// Whether the last `follow` may have changed the server's catalogue:
    /// its book changed, a module changed (its review level, its revision),
    /// or the mirror was copied again from the start.
    public private(set) var catalogueMayHaveChanged = false

    /// Whether the last `follow` copied the translations' list, or copied
    /// everything again: a description on screen may have another text now.
    public private(set) var translationsMayHaveChanged = false

    /// Wait up to `wait` seconds for the server to change, and copy what
    /// changed. Returns the modules copied.
    @discardableResult
    public func follow(wait: Int = 25) async throws -> [SHA256Digest] {
        catalogueMayHaveChanged = false
        translationsMayHaveChanged = false
        guard let store = mirror, let epoch else {
            try await connect()
            catalogueMayHaveChanged = true
            translationsMayHaveChanged = true
            return []
        }
        let changes = try await remote.changes(since: seq, epoch: epoch, wait: wait)
        if let word = changes.agentTools { await agentTools(word) }
        guard changes.store == storeID else {
            // The server now serves another store: start over in its mirror.
            try await connect()
            catalogueMayHaveChanged = true
            translationsMayHaveChanged = true
            return []
        }
        if changes.resync || changes.epoch != epoch {
            // Another epoch is a server started anew, maybe another build.
            if changes.epoch != epoch { await givesModules(try await remote.hello().givesModules) }
            try await syncAll(into: store)
            self.epoch = changes.epoch
            seq = changes.seq
            catalogueMayHaveChanged = true
            translationsMayHaveChanged = true
            return []
        }
        catalogueMayHaveChanged = changes.catalogue == true || !changes.modules.isEmpty
        if !changes.modules.isEmpty { try setTag(nil, of: "analyses") }
        for module in changes.modules {
            try store.mirror(try await remote.module(module))
        }
        if changes.library == true { try await copyLibrary(into: store) }
        if changes.guids == true { try await copyGuids(into: store) }
        if changes.translations == true {
            try await copyTranslations(into: store)
            translationsMayHaveChanged = true
        }
        for chip in changes.registers ?? [] {
            try store.mirrorRegisters(try await remote.registerFile(chip))
        }
        seq = changes.seq
        return changes.modules
    }

    /// Copy these modules as the server holds them now — after a write whose
    /// result the feed may not report, such as a bundle the server left as
    /// it was.
    public func refresh(_ modules: [SHA256Digest]) async throws {
        guard let store = mirror else { return }
        try setTag(nil, of: "analyses")
        for module in Set(modules) {
            try store.mirror(try await remote.module(module))
        }
    }

    /// The served store this mirror copies, once it has connected or opened.
    public var servedStoreID: String? { storeID }

    /// Drop the objects no mirrored manifest or history names.
    public func collectGarbage() throws {
        guard var store = mirror else { return }
        store.mirrorsOffline = true
        store.objectSource = nil
        _ = try store.collectGarbage(dryRun: false)
    }

    // MARK: -

    /// Makes the mirror of `id` a mirror for whoever opens it by its root,
    /// before any connection: what it lacks is asked of the server. Without
    /// it the folder would be read as a store of this machine's own, which
    /// makes what it lacks itself. Returns the mirror's root.
    @discardableResult
    public nonisolated func register(storeID id: String) throws -> URL {
        guard SafeName.isSafe(id) else { throw CodeAnalysisError.invalidName(id) }
        let root = Self.root(of: id, in: mirrorsRoot)
        let remote = self.remote
        // Registered, not only set: the app opens the store by its root in
        // many places, and each of them must fetch what the mirror lacks.
        ContentStore.register(objectSource: { try remote.objectBlocking($0) }, forRoot: root)
        ContentStore.register(partSource: .init(root: { try remote.objectRootBlocking($0) },
                                                files: { try remote.gzippedObjectsBlocking($0) },
                                                index: { try remote.codeIndexBlocking(of: $0, module: $1) },
                                              translations: { try remote.translationsBlocking(of: $0) }),
                              forRoot: root)
        return root
    }

    /// The copy of the store `id` already here, to be read with no server to
    /// ask: what it lacks is missing, and is not made here as a store of this
    /// machine's own would. Nil when there is no copy.
    public static func copy(of id: String, in mirrorsRoot: URL) -> URL? {
        guard SafeName.isSafe(id) else { return nil }
        let root = root(of: id, in: mirrorsRoot)
        guard FileManager.default.fileExists(atPath: root.path) else { return nil }
        ContentStore.register(objectSource: { throw CodeAnalysisError.objectMissing($0.hex) }, forRoot: root)
        ContentStore.register(partSource: .init(root: { _ in nil }, files: { _ in [:] }, index: { digest, _ in
            throw CodeAnalysisError.objectMissing(digest.hex)
        }), forRoot: root)
        return root
    }

    private func open(_ id: String) throws -> ContentStore {
        if let mirror, storeID == id {
            // Deleted while the app runs: all of it is copied again.
            if !FileManager.default.fileExists(atPath: mirror.root.path) { tags = [:] }
            return mirror
        }
        let store = try ContentStore(root: try register(storeID: id))
        let kept = try takeTags(in: store.root)
        mirror = store
        storeID = id
        epoch = nil
        seq = 0
        tags = kept
        return store
    }

    /// Asks for a list and copies it, when it is not the one copied last. The
    /// tag is kept once all of it is copied.
    private func copy<T: Decodable & Sendable>(_ list: String, _ write: (T) throws -> Void) async throws {
        let asked = storeID
        _ = dropTagsNotOurs()
        let (value, tag): (T?, String?) = try await remote.list(list, unless: tags[list])
        // Another store was opened meanwhile: the answer is not of this one.
        guard storeID == asked else { throw CancellationError() }
        guard let value else { return }
        try setTag(nil, of: list)
        try write(value)
        // Another build wrote meanwhile: the list is read once more next time.
        if dropTagsNotOurs() { return }
        try setTag(tag, of: list)
    }

    private func copyLibrary(into store: ContentStore) async throws {
        try await copy("library") { (index: LibraryIndex) in try store.mirrorLibrary(index) }
    }

    private func copyGuids(into store: ContentStore) async throws {
        try await copy("guids") { (registry: GuidRegistry) in try store.mirrorGuids(registry) }
    }

    private func copyTranslations(into store: ContentStore) async throws {
        try await copy("translations") { (list: ServedStoreProtocol.Translations) in try store.mirrorTranslations(list) }
    }

    private func syncAll(into store: ContentStore) async throws {
        try await copy("analyses") { (served: ServedStoreProtocol.Modules) in
            let names = Set(served.modules.map(\.module))
            for module in served.modules {
                try store.mirror(module)
            }
            for module in store.modules() where !names.contains(module) {
                try store.mirror(ServedModule(module: module, manifests: [], history: nil))
            }
        }
        // A server from before the registry has no route for it: its mirror
        // simply has no registry.
        // Any other failure is this sync's: the links would have no text, and
        // nothing would ask for the registry again.
        do {
            try await copyLibrary(into: store)
        } catch RemoteStore.Failure.refused(status: 404, _, _) {}
        // Nor one before the GUID registry.
        do {
            try await copyGuids(into: store)
        } catch RemoteStore.Failure.refused(status: 404, _, _) {}
        // Nor one before the translations: a copy of a newer one keeps none.
        do {
            try await copyTranslations(into: store)
        } catch RemoteStore.Failure.refused(status: 404, _, _) {
            // The same list from a newer build later is one to read again.
            try setTag(nil, of: "translations")
            try store.mirrorTranslations(.init(modules: []))
        }
        // Nor one before the register registry.
        do {
            for chip in try await remote.registerChips() {
                try store.mirrorRegisters(try await remote.registerFile(chip.chip))
            }
        } catch RemoteStore.Failure.refused(status: 404, _, _) {}
    }
}
