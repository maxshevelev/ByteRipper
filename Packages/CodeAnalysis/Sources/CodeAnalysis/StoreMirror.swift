import Foundation

/// A local copy of a served store, which the app reads as it reads its own
/// (`Design/SERVER_PLAN.md` §5).
///
/// The mirror is a `ContentStore` in a directory of its own, named by the
/// served store's identity. Manifests and histories are copied as the server
/// decided them; objects are fetched the first time something reads them and
/// kept, since they never change: of a cut artifact its root, and of its
/// functions those something asked for. Every copy is an ordinary atomic write in
/// `analyses/` or `reviews/`, so the FSEvents stream the app already follows
/// announces a change on the server like a local one.
public actor StoreMirror {
    public nonisolated let remote: RemoteStore
    public nonisolated let mirrorsRoot: URL

    private var mirror: ContentStore?
    private var storeID: String?
    private var epoch: String?
    private var seq = 0
    /// Told the server's word on what an agent may be given
    /// (`ServedStoreProtocol.AgentTools`) as each answer brings it, before
    /// anything is copied; nil from a server that predates it.
    private let agentTools: @Sendable (String?) async -> Void

    /// - Parameter mirrorsRoot: the folder holding one mirror per served
    ///   store; `CodeAnalysisPaths.mirrorsRoot` for the app.
    public init(remote: RemoteStore, mirrorsRoot: URL,
                agentTools: @escaping @Sendable (String?) async -> Void = { _ in }) {
        self.agentTools = agentTools
        self.remote = remote
        self.mirrorsRoot = mirrorsRoot
    }

    public static func root(of storeID: String, in mirrorsRoot: URL) -> URL {
        mirrorsRoot.appendingPathComponent(storeID, isDirectory: true)
    }

    /// The mirror, made current: read the server's hello, open the mirror
    /// directory for its store and copy every module.
    @discardableResult
    public func connect() async throws -> ContentStore {
        let hello = try await remote.hello()
        await agentTools(hello.agentTools)
        let store = try open(hello.store)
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

    /// Wait up to `wait` seconds for the server to change, and copy what
    /// changed. Returns the modules copied.
    @discardableResult
    public func follow(wait: Int = 25) async throws -> [SHA256Digest] {
        catalogueMayHaveChanged = false
        guard let store = mirror, let epoch else {
            try await connect()
            catalogueMayHaveChanged = true
            return []
        }
        let changes = try await remote.changes(since: seq, epoch: epoch, wait: wait)
        if let word = changes.agentTools { await agentTools(word) }
        guard changes.store == storeID else {
            // The server now serves another store: start over in its mirror.
            try await connect()
            catalogueMayHaveChanged = true
            return []
        }
        if changes.resync || changes.epoch != epoch {
            try await syncAll(into: store)
            self.epoch = changes.epoch
            seq = changes.seq
            catalogueMayHaveChanged = true
            return []
        }
        catalogueMayHaveChanged = changes.catalogue == true || !changes.modules.isEmpty
        for module in changes.modules {
            try store.mirror(try await remote.module(module))
        }
        if changes.library == true {
            try store.mirrorLibrary(try await remote.libraryIndex())
        }
        if changes.guids == true {
            try store.mirrorGuids(try await remote.guidRegistry())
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
                                                index: { try remote.codeIndexBlocking(of: $0, module: $1) }),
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
        if let mirror, storeID == id { return mirror }
        let store = try ContentStore(root: try register(storeID: id))
        mirror = store
        storeID = id
        epoch = nil
        seq = 0
        return store
    }

    private func syncAll(into store: ContentStore) async throws {
        let served = try await remote.modules()
        let names = Set(served.map(\.module))
        for module in served {
            try store.mirror(module)
        }
        for module in store.modules() where !names.contains(module) {
            try store.mirror(ServedModule(module: module, manifests: [], history: nil))
        }
        // A server from before the registry has no route for it: its mirror
        // simply has no registry.
        // Any other failure is this sync's: the links would have no text, and
        // nothing would ask for the registry again.
        do {
            try store.mirrorLibrary(try await remote.libraryIndex())
        } catch RemoteStore.Failure.refused(status: 404, _, _) {}
        // Nor one before the GUID registry.
        if let registry = try? await remote.guidRegistry() {
            try store.mirrorGuids(registry)
        }
        // Nor one before the register registry.
        if let chips = try? await remote.registerChips() {
            for chip in chips {
                if let file = try? await remote.registerFile(chip.chip) {
                    try store.mirrorRegisters(file)
                }
            }
        }
    }
}
