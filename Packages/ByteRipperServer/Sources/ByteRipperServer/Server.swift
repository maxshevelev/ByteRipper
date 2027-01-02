import AgentKit
import CASService
import CodeAnalysis
import DumpHost
import Foundation
import GhidraHost
import HTTPService
import PlatformKit
import ServerAuth
import ServerDatabase
import ServerConsole
import ServerMCP

/// The running server: its roles' routes on one listener, behind the tokens
/// of `tokens.json`, and the documents its local MCP serves on a socket.
@MainActor
public final class Server {
    public let configuration: ServerConfiguration
    private let log: @Sendable (String) -> Void
    private var servers: [HTTPServer] = []
    private var watcher: CodeStoreWatcher?
    /// The catalogue's folder: the console and the tools change the book
    /// there, and the feed reports it to the app's catalogue.
    private var catalogueWatcher: CodeStoreWatcher?
    /// The translations' folder: a text confirmed there reaches the readers.
    private var translationsWatcher: CodeStoreWatcher?
    private var tokens: TokenStore?
    public private(set) var cas: CASService?
    public private(set) var ghidra: GhidraHost?
    /// The dumps the local MCP answers over (`Design/SERVER_HEADLESS_PLAN.md` §6).
    public private(set) var documents: DocumentRegistry?
    private var opening: Task<Void, Never>?
    /// The catalogue's walk of the held dumps; nil without the Ghidra role.
    public private(set) var catalogWalk: ServerCatalogWalk?
    public private(set) var mcp: MCPSocket?
    /// The REST clients the console's Activity lists, per token.
    public let rest = RESTActivity()
    /// When `start` began, and the addresses it bound: the console's Status.
    private var started = Date()
    private var bound: [String] = []
    /// Publishes, leases, and this server's starts and stops, for the
    /// console's Activity page: kept with the store, nil without the CAS role.
    public private(set) var events: ActivityLog?
    private var backups: Task<Void, Never>?
    private var looks: Task<Void, Never>?
    /// What accounts used at the public entrance, and what they may.
    private var entrance: EntranceBook?
    private var counts: Task<Void, Never>?
    /// Who came there.
    private var addresses: EntranceAddresses?
    private var publicServer: HTTPServer?
    private var entranceSwitch: EntranceSwitch?
    /// The build this run started as, once its start is written down, so its
    /// stop is too, under the same version: an install replaced while it ran
    /// is the next run's, not this one's.
    private var ranAs: (version: String?, commit: String?)?

    public init(configuration: ServerConfiguration,
                log: @escaping @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }) {
        self.configuration = configuration
        self.log = log
    }

    /// Opens the roles and listens on every address; returns the first one's port.
    @discardableResult
    public func start() async throws -> UInt16 {
        started = Date()
        let database = try ServerSchema.open(in: configuration.tokensFile.deletingLastPathComponent())
        let resources = ResourceBook(database: database, configured: [
            .processes: configuration.maxOwners, .idle: configuration.idle, .documents: configuration.limits.documents,
            .openBytes: Int(clamping: configuration.limits.openBytes),
            .uploadBytes: Int(clamping: configuration.limits.uploadBytes)
        ], log: log)
        let tokens = TokenStore(database: database)
        try tokens.takeOver(configuration.tokensFile)
        if let warning = Self.clientTokenWarning(configuration.clientTokenFile, tokens: tokens) {
            log(warning)
        }
        // Without an administrator, or the admin token that makes the first
        // one, the console cannot be opened, so there is nothing to start.
        guard try tokens.hasAdmin() else {
            throw ServerCommand.Failure(description: "\(TokenStore.Failure.noAdmin(database.url.path))")
        }
        self.tokens = tokens
        let authorizer = try ServerAuthorizer(database: database, tokens: tokens)
        var router = HTTPRouter()
        if configuration.roles.contains(.cas) {
            let store = try ContentStore(root: configuration.store)
            // A store of another form is not served: every write would be
            // refused, and a publish is found to fail only at its end.
            try store.requireCurrentForm()
            do {
                for done in try store.settleLibraryTable() { log("linked anew by the table of libraries: \(done.module.hex)") }
            } catch let error as CodeAnalysisError {
                guard case .storeUnreadable = error else { throw error }
                throw CodeAnalysisError.io("this build has another table of libraries, and the store cannot take it: \(error). "
                                           + "With the server stopped, `byteripper-cas put-analysis --replace` or `import` puts "
                                           + "an analysis in its place, and `byteripper-cas verify` names every file that is damaged")
            }
            let cas = try CASService(store: store, log: log)
            router.merge(cas.routes())
            self.cas = cas
            events = try ActivityLog(database: database, earlier: store.root.appendingPathComponent("private/events.jsonl"))
            // A write by something else on this machine — byteripper-cas, the
            // skill — lands in the directory, not through a route.
            let feed = cas.feed
            watcher = CodeStoreWatcher(root: store.root) {
                Task { await feed.rescan() }
            }
            // Made here when the store has none yet, so the watch has a
            // folder to hold from the start.
            try? FileManager.default.createDirectory(at: store.catalogURL, withIntermediateDirectories: true)
            catalogueWatcher = CodeStoreWatcher(root: store.root, folder: "catalog") {
                Task { await feed.rescanCatalogue() }
            }
            try? FileManager.default.createDirectory(at: store.translationsURL, withIntermediateDirectories: true)
            translationsWatcher = CodeStoreWatcher(root: store.root, folder: "translations") {
                Task { await feed.rescanTranslations() }
            }
            log("store \(store.root.path) (\(cas.feed.storeID))")
            // Histories written before revisions said which functions they
            // changed; the mirrors take them from here.
            Task.detached(priority: .utility) {
                if store.backfillChangedFunctions() > 0 { await feed.rescan() }
            }
        }
        if configuration.roles.contains(.ghidra) {
            // The store is always this server's own (decision 17).
            guard let cas else {
                throw ServerCommand.Failure(description: "the Ghidra role publishes into this server's store, which did not open")
            }
            let writer = cas.store
            let sources = OwnerSources.resolved(explicit: configuration.ghidraScripts)
            // A call on the server's own MCP socket holds a module as "local MCP":
            // the socket does not say who is on it. An HTTP client holds it by
            // its token's name (`GhidraRoutes`).
            let host = GhidraHost(configuration: .init(projectsRoot: configuration.projects,
                                                       ghidraHome: configuration.ghidraHome,
                                                       sources: sources,
                                                       idle: configuration.idle,
                                                       holder: GhidraRoutes.localHolder,
                                                       leasesFile: cas.store.root
                                                           .appendingPathComponent("private/leases.json"),
                                                       extracts: configuration.tokensFile.deletingLastPathComponent()
                                                           .appendingPathComponent("extracts", isDirectory: true),
                                                       books: try ReviewBooks(
                                                           database: database,
                                                           earlier: cas.store.root.appendingPathComponent("private")),
                                                       events: events, log: log),
                                  writer: writer)
            await host.setResources { Self.ghidraResources(resources) }
            if let memory = Platform.memory() {
                log("memory: \(memory.available >> 20) of \(memory.total >> 20) MiB left for the server")
            }
            // An owner a server stopped while it started outlives it with no
            // record, and holds its project's lock: stopped before any route
            // opens.
            for line in await host.stopOrphanOwners() { log(line) }
            await host.countRunningOwners()
            // A publish this server stopped in the middle is finished before
            // any route opens: its store steps now, its owner's at the
            // module's next open.
            do {
                let left = try await host.recoverPublishes()
                if left.finished > 0 { log("publishes finished from their journals: \(left.finished)") }
                for failure in left.failed { log("a publish's journal could not be finished: \(failure)") }
            } catch {
                log("the publishes' journals could not be read: \(error)")
            }
            let feed = cas.feed
            GhidraRoutes.projectsRoot = configuration.projects
            GhidraRoutes.storeRoot = cas.store.root
            let skills = ReviewKit.resolvedSkills()
            let kit: ReviewKit?
            do {
                kit = try ReviewKit.read(skills: skills)
            } catch {
                kit = nil
                log("no review kit in \(skills.path): \(error.localizedDescription)")
            }
            router.merge(GhidraRoutes.routes(host: host, kit: kit, published: {
                await feed.rescan()
                Task.detached(priority: .utility) { await host.prepareExtracts() }
            }))
            Task.detached(priority: .utility) { await host.prepareExtracts() }
            if let kit { log("review kit \(kit.manifest.version): \(kit.manifest.files.count) files from \(skills.path)") }
            ghidra = host
            let ghidraNote = (try? await host.ghidra()).map { "Ghidra \($0.version) at \($0.home.path)" }
                ?? "no Ghidra found yet"
            log("projects \(configuration.projects.path); scripts \(sources.scripts.path); \(ghidraNote)")
        }
        // The documents and the local MCP: always on (decision 14), and it has
        // the dumps and the store whether or not Ghidra is a role. The rows are
        // listed before anything is served, so a client finds the set the file
        // had; their files are read once the server is up (`openLoaded`), since
        // one read can wait on a cloud drive or a macOS permission prompt for
        // as long as nobody answers.
        let registry = DocumentRegistry(uploads: configuration.uploads,
                                        file: configuration.documentsFile,
                                        limits: Self.documentLimits(resources))
        do {
            try registry.load()
        } catch {
            stop()
            throw error
        }
        documents = registry
        // The catalogue's walk of the held dumps (CATALOG C4): at each change
        // of the list, and once the files are read at start.
        let walk = ghidra.map { ServerCatalogWalk(documents: registry, host: $0, log: self.log) }
        catalogWalk = walk
        if let walk { registry.changed = { [weak walk] in walk?.reconcile() } }

        let backend = ghidra.map { $0 as any GhidraBackend }
        let tools = ServerTools.all(documents: registry, store: configuration.store, ghidra: backend)
        let agentServer = AgentServer(
            info: AgentServerInfo(name: "byteripper-server", version: Self.version, title: "ByteRipper analysis server"),
            instructions: ServerTools.instructions(ghidra: backend != nil),
            tools: tools,
            limits: .init(maxLineBytes: 16 << 20, maxAnswerBytes: 96 << 10))
        let socket = MCPSocket(path: configuration.mcpSocket.path, server: agentServer)
        do {
            try socket.start()
        } catch {
            stop()
            throw error
        }
        mcp = socket
        log("local MCP on \(configuration.mcpSocket.path), \(tools.count) tools")
        // The same tools over HTTP, for an agent on another machine: behind a
        // token with the `agent` right, its calls made by that token's name.
        // The console lists its connections beside the socket's.
        // One whose account may not review is given the reading tools.
        let readingServer = AgentServer(info: agentServer.info, instructions: ServerTools.readingInstructions,
                                        tools: ServerTools.reading(of: tools, ghidra: backend), limits: agentServer.limits)
        router.merge(MCPOverHTTP(server: agentServer, reading: readingServer, activity: socket.activity,
                                 remote: configuration.remoteMCP).routes())

        let book = EntranceBook(database: database, log: log)
        entrance = book
        // Made without an entrance too: what one wrote before runs out.
        let addresses = EntranceAddresses(folder: tokens.database.url.deletingLastPathComponent()
            .appendingPathComponent("public-entrance", isDirectory: true))
        self.addresses = addresses

        // The load of the machine and of the Ghidra processes, for the Status page.
        let load = ConsoleLoad { [ghidra] in
            guard let pool = await ghidra?.lookAtPool() else { return nil }
            return .init(most: pool.most, processes: pool.processes.map {
                .init(name: $0.name, doing: $0.doing.rawValue, pid: $0.pid, used: $0.used)
            }, waiting: pool.waiting, mostWorking: pool.mostWorking, mostWaiting: pool.mostWaiting)
        }
        looks = Task.detached(priority: .utility) { await load.run() }
        // The console, on every address behind the admin token, and only
        // under this server's own names (decision 19).
        let console: Console
        do {
            console = try Console(registry: registry, tokens: tokens, authorizer: authorizer, rest: rest,
                                  mcp: socket.activity,
                                  agent: ConsoleAgent(socket: configuration.mcpSocket.path,
                                                      binary: Self.executablePath()),
                                  leases: ghidra.map { GhidraRoutes.consoleLeases($0) },
                                  issues: ghidra.flatMap(GhidraRoutes.consoleIssues),
                                  tickets: ghidra.flatMap(GhidraRoutes.consoleTickets),
                                  events: events.map { [log] in Self.consoleEvents($0, say: log) },
                                  catalog: ghidra.map { GhidraRoutes.consoleCatalog($0) },
                                  entrance: ConsoleEntrance(book: book, entranceSwitch: configuration.publicSocket == nil ? nil : consoleSwitch(),
                                                            server: PublicEntrance.own()) { [events, log] whose, by, what in
                                      events?.append(.init(kind: ActivityLog.Kind.entranceLimit, name: whose, by: by, reason: what))
                                      log("public entrance: \(by) changed the limits of \(whose): \(what)")
                                  },
                                  resources: ConsoleResources(book: resources, apply: { [ghidra, log] in
                                      await ghidra?.setResources { Self.ghidraResources(resources) }
                                      do { try await registry.setLimits { Self.documentLimits(resources) } } catch {
                                          log("documents: \(error)")
                                      }
                                  }, processes: { [ghidra] in await ghidra?.runningOwnerCount() }) { [events, log] by, what in
                                      events?.append(.init(kind: ActivityLog.Kind.resources, name: "the server", by: by, reason: what))
                                      log("resources: \(by) changed \(what)")
                                  },
                                  load: load, summary: cas.map { Self.consoleSummary($0.store) }, log: log,
                                  status: { [weak self] in await self?.status() ?? Self.noStatus })
        } catch {
            stop()
            throw error
        }
        router.merge(console.routes(uploadLimit: { resources[.uploadBytes] }))
        let names = ConsoleNames(listens: configuration.listens.map(\.host), serverNames: configuration.serverNames)
        let rest = self.rest
        // The console asks every two seconds: its answered reads would bury
        // every other line of the log.
        let log = self.log
        let requestLog: @Sendable (String) -> Void = { line in
            if line.hasPrefix("GET /admin"), line.contains(" 200 ") || line.contains(" 304 ") { return }
            log(line)
        }

        var first: UInt16 = 0
        bound = []
        for listen in configuration.listens {
            let http = HTTPServer(
                configuration: .init(host: listen.host, port: listen.port,
                                     authorizer: authorizer, log: requestLog,
                                     onRequest: { rest.record($0) }, screen: { names.screen($0) }),
                router: router)
            let port: UInt16
            do {
                port = try await http.start()
            } catch {
                stop()
                throw error
            }
            if servers.isEmpty { first = port }
            servers.append(http)
            bound.append("\(listen.host):\(port)")
            let address = http.boundAddress.map { $0 == listen.host ? "" : " (\($0))" } ?? ""
            log("listening on \(listen.host)\(address):\(port), token required")
        }
        if let path = configuration.publicSocket {
            guard let cas else { throw ServerCommand.Failure(description: "the public entrance needs the store") }
            do {
                try PublicEntrance.prepareFolder(of: path)
                let site = try configuration.publicOrigin.map {
                    try PublicEntrance.site(origin: $0, authorizer: authorizer, book: book, ghidra: ghidra, log: log)
                }
                let http = PublicEntrance.server(
                    socket: path, router: try PublicEntrance.router(cas: cas, all: router, ghidra: ghidra, tokens: tokens,
                                                                       book: book, site: site, log: log),
                    tokens: tokens, book: book, site: site, addresses: addresses, misplaced: { [events] name, why in
                        events?.append(.init(kind: ActivityLog.Kind.entranceToken, name: name, reason: why))
                    }, log: log)
                let entranceSwitch = EntranceSwitch(server: http, database: tokens.database, log: log) { [events, log] open, by in
                    events?.append(.init(kind: ActivityLog.Kind.entranceSwitch, name: "public entrance", by: by, reason: open ? "opened" : "closed"))
                    log("public entrance: \(open ? "opened" : "closed") by \(HTTPServer.loggable(by))")
                }
                self.entranceSwitch = entranceSwitch
                publicServer = http
                try await entranceSwitch.begin()
                if await entranceSwitch.state.isOpen {
                    log("public entrance on \(path.path), \(PublicEntrance.routes.count) routes, "
                        + (configuration.publicOrigin.map { "site at \($0)" } ?? "no site"))
                }
            } catch {
                stop()
                throw error
            }
        }
        log("console at http://\(Self.hostForURL(configuration.listens[0].host)):\(first)/admin")
        noteStart()
        keepBackup(of: tokens.database)
        keepCounts(of: book)
        if !registry.rows.isEmpty { log("documents: opening \(registry.rows.count)") }
        opening = Task { [log] in
            do {
                let swept = try await registry.openLoaded()
                log("documents: \(swept.count) uploads no document names deleted"
                    + (swept.isEmpty ? "" : ": " + swept.joined(separator: ", ")))
            } catch {
                log("documents: \(error)")
            }
            log("documents: \(registry.rows.filter { $0.host != nil }.count) open of \(registry.rows.count)")
            walk?.reconcile()
        }
        return first
    }

    /// Returns when the documents listed at start have been read.
    public func documentsOpened() async {
        await opening?.value
    }

    /// Returns when the held dumps have been walked (CATALOG C4).
    public func catalogWalked() async {
        await opening?.value
        await catalogWalk?.settled()
    }

    /// What the console's Status shows, read at each ask.
    func status() async -> ConsoleStatus {
        var ghidraNote: String?
        if let ghidra {
            ghidraNote = (try? await ghidra.ghidra()).map { "Ghidra \($0.version) at \($0.home.path)" }
                ?? "no Ghidra found: give --ghidra-home"
        }
        return ConsoleStatus(version: Self.version, started: started, addresses: bound,
                             serverNames: configuration.serverNames,
                             roles: configuration.roles.map(\.rawValue).sorted(),
                             store: configuration.store.path, storeID: cas?.feed.storeID, ghidra: ghidraNote,
                             socket: configuration.mcpSocket.path, tokensFile: configuration.tokensFile.deletingLastPathComponent()
                                 .appendingPathComponent(ServerSchema.fileName).path,
                             typeArchives: typeArchives())
    }

    /// Every type archive the Ghidra role opens modules with: a server moved
    /// without its cache shows here what is missing, not in a review's answers.
    private func typeArchives() -> [ConsoleStatus.TypeArchive] {
        guard configuration.roles.contains(.ghidra) else { return [] }
        return GhidraHost.typeArchives(store: ContentStore.typeArchiveBits.filter {
            (try? cas?.store.typeArchive(bits: $0)?.current) != nil
        }).map { .init(name: $0.name, present: $0.present, absence: $0.absence) }
    }

    /// What the accounts used at the public entrance, written once a minute
    /// rather than with each request; the rest at the stop.
    private func keepCounts(of book: EntranceBook) {
        counts = Task.detached(priority: .utility) { [log, addresses] in
            while !Task.isCancelled {
                do { try addresses?.prune() } catch { log("old addresses of the entrance are not deleted: \(error)") }
                try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                do { try book.flush() } catch { log("the entrance's counts are not written yet: \(error)") }
                do { try addresses?.flush() } catch { log("the entrance's addresses of a minute are lost: \(error)") }
            }
        }
    }

    /// `server-backup.db` beside the database, made anew at the start and every
    /// hour: whole at any moment, for whoever copies the server's folder while
    /// it runs. The database itself may be caught in the middle of a write.
    private func keepBackup(of database: Database) {
        let copy = database.url.deletingLastPathComponent().appendingPathComponent("server-backup.db", isDirectory: false)
        backups = Task.detached(priority: .utility) { [log] in
            while !Task.isCancelled {
                do {
                    try database.renewBackup(at: copy)
                } catch {
                    log("no copy of the database: \(error)")
                }
                try? await Task.sleep(nanoseconds: 3_600 * 1_000_000_000)
            }
        }
    }

    /// This run written down once it listens: the version it was built as,
    /// and whether the run before it ended with no stop — a crash, a kill.
    private func noteStart() {
        guard let events, ranAs == nil else { return }
        let previous = events.last(of: [ActivityLog.Kind.serverStart, ActivityLog.Kind.serverStop])
        let build = Self.build()
        events.append(.init(kind: ActivityLog.Kind.serverStart, version: build.version, commit: build.commit,
                            pid: getpid(), unclean: previous?.kind == ActivityLog.Kind.serverStart ? true : nil))
        ranAs = build
        log("server \(build.version ?? "dev build") started")
    }

    /// The version and commit an install's `VERSION` file names, beside the
    /// binary's `bin/` (`Scripts/make-agent-dist.sh`); nil for a build that
    /// runs from a checkout.
    nonisolated static func build(executable: String = executablePath()) -> (version: String?, commit: String?) {
        let file = URL(fileURLWithPath: executable).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("VERSION")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return (nil, nil) }
        var fields: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[line[..<colon].trimmingCharacters(in: .whitespaces)] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return (fields["version"], fields["commit"])
    }

    nonisolated static func ghidraResources(_ book: ResourceBook) -> GhidraHost.Resources {
        // Ghidra's own size of an analysis is left to Ghidra.
        .init(maxOwners: book[.processes], ownerMemory: book[.processMemory], analysisMemory: book.own(.analysisMemory),
              idle: book[.idle], reserve: book[.reserve])
    }

    nonisolated static func documentLimits(_ book: ResourceBook) -> DumpLimits {
        var limits = DumpLimits()
        limits.documents = book[.documents]
        limits.openBytes = UInt64(book[.openBytes])
        limits.uploadBytes = UInt64(book[.uploadBytes])
        return limits
    }

    /// The console's view of the log.
    /// The switch as the console asks for it: made before the entrance is, so
    /// it looks for it at each call.
    private func consoleSwitch() -> ConsoleEntrance.Switch {
        ConsoleEntrance.Switch(state: { [weak self] in await self?.entranceSwitch?.state ?? .init(isOpen: false) }, set: { [weak self] open, by in
            guard let entranceSwitch = await self?.entranceSwitch else { throw HTTPError(.unavailable, "the server is starting") }
            return try await entranceSwitch.set(open: open, by: by)
        })
    }

    nonisolated static func consoleEvents(_ log: ActivityLog, say: @escaping @Sendable (String) -> Void) -> ConsoleEvents {
        ConsoleEvents(after: { seq, limit in
            struct Page: Encodable {
                let events: [ActivityLog.Event]
                let last: Int
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let page = Page(events: log.events(after: seq, limit: limit), last: log.lastNumber)
            return (try? encoder.encode(page)) ?? Data(#"{"events":[],"last":0}"#.utf8)
        }, document: { change in
            log.append(.init(kind: change.deleted ? ActivityLog.Kind.documentDelete : ActivityLog.Kind.documentAdd,
                             name: change.name, by: change.by, reason: change.detail))
            say("document \(change.deleted ? "deleted" : "uploaded") by \(change.by): \(change.name) (\(change.detail))")
        })
    }

    /// The console's summary of a module's description, as a closure over the
    /// store: made here with ModuleSummary so the console computes nothing.
    nonisolated static func consoleSummary(_ store: ContentStore) -> @Sendable (_ module: String) async throws -> Data {
        { module in try await Self.moduleSummary(store, module) }
    }

    /// The summary of `module`'s published description as JSON `{"summary": …}`:
    /// the text, or null when the module has no description to summarise. With
    /// it `published`: the newest revision and whose it is, and under a job's
    /// the one it was made from (`ReviewHistory.newestAndReviewed`).
    nonisolated static func moduleSummary(_ store: ContentStore, _ module: String) async throws -> Data {
        guard let digest = SHA256Digest(hex: module) else {
            throw HTTPError(.badRequest, "\(module) is not a module's SHA-256")
        }
        var description: String?
        if let manifest = try store.analysis(module: digest) {
            description = try store.moduleDescription(for: manifest)
        }
        var object: [String: Any] = ["summary": NSNull()]
        if let summary = description.flatMap({ ModuleSummary.of(description: $0) }) {
            object["summary"] = summary
        }
        if let published = try store.reviewHistory(module: digest)?.newestAndReviewed, !published.isEmpty {
            object["published"] = try published.map { revision in
                var row: [String: Any] = ["revision": revision.rev, "at": revision.recordedAt]
                row["by"] = revision.by
                row["publisher"] = try revision.publisher.map {
                    try JSONSerialization.jsonObject(with: JSONEncoder().encode($0))
                }
                return row
            }
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// The build, as an agent and the console are told it: the install's
    /// `VERSION`, or "dev" for a build that runs from a checkout.
    public nonisolated static let version = build().version ?? "dev"

    /// This server's own binary, absolute — the thing an MCP client's relay
    /// starts. `CommandLine.arguments` holds what the operator typed, which is
    /// often a path relative to the folder it was typed in; a bare name is
    /// looked up in `PATH` and left as it is when it is not found there.
    nonisolated static func executablePath() -> String {
        let argument = CommandLine.arguments.first ?? "byteripper-server"
        if argument.contains("/") {
            return URL(fileURLWithPath: argument).standardized.path
        }
        for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent(argument)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate.path }
        }
        return argument
    }

    nonisolated static let noStatus = ConsoleStatus(
        version: version, started: Date(), addresses: [], serverNames: [], roles: [], store: "", storeID: nil,
        ghidra: nil, socket: "", tokensFile: "")

    static func hostForURL(_ host: String) -> String {
        if ConsoleNames.isWildcard(host) { return "127.0.0.1" }
        return host.contains(":") ? "[\(host)]" : host
    }

    /// What to say about this Mac's client token: nothing when it is one of
    /// this server's live tokens — the usual Mac where the app and the server
    /// sit together — and how to mend it when it is not, which is what an
    /// earlier build's single token is after an upgrade. The file is the
    /// app's and the scripts' (decision 2): it is never to be deleted.
    static func clientTokenWarning(_ file: URL, tokens: TokenStore) -> String? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let secret = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty, !tokens.holds(secret: secret) else { return nil }
        return "\(file.path), the token the app and the scripts send from this Mac, is not one of "
            + "this server's: they will be refused. Make one with "
            + "`byteripper-server token add --name <mac> --preset app` and paste it into "
            + "Settings ▸ Code Analysis — the app rewrites the file; do not delete it"
    }

    public func stop() {
        backups?.cancel()
        looks?.cancel()
        looks = nil
        backups = nil
        counts?.cancel()
        counts = nil
        if let build = ranAs, let events {
            events.append(.init(kind: ActivityLog.Kind.serverStop, version: build.version, commit: build.commit,
                                pid: getpid()))
        }
        ranAs = nil
        mcp?.stop()
        mcp = nil
        documents = nil
        if let entranceSwitch { Task { await entranceSwitch.end() } }
        entranceSwitch = nil
        publicServer?.stop()
        publicServer = nil
        for server in servers { server.stop() }
        servers = []
        watcher = nil
        catalogueWatcher = nil
        translationsWatcher = nil
        // What `last_used` collected: one write at stop, none per request.
        try? tokens?.flush()
        do { try entrance?.flush() } catch { log("the entrance's last counts are lost: \(error)") }
        entrance = nil
        try? addresses?.flush()
        addresses = nil
    }
}
