import AgentKit
import DumpHost
import Foundation
import HTTPService
import ServerAuth
import ServerMCP

/// The web console at `/admin` (`Design/SERVER_HEADLESS_PLAN.md` §8): the
/// documents, the activity, the tokens, the accounts and the status, behind a
/// session a person signs in to (`Design/SERVER_ACCOUNTS.md`). Each route
/// names the permission it needs.
///
/// The shell — the page, its stylesheet and its script — holds no data and is
/// `.open`, named page by page so it can never answer for `/admin/api/*`.
/// Everything it shows comes from `/admin/api/*`, which needs the session
/// (and, to change anything, its CSRF token: `ServerAuthorizer`). `Host` and
/// `Origin` are checked before any of it, by `ConsoleNames` on admission.
public struct Console: Sendable {
    public let registry: DocumentRegistry
    public let tokens: TokenStore
    public let authorizer: ServerAuthorizer
    public let gate: SignInGate
    public let rest: RESTActivity
    public let mcp: ServerActivity?
    /// How an agent's client reaches this server, for the Configuration page
    /// to show: nil where there is no socket to reach (a test's console).
    public let agent: ConsoleAgent?
    public let status: @Sendable () async -> ConsoleStatus
    /// The modules in work in Ghidra: nil where the server has no Ghidra role.
    public let leases: ConsoleLeases?
    /// What agents reported about the tools: nil without a Ghidra role.
    public let issues: ConsoleIssues?
    /// The review board: nil without a Ghidra role.
    public let tickets: ConsoleTickets?
    /// Publishes, leases, starts and stops: nil without the store.
    public let events: ConsoleEvents?
    /// The catalogue of reviewed firmware: nil without a Ghidra role.
    public let catalog: ConsoleCatalog?
    /// What accounts use at the public entrance: nil in a test's console.
    public let entrance: ConsoleEntrance?
    /// What the server may use: nil in a test's console.
    public let resources: ConsoleResources?
    /// The load of the machine and of the Ghidra processes: nil in a test's console.
    public let load: ConsoleLoad?
    /// The summary of a module's description, made on the server with
    /// ModuleSummary so the console computes nothing. Nil without a store.
    public let summary: (@Sendable (_ module: String) async throws -> Data)?
    let log: @Sendable (String) -> Void
    let assets: ConsoleAssets

    public init(registry: DocumentRegistry, tokens: TokenStore, authorizer: ServerAuthorizer,
                gate: SignInGate = SignInGate(), rest: RESTActivity, mcp: ServerActivity?,
                agent: ConsoleAgent? = nil, leases: ConsoleLeases? = nil, issues: ConsoleIssues? = nil,
                tickets: ConsoleTickets? = nil, events: ConsoleEvents? = nil, catalog: ConsoleCatalog? = nil,
                entrance: ConsoleEntrance? = nil, resources: ConsoleResources? = nil,
                load: ConsoleLoad? = nil,
                summary: (@Sendable (_ module: String) async throws -> Data)? = nil,
                log: @escaping @Sendable (String) -> Void = { _ in },
                status: @escaping @Sendable () async -> ConsoleStatus) throws {
        self.registry = registry
        self.tokens = tokens
        self.authorizer = authorizer
        self.gate = gate
        self.rest = rest
        self.mcp = mcp
        self.agent = agent
        self.status = status
        self.leases = leases
        self.issues = issues
        self.tickets = tickets
        self.events = events
        self.catalog = catalog
        self.entrance = entrance
        self.resources = resources
        self.load = load
        self.summary = summary
        self.log = log
        assets = try ConsoleAssets.load()
    }

    /// The pages the shell answers, each by name (§5): a pattern such as
    /// `/admin/*page` would answer the API's GETs too.
    public static let pages = ["/admin", "/admin/login", "/admin/documents", "/admin/activity",
                               "/admin/tokens", "/admin/accounts", "/admin/issues", "/admin/tickets", "/admin/catalogue",
                               "/admin/entrance",
                               "/admin/configuration", "/admin/status"]

    private static func note(_ row: DocumentRegistry.Row, deleted: Bool, by request: HTTPRequest, in events: ConsoleEvents?) {
        events?.document(.init(deleted: deleted, name: row.name, by: request.principal?.name ?? "an administrator",
                               detail: "\(row.id) · \(row.file ?? row.name) · \(row.stamp?.size ?? 0) bytes · \(row.sha256)"))
    }

    public func routes(uploadLimit: @escaping @Sendable () -> Int) -> HTTPRouter {
        var router = HTTPRouter()
        // A route changes something by default, so one that forgets its door
        // is shut to whoever only reads.
        func add(_ method: String, _ path: String, _ door: Door = .permission(.consoleManage),
                 maxBodyBytes: Int? = nil, bodyLimit: (@Sendable () -> Int?)? = nil,
                 _ handler: @escaping HTTPRouter.Handler) {
            let access: HTTPAccess
            if case .open = door { access = .open } else { access = .token }
            router.add(method, path, bodyLimit: bodyLimit ?? { maxBodyBytes }, access: access) { request in
                do {
                    try Self.check(door, request)
                    return Self.secured(try await handler(request))
                } catch {
                    // What the console refuses carries its headers too. A
                    // request no session admits never gets here: the
                    // authorizer answers it before any route, in the
                    // server's own shape.
                    return Self.secured(.error(error as? HTTPError
                        ?? HTTPError(.internalError, "\(error)")))
                }
            }
        }
        let assets = self.assets

        // The shell.
        for page in Self.pages {
            add("GET", page, .open) { _ in assets.current("index.html") }
        }
        for name in assets.files.keys.sorted() {
            add("GET", "/admin/assets/\(name)", .open) { _ in assets.current(name) }
        }

        addAccountRoutes { method, path, door, maxBodyBytes, handler in
            add(method, path, door, maxBodyBytes: maxBodyBytes, handler)
        }

        addEntranceRoutes { method, path, door, maxBodyBytes, handler in
            add(method, path, door, maxBodyBytes: maxBodyBytes, handler)
        }

        // An administrator's close of a lease the Activity page shows.
        let leases = self.leases
        add("POST", "/admin/api/leases/:module/close") { request in
            guard let leases else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            let by = request.principal?.name ?? "an administrator"
            let closed = try await leases.close(request.parameters["module"] ?? "", by)
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: closed)
        }

        // A kept project let go: `console.manage` too (TOOL_CONTRACTS §2.1).
        add("POST", "/admin/api/modules/:module/forget") { request in
            guard let leases else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            // A session is its account's own; a token may drive the console too.
            let by = request.principal.map { who in
                who.id == who.account ? "\(who.name) in the console" : who.login.map { "\($0) (token \(who.name))" } ?? "token \(who.name)"
            } ?? "an administrator"
            let gone = try await leases.forget(request.parameters["module"] ?? "", by)
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: gone)
        }

        // The catalogue: every account of the console reads it; describing a
        // dump and linking a module is the right `catalog`'s (§20.1).
        let catalog = self.catalog
        add("POST", "/admin/api/catalog", .any([.consoleRead, .catalog, .tokensOwn]), maxBodyBytes: 16 << 10) { request in
            guard let catalog else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: try await catalog.read(request.body))
        }
        add("POST", "/admin/api/catalog/describe", .permission(.catalog), maxBodyBytes: 16 << 10) { request in
            guard let catalog else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            let data = try await catalog.describe(request.body, request.principal?.name ?? "an administrator")
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }
        add("GET", "/admin/api/catalog/book", .any([.consoleRead, .catalog])) { _ in
            guard let catalog else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: try await catalog.book())
        }
        add("GET", "/admin/api/catalog/firmware/:id/differences", .any([.consoleRead, .catalog])) { request in
            guard let catalog else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            let data = try await catalog.differences(request.parameters["id"] ?? "")
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }
        add("POST", "/admin/api/catalog/edit", .permission(.catalog), maxBodyBytes: 16 << 10) { request in
            guard let catalog else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: try await catalog.edit(request.body))
        }
        add("POST", "/admin/api/catalog/link", .permission(.catalog), maxBodyBytes: 16 << 10) { request in
            guard let catalog else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            let data = try await catalog.link(request.body, request.principal?.name ?? "an administrator")
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }
        // The (i) on a catalogue module row: the summary of its description,
        // made here so the console computes nothing. The catalogue read's own
        // door, so everyone who sees a row can read its summary; a module with
        // no description answers that it has none.
        let summary = self.summary
        add("GET", "/admin/api/catalog/summary/:module", .any([.consoleRead, .catalog, .tokensOwn])) { request in
            guard let summary else { throw HTTPError(.notFound, "this server has no store") }
            let data = try await summary(request.parameters["module"] ?? "")
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }

        // What agents reported about the tools, and an administrator's resolve.
        let issues = self.issues
        add("GET", "/admin/api/issues", .any([.consoleRead, .recordsOwn])) { request in
            guard let issues else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            // Without the whole console, the account's own: closed ones too,
            // for the page to filter.
            let data = Self.allows(request, .consoleRead) ? await issues.list(request.query["all"] == "1")
                : await issues.listOf(try holders(of: request))
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }
        add("POST", "/admin/api/issues/:id/resolve", maxBodyBytes: 16 << 10) { request in
            guard let issues else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            struct Resolving: Decodable { let note: String? }
            let note = request.body.isEmpty ? nil : try request.json(Resolving.self).note
            let by = request.principal?.name ?? "an administrator"
            let data = try await issues.resolve(request.parameters["id"] ?? "", by, note)
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }
        add("POST", "/admin/api/issues/:id/status", maxBodyBytes: 16 << 10) { request in
            guard let issues else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            struct Moving: Decodable { let status: String; let note: String?; let build: String? }
            let moving = try request.json(Moving.self)
            let by = request.principal?.name ?? "an administrator"
            let data = try await issues.setStatus(request.parameters["id"] ?? "", moving.status, by,
                                                  moving.note, moving.build)
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }

        // The review board, and an administrator's say over any status.
        let tickets = self.tickets
        add("GET", "/admin/api/tickets", .any([.consoleRead, .recordsOwn])) { request in
            guard let tickets else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: Self.allows(request, .consoleRead)
                ? await tickets.list() : await tickets.listOf(try holders(of: request)))
        }
        add("POST", "/admin/api/tickets/:module/force", maxBodyBytes: 32 << 10) { request in
            guard let tickets else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            struct Forcing: Decodable { let remark: String?; let status: String?; let close: Bool?; let note: String? }
            let body = try request.json(Forcing.self)
            let by = request.principal?.name ?? "an administrator"
            let data = try await tickets.force(request.parameters["module"] ?? "", body.remark, body.status, body.close,
                                               body.note, by)
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }

        // A ticket made for no module — a mistyped SHA-256 — taken off the board.
        add("DELETE", "/admin/api/tickets/:module") { request in
            guard let remove = tickets?.removeStray else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            let data = try await remove(request.parameters["module"] ?? "")
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }

        // Agents' proposals to replace shared types, and an administrator's
        // decision on one, whatever its votes.
        add("GET", "/admin/api/type-proposals", .permission(.consoleRead)) { _ in
            guard let read = tickets?.proposals else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: await read())
        }
        add("POST", "/admin/api/type-proposals/:id/decide", maxBodyBytes: 32 << 10) { request in
            guard let decide = tickets?.decide else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            struct Deciding: Decodable { let agree: Bool; let note: String? }
            let body = try request.json(Deciding.self)
            let by = request.principal?.name ?? "an administrator"
            let data = try await decide(request.parameters["id"] ?? "", body.agree, body.note, by)
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }

        // Documents.
        let registry = self.registry
        let documentEvents = self.events
        add("GET", "/admin/api/documents", .permission(.consoleRead)) { _ in
            let sources = await leases?.sources()
            return Self.json(await Self.documents(registry, sources: sources))
        }
        // A dump comes by upload alone: on a remote host the console's user
        // has no view of the server's disk, so no route lists a folder or
        // opens a path.
        add("POST", "/admin/api/uploads", bodyLimit: { uploadLimit() }) { request in
            let name = (request.query["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw HTTPError(.badRequest, "give the upload a name: ?name=") }
            guard !request.body.isEmpty else { throw HTTPError(.badRequest, "the upload is empty") }
            let file = request.query["file"]
            let note = request.query["note"]
            let id = try await Self.refusing {
                let held = await MainActor.run { Set(registry.rows.map(\.id)) }
                let id = try await registry.upload(request.body, name: name, file: file, note: note)
                // The same bytes again are the document already listed.
                if !held.contains(id), let row = await MainActor.run(body: { registry.rows.first { $0.id == id } }) {
                    Self.note(row, deleted: false, by: request, in: documentEvents)
                }
                return id
            }
            return Self.json(["id": .string(id)])
        }
        add("POST", "/admin/api/documents/:id/describe", maxBodyBytes: 32 << 10) { request in
            let id = request.parameters["id"] ?? ""
            struct Body: Decodable { var name: String?; var note: String? }
            let body = try request.json(Body.self)
            try await Self.refusing { try await MainActor.run { try registry.describe(id, name: body.name, note: body.note) } }
            return Self.json(["id": .string(id)])
        }
        add("DELETE", "/admin/api/documents/:id") { request in
            let id = request.parameters["id"] ?? ""
            let row = try await Self.refusing {
                try await MainActor.run {
                    let row = registry.rows.first { $0.id == id }
                    try registry.delete(id)
                    return row
                }
            }
            if let row { Self.note(row, deleted: true, by: request, in: documentEvents) }
            return Self.json(["id": .string(id)])
        }
        add("PUT", "/admin/api/documents/order") { request in
            struct Order: Decodable { let ids: [String] }
            let order = try request.json(Order.self)
            try await Self.refusing { try await MainActor.run { try registry.reorder(order.ids) } }
            return Self.json(["ids": .array(order.ids.map { .string($0) })])
        }

        // Activity.
        let rest = self.rest
        let mcp = self.mcp
        add("GET", "/admin/api/activity", .permission(.consoleRead)) { request in
            let (agents, takes, uses) = await MainActor.run {
                (mcp?.listed ?? [], mcp?.takes ?? [:], mcp?.lastUses ?? [:])
            }
            // The modules in work in Ghidra, with what each holder has done
            // under its lease; nil where the server has no Ghidra role. A
            // lease of the local MCP's one holder says which connection took
            // the module and which last named it: which agent works on it.
            var modules = JSONValue.null
            if let leases {
                let rows = (try? JSONValue.parse(await leases.list()))?.arrayValue ?? []
                let sources = await leases.sources()
                modules = .array(rows.map { row in
                    let row = Self.withDocument(row, from: sources)
                    guard var members = row.objectValue, row["holder"]?.stringValue == leases.localHolder,
                          let module = row["module"]?.stringValue?.lowercased() else { return row }
                    if let use = takes[module] { members["taken_on"] = Self.use(use, among: agents) }
                    if let use = uses[module] { members["connection"] = Self.use(use, among: agents) }
                    return .object(members)
                })
            }
            let answer: JSONValue = [
                "mcp": .array(agents.map(Self.agent)),
                "rest": .array(rest.listed.map(Self.client)),
                "leases": modules
            ]
            return Self.json(Self.allows(request, .consoleManage) ? answer : ConsoleObserver.activity(answer))
        }

        // The event log under the Activity page's cards, read on from the
        // last number the page has.
        let events = self.events
        add("GET", "/admin/api/events", .permission(.consoleRead)) { request in
            guard let events else { throw HTTPError(.notFound, "this server keeps no store, so no event log") }
            let after = Int(request.query["after"] ?? "") ?? 0
            let limit = min(2000, max(1, Int(request.query["limit"] ?? "") ?? 500))
            return HTTPResponse(.ok, headers: ["content-type": "application/json"],
                                body: Self.allows(request, .consoleManage) ? events.after(after, limit)
                                    : ConsoleObserver.events(events.after(after, limit)))
        }

        // Configuration: how an agent's client connects, for each client. It is
        // a command with the server's own paths, so not an observer's.
        let agent = self.agent
        add("GET", "/admin/api/configuration") { _ in
            Self.json(agent.map { ["agent": $0.json()] } ?? [:])
        }

        // Status.
        let status = self.status
        let sessions = authorizer.sessions
        let resources = self.resources
        add("POST", "/admin/api/resources", maxBodyBytes: 4096) { request in
            guard let resources else { throw HTTPError(.notFound, "this server's resources are not set here") }
            let what = try await resources.change(request.body, by: request.principal?.name ?? "an administrator")
            return Self.json(["changed": .string(what)])
        }
        add("GET", "/admin/api/load", .permission(.consoleRead)) { request in
            guard let load else { throw HTTPError(.notFound, "this server does not measure its load") }
            return Self.json(await load.json(day: request.query["span"] == "day"))
        }
        add("GET", "/admin/api/status", .permission(.consoleRead)) { request in
            let now = await status()
            let held = await MainActor.run { () -> (DumpLimits, Int, Int, UInt64) in
                let open = registry.rows.compactMap(\.host)
                return (registry.limits, open.count, registry.rows.count - open.count,
                        open.reduce(0) { $0 + $1.contentSize })
            }
            let answer = now.json(limits: held.0, sessions: try sessions.count(), documents: (held.1, held.2, held.3),
                                  resources: await resources?.json())
            return Self.json(Self.allows(request, .consoleManage) ? answer : ConsoleObserver.status(answer))
        }
        return router
    }

    // MARK: - Shapes

    /// A module in work with the file it was taken from, as it was named then:
    /// several dumps hold a module of the same name. Nothing is added to one
    /// whose project does not say.
    static func withDocument(_ row: JSONValue, from sources: [ConsoleModuleSource]) -> JSONValue {
        guard var members = row.objectValue, let module = row["module"]?.stringValue?.lowercased(),
              let source = sources.first(where: { $0.module == module }) else { return row }
        members["document"] = .string(source.document)
        return .object(members)
    }

    @MainActor
    static func documents(_ registry: DocumentRegistry, sources: [ConsoleModuleSource]? = nil) -> JSONValue {
        let open = registry.rows.compactMap(\.host)
        return [
            "documents": .array(registry.rows.map { document($0, sources: sources) }),
            "limits": [
                "documents": .count(registry.limits.documents),
                "open_bytes": .uint(registry.limits.openBytes),
                "upload_bytes": .uint(registry.limits.uploadBytes)
            ],
            "used": [
                "documents": .count(open.count),
                "bytes": .uint(open.reduce(0) { $0 + $1.contentSize })
            ]
        ]
    }

    @MainActor
    static func document(_ row: DocumentRegistry.Row, sources: [ConsoleModuleSource]? = nil) -> JSONValue {
        var members: [String: JSONValue] = [
            "id": .string(row.id),
            "name": .string(row.name),
            "uploaded": .bool(row.uploaded),
            "file": row.file.map(JSONValue.string) ?? .null,
            "note": row.note.map(JSONValue.string) ?? .null,
            "sha256": .string(row.sha256),
            "version": .count(row.version)
        ]
        // The modules made from it, by the document's name each recorded: two
        // documents of one name both show them.
        if let sources {
            let made = sources.filter { $0.document == row.name || $0.document == row.file }
            members["modules"] = .count(made.count)
            members["in_work"] = .array(made.compactMap { module in
                module.holder.map { ["module": .string(module.module), "name": .string(module.name),
                                     "holder": .string($0)] }
            })
        }
        switch row.state {
        case .open(let host):
            members["state"] = "open"
            members["size"] = .uint(host.contentSize)
        case .missing(let reason):
            members["state"] = "missing"
            members["reason"] = .string(reason.message)
            if let size = row.stamp?.size { members["size"] = .uint(size) }
        }
        return .object(members)
    }

    /// A connection's use of a module, for a lease row: its number, the
    /// agent or client behind it while it is open, the call and when.
    static func use(_ use: ServerActivity.ModuleUse, among agents: [ServerActivity.Row]) -> JSONValue {
        var members: [String: JSONValue] = [
            "number": .count(use.connection),
            "tool": .string(use.tool),
            "at": .string(date(use.at))
        ]
        if let row = agents.first(where: { $0.number == use.connection }) {
            members["open"] = .bool(true)
            if let pid = row.clientPID, let name = ServerActivity.agentName(clientPID: pid) {
                members["agent"] = .string(name)
            }
            if let about = row.about { members["client"] = .string(about) }
        } else {
            members["open"] = .bool(false)
        }
        return .object(members)
    }

    static func agent(_ row: ServerActivity.Row) -> JSONValue {
        var members: [String: JSONValue] = [
            "number": .count(row.number),
            "started": .string(date(row.started)),
            "spoke": .bool(row.spoke),
            "calls": .count(row.calls),
            "errors": .count(row.errors),
            "working": .bool(row.isWorking),
            "active": .bool(row.isActive()),
            "log": .array(row.log.map(call))
        ]
        if let about = row.about { members["client"] = .string(about) }
        if let pid = row.clientPID, let name = ServerActivity.agentName(clientPID: pid) {
            members["agent"] = .string(name)
        }
        if let tool = row.lastTool { members["last_tool"] = .string(tool) }
        if let call = row.lastCall { members["last_call"] = .string(date(call)) }
        return .object(members)
    }

    static func call(_ call: ServerActivity.Call) -> JSONValue {
        var members: [String: JSONValue] = [
            "id": .string(call.id.uuidString),
            "tool": .string(call.tool),
            "started": .string(date(call.started)),
            "running": .bool(call.isRunning),
            "outcome": .string(call.outcome),
            "duration_ms": .count(Int((call.duration * 1000).rounded()))
        ]
        if let finished = call.finished { members["finished"] = .string(date(finished)) }
        if let detail = call.detail { members["detail"] = .string(detail) }
        if !call.arguments.isEmpty { members["arguments"] = .string(call.arguments) }
        if let bytes = call.answerBytes { members["answer_bytes"] = .count(bytes) }
        return .object(members)
    }

    static func client(_ row: RESTActivity.Row) -> JSONValue {
        [
            "token": .string(row.token),
            "name": .string(row.name),
            "requests": .count(row.requests),
            "refused": .count(row.refused),
            "last_seen": .string(date(row.lastSeen)),
            "last": .string("\(row.lastMethod) \(row.lastPath)"),
            "last_status": .count(row.lastStatus),
            "log": .array(row.log.map(request))
        ]
    }

    static func request(_ request: RESTActivity.Request) -> JSONValue {
        var members: [String: JSONValue] = [
            "id": .string(request.id.uuidString),
            "method": .string(request.method),
            "path": .string(request.path),
            "started": .string(date(request.started)),
            "running": .bool(request.isRunning),
            "duration_ms": .count(Int((request.duration * 1000).rounded()))
        ]
        if let status = request.status { members["status"] = .count(status) }
        if let finished = request.finished { members["finished"] = .string(date(finished)) }
        if let peer = request.peer { members["peer"] = .string(peer) }
        return .object(members)
    }

    static func date(_ date: Date) -> String {
        date.formatted(.iso8601)
    }

    static func json(_ value: JSONValue, status: HTTPStatus = .ok) -> HTTPResponse {
        HTTPResponse(status, headers: ["content-type": "application/json"], body: value.encoded())
    }

    /// What every console answer carries: no framing, no sniffing, no
    /// referrer, nothing kept, and a page that runs only its own script.
    static func secured(_ response: HTTPResponse) -> HTTPResponse {
        var response = response
        response.headers["cache-control"] = "no-store"
        response.headers["x-content-type-options"] = "nosniff"
        response.headers["x-frame-options"] = "DENY"
        response.headers["referrer-policy"] = "no-referrer"
        response.headers["content-security-policy"] = "default-src 'none'; script-src 'self'; style-src 'self'; "
            + "img-src 'self' data:; connect-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'"
        return response
    }

    /// A registry's or a token store's refusal as the operator's 422 — or a
    /// 409 for a name already taken.
    static func refusing<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let failure as DocumentRegistry.Failure {
            throw HTTPError(.unprocessable, failure.description)
        } catch {
            throw Self.refusal(error)
        }
    }

    private static func refusal(_ error: Error) -> Error {
        switch error {
        case TokenStore.Failure.duplicateName, TokenStore.Failure.nameOfAnother, TokenStore.Failure.lastAdminToken,
             TokenStore.Failure.tooMany,
             AccountStore.Failure.loginTaken, AccountStore.Failure.lastAdministrator,
             AccountStore.Failure.hasAdministrator: return HTTPError(.conflict, "\(error)")
        case TokenStore.Failure.rightsBeyondAccount: return HTTPError(.forbidden, "\(error)")
        case TokenStore.Failure.unknownToken, AccountStore.Failure.unknownAccount: return HTTPError(.notFound, "\(error)")
        case is TokenStore.Failure, is AccountStore.Failure: return HTTPError(.unprocessable, "\(error)")
        default: return error
        }
    }

    static func refusing<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let failure as DocumentRegistry.Failure {
            throw HTTPError(.unprocessable, failure.description)
        } catch {
            throw Self.refusal(error)
        }
    }
}

/// The shell's files, read from the target's resources at start — a missing
/// one stops the server rather than serving a broken page — and again on
/// every request: the console is updated by replacing its files in the
/// install's bundle, with no restart of the server beside it. A file that
/// cannot be read then is served as it was at start.
struct ConsoleAssets: Sendable {
    let page: HTTPResponse
    let files: [String: HTTPResponse]
    let directory: URL?

    /// The file as the bundle holds it now, not cached by the browser.
    func current(_ name: String) -> HTTPResponse {
        let start = name == "index.html" ? page : files[name]!
        guard let directory, let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else {
            return start
        }
        var headers = start.headers
        headers["cache-control"] = "no-cache"
        return HTTPResponse(start.status, headers: headers, body: data)
    }

    static let types = [
        "css": "text/css; charset=utf-8",
        "js": "text/javascript; charset=utf-8",
        "png": "image/png"
    ]

    static func load(bundle: Bundle = .module) throws -> ConsoleAssets {
        func read(_ name: String) throws -> Data {
            let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
            guard let url = bundle.url(forResource: parts[0], withExtension: parts[1], subdirectory: "Console"),
                  let data = try? Data(contentsOf: url) else {
                throw HTTPError(.internalError, "the console's \(name) is not in \(bundle.bundlePath)")
            }
            return data
        }
        var files: [String: HTTPResponse] = [:]
        for name in ["console.css", "console.js", "icon.png"] {
            let type = types[String(name.split(separator: ".").last!)]!
            files[name] = HTTPResponse(.ok, headers: ["content-type": type], body: try read(name))
        }
        let page = HTTPResponse(.ok, headers: ["content-type": "text/html; charset=utf-8"], body: try read("index.html"))
        let directory = bundle.url(forResource: "index", withExtension: "html", subdirectory: "Console")?
            .deletingLastPathComponent()
        return ConsoleAssets(page: page, files: files, directory: directory)
    }
}
