import CodeAnalysis
import Foundation
import HTTPService
import PlatformKit

/// The store's operations as routes under `/cas/v1` (`Design/SERVER_PLAN.md`
/// §4). Every write is `ContentStore`'s own call, so what the server refuses
/// is what `byteripper-cas` refuses; after a write the change feed looks for
/// what it changed.
///
/// Not served, on purpose: garbage collection and anything that names a
/// file. Collection runs on the server's own directory, by the person.
public struct CASService: Sendable {
    public let store: ContentStore
    public let feed: ChangeFeed
    let wholeStore = WholeStoreReading()
    let lists = ReadyLists()
    /// The longest a long poll is held, whatever the client asks.
    public var maxWait: TimeInterval = 60
    /// How often `heartbeat` writes; a test's own.
    public var heartbeatInterval = HeartbeatWatch.interval

    public init(store: ContentStore, log: @escaping @Sendable (String) -> Void = { _ in }) throws {
        self.store = store
        self.feed = try ChangeFeed(store: store, log: log)
    }

    /// Whether an `Accept-Encoding` header takes gzip: named, and not `q=0`.
    static func acceptsGzip(_ header: String?) -> Bool {
        guard let header else { return false }
        return header.split(separator: ",").contains { item in
            let fields = item.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard fields.first == "gzip" else { return false }
            return !fields.dropFirst().contains { field in
                field.hasPrefix("q=") && Double(field.dropFirst(2)) == 0
            }
        }
    }

    /// The bytes `HTTPResponse.json` answers with.
    static func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    /// What the app may list for an agent: the account's level, and at the level
    /// that reviews the token's rights (`Design/SERVER_ACCOUNTS.md` §8).
    static func agentTools(_ principal: HTTPPrincipal) -> ServedStoreProtocol.AgentTools {
        guard principal.mayAnalyse else { return .none }
        return principal.allows(.ghidraUse) && principal.allows(.casWrite) ? .review : .reading
    }

    /// Every route names its right (`Design/SERVER_HEADLESS_PLAN.md` §5):
    /// `cas.read` for what only reads, `admin` for what writes the store past
    /// a publish and for what reads all of it (`verify`, `export`).
    ///
    /// `outside` is the public entrance's: a module's own image is not given
    /// (the store keeps it under the hash that names the module, and a request
    /// for it is answered as for an object the store does not have), and the
    /// lists name nobody (`WithoutNames`).
    public func routes(outside: Bool = false) -> HTTPRouter {
        var router = HTTPRouter()
        let prefix = ServedStoreProtocol.prefix
        let store = self.store
        let feed = self.feed
        let maxWait = self.maxWait
        let wholeStore = self.wholeStore
        // Lists of its own, since they are not the same.
        let lists = outside ? ReadyLists() : self.lists
        let heartbeatInterval = self.heartbeatInterval
        // What `hello` says of a module's own bytes, and what the routes do.
        let givesModules = !outside

        router.add("GET", "\(prefix)/hello", access: .rights([.casRead])) { request in
            .json(ServedStoreProtocol.Hello(store: feed.storeID, epoch: feed.epoch, seq: await feed.current,
                                            agentTools: request.principal.map(Self.agentTools),
                                            givesModules: givesModules))
        }

        router.add("GET", "\(prefix)/objects/:sha", access: .rights([.casRead])) { request in
            let digest = try Self.digest(request.parameters["sha"])
            return .bytes(try Self.answer {
                try givesModules ? store.object(digest) : Self.objectButNoImage(digest, in: store)
            })
        }
        router.add("GET", "\(prefix)/objects/:sha/root", access: .rights([.casRead])) { request in
            let digest = try Self.digest(request.parameters["sha"])
            // Only an object the store cut has a root, and an image is not one.
            guard givesModules || !store.isModule(digest) else {
                throw HTTPError(.notFound, "object \(digest.hex) is not cut")
            }
            // The root's own file for a client that takes gzip, as URLSession
            // does and inflates by itself: a large module's root is a third of
            // the size that way, and is compressed only once.
            let gzipped = Self.acceptsGzip(request.headers["accept-encoding"])
            guard let root = try Self.answer({
                gzipped ? try store.gzippedObjectRoot(digest) : try store.objectRoot(digest)
            }) else {
                throw HTTPError(.notFound, "object \(digest.hex) is not cut")
            }
            var response = HTTPResponse.bytes(root)
            response.headers["vary"] = "accept-encoding"
            if gzipped { response.headers["content-encoding"] = "gzip" }
            return response
        }
        // An artifact's code index, made here when the store has none or an
        // outdated one: a reader of the store never makes one itself.
        router.add("GET", "\(prefix)/objects/:sha/index", access: .rights([.casRead])) { request in
            let artifact = try Self.digest(request.parameters["sha"])
            let module = try Self.digest(request.query["module"])
            // Looked up in what the module itself has: whether a store's
            // conflicts name it is a walk of the whole store.
            if outside {
                let served = store.served(module)
                guard served.manifests.contains(where: { $0.artifact.sha256 == artifact })
                        || served.history?.revisions.contains(where: { $0.artifact == artifact }) == true else {
                    throw HTTPError(.notFound, "no analysis of \(module.hex) names \(artifact.hex)")
                }
            }
            let record = try await Self.indexing(store, artifact: artifact, module: module)
            return .json(record)
        }
        // At the public entrance no body is larger than its 1024 names, and the
        // answer has a bound: the largest in use, on 2026-12-28, was 3 MB.
        router.add("POST", "\(prefix)/objects/parts", maxBodyBytes: outside ? 128 << 10 : nil,
                   access: .rights([.casRead])) { request in
            let names = try request.json(ServedStoreProtocol.Parts.self)
            guard names.sha256.count <= ServedStoreProtocol.Parts.limit else {
                throw HTTPError(.unprocessable, "at most \(ServedStoreProtocol.Parts.limit) objects a request")
            }
            var answer = Data()
            for name in names.sha256 {
                var file = Data()
                do {
                    file = try givesModules ? store.gzippedObject(name) : Self.gzippedButNoImage(name, in: store)
                } catch CodeAnalysisError.objectMissing {
                    // Stays empty: the client knows what it lacks.
                }
                guard !outside || answer.count + file.count <= Self.publicParts else {
                    throw HTTPError(.payloadTooLarge, "these objects are more than \(Self.publicParts >> 20) MB: ask for fewer at once")
                }
                answer.append(Data(name.hex.utf8))
                withUnsafeBytes(of: UInt64(file.count).bigEndian) { answer.append(contentsOf: $0) }
                answer.append(file)
            }
            return .bytes(answer)
        }
        // The writes past a publish — an object, an analysis, a revision, the
        // registry, a bundle, a reference — are an administrator's (`Design/SERVER_PLAN.md`
        // stage 2.5): a client makes a revision by publishing through the
        // Ghidra role, which writes the store in this process and takes none
        // of these routes. `cas.write` is left that publish and
        // what else the Ghidra role changes in the store. A reference has no
        // owner to check (`Design/SERVER_ACCOUNTS.md` §8).
        router.add("PUT", "\(prefix)/objects/:sha", access: .rights([.admin])) { request in
            let digest = try Self.digest(request.parameters["sha"])
            guard SHA256Digest(data: request.body) == digest else {
                throw HTTPError(.unprocessable, "the body does not hash to \(digest.hex)")
            }
            try Self.answer { try store.putObject(request.body) }
            return HTTPResponse(.noContent)
        }

        router.add("GET", "\(prefix)/analyses", access: .rights([.casRead])) { request in
            let seen = await feed.analyses
            return try await lists.answer(request, .analyses, version: "\(seen.version)") {
                let (modules, unread) = try Self.answer { try store.servedWhole() }
                // A list goes without a module that cannot be read, or nobody
                // could connect while one is damaged; the feed tells of it when
                // it can be read. A write may not have been scanned yet: kept
                // only when it is what the feed saw.
                if !unread.isEmpty { Task { await feed.missed(unread) } }
                let told = outside ? modules.map(\.withoutNames) : modules
                return .init(data: try Self.encoded(ServedStoreProtocol.Modules(modules: told)),
                             kept: unread.isEmpty && store.fingerprints(of: modules) == seen.fingerprints)
            }
        }
        router.add("GET", "\(prefix)/analyses/:module", access: .rights([.casRead])) { request in
            let module = try Self.digest(request.parameters["module"])
            // An empty module is one that is not there: a mirror deletes its copy.
            let served = try Self.answer { try store.servedWhole(module) }
            return .json(outside ? served.withoutNames : served)
        }
        router.add("POST", "\(prefix)/analyses", access: .rights([.admin])) { request in
            let put = try request.json(ServedStoreProtocol.PutAnalysis.self)
            let manifest = try Self.answer { () -> AnalysisManifest in
                let artifact = try store.object(put.artifact)
                return try store.putAnalysis(
                    module: put.module, recipe: put.recipe, artifact: artifact,
                    source: put.source ?? SourceIdentity(), reading: put.reading,
                    replace: put.replace ?? false, discardReading: put.discardReading ?? false)
            }
            await feed.rescan()
            return .json(manifest)
        }

        router.add("GET", "\(prefix)/reviews/:module", access: .rights([.casRead])) { request in
            let module = try Self.digest(request.parameters["module"])
            guard let history = try Self.answer({ try store.reviewHistory(module: module) }) else {
                throw HTTPError(.notFound, "no review history for \(module.hex)")
            }
            return .json(outside ? history.withoutNames : history)
        }
        router.add("POST", "\(prefix)/reviews/:module", access: .rights([.admin])) { request in
            let module = try Self.digest(request.parameters["module"])
            let record = try request.json(ServedStoreProtocol.RecordRevision.self)
            // Whose it is comes from the token, never from the body.
            let publisher = request.principal.map { RevisionPublisher.agent(of: $0.login, token: $0.name) }
            let history = try Self.answer {
                try store.recordRevision(module: module, reading: record.reading,
                                         artifact: record.artifact, by: record.by, publisher: publisher)
            }
            await feed.rescan()
            return .json(history)
        }

        // The GUID registry (`GuidRegistry`): read whole. The server writes it
        // in its own process; nothing reaches it from outside.
        router.add("GET", "\(prefix)/guids", access: .rights([.casRead])) { request in
            try await lists.answer(request, .guids, version: ReadyLists.stamp(store.guidsURL.appendingPathComponent("registry.json"))) {
                let registry = try Self.answer { try store.guidRegistry() }
                return .init(data: try Self.encoded(outside ? registry.withoutNames : registry))
            }
        }

        // The register registry (`ECRegisterFile`): the chips with their
        // versions and counts, and one chip's file whole. Written only in
        // the server's own process and by `byteripper-cas`.
        router.add("GET", "\(prefix)/registers", access: .rights([.casRead])) { _ in
            .json(try Self.answer { try store.registerSummaries() })
        }
        router.add("GET", "\(prefix)/registers/:chip", access: .rights([.casRead])) { request in
            let chip = request.parameters["chip"] ?? ""
            guard ECRegisterChip.named(chip) != nil else {
                throw HTTPError(.notFound, "no register registry for chip \(chip)")
            }
            let file = try Self.answer { try store.registerFile(chip) }
            return .json(outside ? file.withoutNames : file)
        }

        // The confirmed translations of the descriptions (`Design/TOOL_CONTRACTS.md`
        // §21.5): which there are, without the texts, as the feed saw them
        // last; and one module's with them. The same to everybody: nobody's
        // name is in either, and a draft is as nothing.
        router.add("GET", "\(prefix)/translations", access: .rights([.casRead])) { request in
            let seen = await feed.translationList
            return try await lists.answer(request, .translations, version: "\(seen.version)") {
                .init(data: try Self.encoded(ServedStoreProtocol.Translations(modules: seen.modules)))
            }
        }
        router.add("GET", "\(prefix)/translations/:module", access: .rights([.casRead])) { request in
            let module = try Self.digest(request.parameters["module"])
            do {
                return .json(try store.servedTranslations(of: module))
            } catch {
                // Without the file's place on the server; the feed logs it.
                throw HTTPError(.internalError, "the translations of \(module.hex) cannot be read", code: "store_unreadable")
            }
        }

        // The library registry (`Design/LIBRARY_REGISTRY_PLAN.md`): its index,
        // one entry's history, and a publish's offer.
        router.add("GET", "\(prefix)/library", access: .rights([.casRead])) { request in
            try await lists.answer(request, .library, version: ReadyLists.stamp(store.libraryURL.appendingPathComponent("index.json"))) {
                let index = try Self.answer { try store.libraryIndex() }
                return .init(data: try Self.encoded(outside ? index.withoutNames : index))
            }
        }
        router.add("GET", "\(prefix)/library/history/:id", access: .rights([.casRead])) { request in
            let id = request.parameters["id"] ?? ""
            guard let history = try Self.answer({ try store.libraryHistory(id: id) }) else {
                throw HTTPError(.notFound, "no library entry \(id)")
            }
            return .json(outside ? history.withoutNames : history)
        }
        router.add("GET", "\(prefix)/conflicts", access: .rights([.casRead])) { _ in .json(store.conflicts()) }

        router.add("GET", "\(prefix)/refs", access: .rights([.casRead])) { _ in .json(store.refs()) }
        router.add("PUT", "\(prefix)/refs/:name", access: .rights([.admin])) { request in
            let set = try request.json(ServedStoreProtocol.SetRef.self)
            return .json(try Self.answer { try store.setRef(request.parameters["name"]!, analyses: set.analyses) })
        }
        router.add("DELETE", "\(prefix)/refs/:name", access: .rights([.admin])) { request in
            guard try Self.answer({ try store.removeRef(request.parameters["name"]!) }) else {
                throw HTTPError(.notFound, "no reference \(request.parameters["name"]!)")
            }
            return HTTPResponse(.noContent)
        }

        router.add("POST", "\(prefix)/import", access: .rights([.admin])) { request in
            let report = try Self.withTemporaryFile(in: store, request.body) { url in
                try Self.answer { try store.importBundle(from: url) }
            }
            await feed.rescan()
            return .json(report)
        }
        // The export and the check read every object they are asked for, the
        // whole store if need be, and no client but the command line has a use
        // for them: an administrator's.
        router.add("POST", "\(prefix)/export", access: .rights([.admin])) { request in
            let export = try request.json(ServedStoreProtocol.Export.self)
            return .bytes(try await wholeStore.read("an export") {
                try Self.withTemporaryFile(in: store, nil) { url in
                    try Self.answer { _ = try store.exportBundle(export.keys, to: url) }
                    return try Data(contentsOf: url)
                }
            }, type: "application/zip")
        }

        router.add("GET", "\(prefix)/verify", access: .rights([.admin])) { _ in
            .json(ServedStoreProtocol.Problems(problems: try await wholeStore.read("the check of the store") { store.verify() }))
        }

        router.add("GET", "\(prefix)/changes", access: .rights([.casRead])) { request in
            let since = Int(request.query["since"] ?? "") ?? 0
            let wait = min(TimeInterval(request.query["wait"] ?? "") ?? 0, maxWait)
            var changes = await feed.changes(since: since, epoch: request.query["epoch"], wait: wait)
            changes.agentTools = request.principal.map { Self.agentTools($0).rawValue }
            return .json(changes)
        }

        // Pushed, not asked for: a client that stops hearing it knows the
        // connection is gone, which a long poll says only when it times out.
        router.add("GET", "\(prefix)/heartbeat", access: .rights([.casRead])) { _ in
            .stream(type: "text/event-stream") { client in
                var beat = 0
                while true {
                    beat += 1
                    guard await client.write(Data("data: {\"beat\":\(beat)}\n\n".utf8)) else { return }
                    try? await Task.sleep(nanoseconds: UInt64(heartbeatInterval * 1_000_000_000))
                }
            }
        }
        return router
    }

    // MARK: -

    /// An object, unless it is a module's own image: then it is missing. A hash
    /// that names a module is one. So is any object with a zero byte, for a
    /// module created and not yet published: what the store makes is JSON or
    /// Markdown, which has none.
    static func objectButNoImage(_ digest: SHA256Digest, in store: ContentStore) throws -> Data {
        guard !store.isModule(digest) else { throw CodeAnalysisError.objectMissing(digest.hex) }
        let object = try store.object(digest)
        guard !object.contains(0) else { throw CodeAnalysisError.objectMissing(digest.hex) }
        return object
    }

    /// The same, compressed.
    static func gzippedButNoImage(_ digest: SHA256Digest, in store: ContentStore) throws -> Data {
        guard !store.isModule(digest) else { throw CodeAnalysisError.objectMissing(digest.hex) }
        return try store.gzippedObject(digest) { !$0.contains(0) }
    }

    /// The most `objects/parts` answers at the public entrance.
    static let publicParts = 16 << 20

    static func digest(_ text: String?) throws -> SHA256Digest {
        guard let text, let digest = SHA256Digest(hex: text) else {
            throw HTTPError(.badRequest, "\(text ?? "nothing") is not a SHA-256")
        }
        return digest
    }

    /// An artifact's code index, made off the server's tasks — it reads
    /// every function — and once at a time for one artifact: readers asking
    /// together wait for the same making.
    static func indexing(_ store: ContentStore, artifact: SHA256Digest,
                         module: SHA256Digest) async throws -> CodeIndexRecord {
        try await IndexMaking.shared.make("\(artifact.hex)-\(module.hex)") {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try answer { try store.codeIndex(of: artifact, module: module) } })
                }
            }
        }
    }

    /// The store's refusal as the HTTP status a client acts on.
    @discardableResult
    static func answer<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as CodeAnalysisError {
            switch error {
            case .objectMissing, .analysisMissing:
                throw HTTPError(.notFound, error.description)
            case .analysisMismatch, .indexVersion:
                throw HTTPError(.conflict, error.description)
            case .invalidDigest, .invalidName, .invalidRecipe, .bundleInvalid:
                throw HTTPError(.badRequest, error.description)
            case .objectCorrupt, .objectUnreadable, .io:
                throw HTTPError(.internalError, error.description)
            case .storeUnreadable:
                throw HTTPError(.internalError, error.description, code: "store_unreadable")
            }
        }
    }

    /// A bundle is a zip the store reads from and writes to a file; the file
    /// lives in the store's own `tmp/` for the length of one call.
    static func withTemporaryFile<T>(in store: ContentStore, _ contents: Data?,
                                     _ body: (URL) throws -> T) throws -> T {
        let url = store.tmpURL.appendingPathComponent("served-\(UUID().uuidString).zip")
        try FileManager.default.createDirectory(at: store.tmpURL, withIntermediateDirectories: true)
        if let contents { try contents.write(to: url) }
        defer { try? FileManager.default.removeItem(at: url) }
        return try body(url)
    }
}

/// The code indexes being made, by artifact and the module asked with.
actor IndexMaking {
    static let shared = IndexMaking()
    private var making: [String: Task<CodeIndexRecord, Error>] = [:]

    func make(_ artifact: String,
              _ body: @escaping @Sendable () async throws -> CodeIndexRecord) async throws -> CodeIndexRecord {
        if let running = making[artifact] { return try await running.value }
        let task = Task { try await body() }
        making[artifact] = task
        defer { making[artifact] = nil }
        return try await task.value
    }
}

/// The calls that read every object of the store, one at a time
/// (`Design/TOOL_CONTRACTS.md` M14 rule 6): another is refused as busy at once.
actor WholeStoreReading {
    private var running: (what: String, since: Date)?

    func read<T: Sendable>(_ what: String, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        if let running {
            throw HTTPError(.unavailable, "\(running.what) has been running since "
                + "\(ISO8601DateFormatter().string(from: running.since)): it reads the whole store, and one such call runs "
                + "at a time. Nothing was read; send the same call again")
        }
        running = (what, Date())
        defer {
            running = nil
            Platform.giveBackFreedMemory()
        }
        return try await Task.detached { try body() }.value
    }
}
