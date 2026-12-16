import AgentKit
import DumpHost
import Foundation
import HTTPService
import ServerAuth
import ServerMCP

/// The web console at `/admin` (`Design/SERVER_HEADLESS_PLAN.md` §8): the
/// documents, the activity, the tokens and the status, behind a session an
/// admin token signs in.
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
    let assets: ConsoleAssets

    public init(registry: DocumentRegistry, tokens: TokenStore, authorizer: ServerAuthorizer,
                gate: SignInGate = SignInGate(), rest: RESTActivity, mcp: ServerActivity?,
                agent: ConsoleAgent? = nil, leases: ConsoleLeases? = nil, issues: ConsoleIssues? = nil,
                tickets: ConsoleTickets? = nil, events: ConsoleEvents? = nil,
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
        assets = try ConsoleAssets.load()
    }

    /// The pages the shell answers, each by name (§5): a pattern such as
    /// `/admin/*page` would answer the API's GETs too.
    public static let pages = ["/admin", "/admin/login", "/admin/documents", "/admin/activity",
                               "/admin/tokens", "/admin/issues", "/admin/tickets", "/admin/configuration", "/admin/status"]

    private static func note(_ row: DocumentRegistry.Row, deleted: Bool, by request: HTTPRequest, in events: ConsoleEvents?) {
        events?.document(.init(deleted: deleted, name: row.name, by: request.principal?.name ?? "an administrator",
                               detail: "\(row.id) · \(row.file ?? row.name) · \(row.stamp?.size ?? 0) bytes · \(row.sha256)"))
    }

    public func routes(uploadLimit: UInt64) -> HTTPRouter {
        var router = HTTPRouter()
        func add(_ method: String, _ path: String, access: HTTPAccess = .rights([.admin]), maxBodyBytes: Int? = nil,
                 _ handler: @escaping HTTPRouter.Handler) {
            router.add(method, path, maxBodyBytes: maxBodyBytes, access: access) { request in
                do {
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
            add("GET", page, access: .open) { _ in assets.current("index.html") }
        }
        for name in assets.files.keys.sorted() {
            add("GET", "/admin/assets/\(name)", access: .open) { _ in assets.current(name) }
        }

        // Signing in and out.
        add("POST", "/admin/login", access: .open, maxBodyBytes: 4096) { request in try await signIn(request) }
        add("POST", "/admin/logout") { request in signOut(request) }
        add("GET", "/admin/api/session") { request in
            Self.json(["name": .string(request.principal?.name ?? ""), "token": .string(request.principal?.id ?? "")])
        }

        // An administrator's close of a lease the Activity page shows.
        let leases = self.leases
        add("POST", "/admin/api/leases/:module/close") { request in
            guard let leases else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            let by = request.principal?.name ?? "an administrator"
            let closed = try await leases.close(request.parameters["module"] ?? "", by)
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: closed)
        }

        // What agents reported about the tools, and an administrator's resolve.
        let issues = self.issues
        add("GET", "/admin/api/issues") { request in
            guard let issues else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            let data = await issues.list(request.query["all"] == "1")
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
        add("GET", "/admin/api/tickets") { _ in
            guard let tickets else { throw HTTPError(.notFound, "this server has no Ghidra role") }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: await tickets.list())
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
        add("GET", "/admin/api/type-proposals") { _ in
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
        add("GET", "/admin/api/documents") { _ in
            let sources = await leases?.sources()
            return Self.json(await Self.documents(registry, sources: sources))
        }
        // A dump comes by upload alone: on a remote host the console's user
        // has no view of the server's disk, so no route lists a folder or
        // opens a path.
        add("POST", "/admin/api/uploads", maxBodyBytes: Int(clamping: uploadLimit)) { request in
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
        add("GET", "/admin/api/activity") { _ in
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
            return Self.json([
                "mcp": .array(agents.map(Self.agent)),
                "rest": .array(rest.listed.map(Self.client)),
                "leases": modules
            ])
        }

        // The event log under the Activity page's cards, read on from the
        // last number the page has.
        let events = self.events
        add("GET", "/admin/api/events") { request in
            guard let events else { throw HTTPError(.notFound, "this server keeps no store, so no event log") }
            let after = Int(request.query["after"] ?? "") ?? 0
            let limit = min(2000, max(1, Int(request.query["limit"] ?? "") ?? 500))
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: events.after(after, limit))
        }

        // Configuration: how an agent's client connects, for each client.
        let agent = self.agent
        add("GET", "/admin/api/configuration") { _ in
            Self.json(agent.map { ["agent": $0.json()] } ?? [:])
        }

        // Tokens.
        add("GET", "/admin/api/tokens") { request in Self.json(tokenList(yours: request.principal?.id)) }
        add("POST", "/admin/api/tokens") { request in try makeToken(request) }
        add("POST", "/admin/api/tokens/:id/rotate") { request in try rotate(request) }
        add("POST", "/admin/api/tokens/:id/revoke") { request in try revoke(request) }

        // Status.
        let status = self.status
        let sessions = authorizer.sessions
        add("GET", "/admin/api/status") { _ in
            let now = await status()
            let held = await MainActor.run { () -> (DumpLimits, Int, Int, UInt64) in
                let open = registry.rows.compactMap(\.host)
                return (registry.limits, open.count, registry.rows.count - open.count,
                        open.reduce(0) { $0 + $1.contentSize })
            }
            return Self.json(now.json(limits: held.0, sessions: sessions.count,
                                      documents: (held.1, held.2, held.3)))
        }
        return router
    }

    // MARK: - Signing in

    private func signIn(_ request: HTTPRequest) async throws -> HTTPResponse {
        let secret = Self.secret(in: request)
        guard !secret.isEmpty else { throw HTTPError(.badRequest, "give the admin token") }
        let authorizer = self.authorizer
        let tokens = self.tokens
        let session = try await gate.attempt { try authorizer.signIn(secret: secret) }
        let name = tokens.principal(for: secret)?.name ?? ""
        var response = Self.json(["name": .string(name)])
        // Max-Age: the browser keeps the session when it closes, and the
        // server keeps it in `sessions.json` when it restarts — the operator
        // pastes an admin token once a month, not once a rebuild.
        let lifetime = Int(authorizer.sessions.lifetime)
        response.cookies = [
            "\(AdminCookie.session)=\(session.id); Path=/admin; Max-Age=\(lifetime); HttpOnly; SameSite=Strict",
            "\(AdminCookie.csrf)=\(session.csrf); Path=/admin; Max-Age=\(lifetime); SameSite=Strict"
        ]
        return response
    }

    private func signOut(_ request: HTTPRequest) -> HTTPResponse {
        if let id = ServerAuthorizer.cookie(AdminCookie.session, in: request.headers) {
            authorizer.sessions.end(id)
        }
        var response = Self.json(["signed_out": true])
        response.cookies = [
            "\(AdminCookie.session)=; Path=/admin; HttpOnly; SameSite=Strict; Max-Age=0",
            "\(AdminCookie.csrf)=; Path=/admin; SameSite=Strict; Max-Age=0"
        ]
        return response
    }

    /// The token a sign-in sends: JSON `{"token": …}` from the page, or a
    /// form's `token=…`.
    static func secret(in request: HTTPRequest) -> String {
        if request.headers["content-type"]?.hasPrefix("application/json") == true {
            struct SignIn: Decodable { let token: String }
            return (try? JSONDecoder().decode(SignIn.self, from: request.body).token)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let form = String(decoding: request.body, as: UTF8.self)
        for pair in form.split(separator: "&") {
            let field = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard field.count == 2, field[0] == "token" else { continue }
            return (String(field[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    // MARK: - Tokens

    private func tokenList(yours: String?) -> JSONValue {
        let listed = tokens.all().sorted { a, b in
            a.revoked != b.revoked ? !a.revoked : a.created < b.created
        }
        return [
            "tokens": .array(listed.map { token in
                var members: [String: JSONValue] = [
                    "id": .string(token.id),
                    "name": .string(token.name),
                    "rights": .array(token.rights.map { .string($0.rawValue) }),
                    "created": .string(Self.date(token.created)),
                    "revoked": .bool(token.revoked),
                    "yours": .bool(token.id == yours)
                ]
                if let used = token.lastUsed { members["last_used"] = .string(Self.date(used)) }
                return .object(members)
            }),
            "presets": .object(Dictionary(uniqueKeysWithValues: TokenPreset.allCases.map { preset in
                (preset.rawValue, JSONValue.array(preset.rights.map(\.rawValue).sorted().map { .string($0) }))
            })),
            "rights": .array(HTTPRight.allCases.map { .string($0.rawValue) })
        ]
    }

    private func makeToken(_ request: HTTPRequest) throws -> HTTPResponse {
        struct Making: Decodable {
            let name: String
            let preset: String?
            let rights: [String]?
        }
        let making = try request.json(Making.self)
        var rights: Set<HTTPRight>
        if let preset = making.preset {
            guard let known = TokenPreset(rawValue: preset) else {
                throw HTTPError(.badRequest, "no preset \(preset): \(TokenPreset.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            rights = known.rights
        } else {
            rights = []
            for name in making.rights ?? [] {
                guard let right = HTTPRight(rawValue: name) else {
                    throw HTTPError(.badRequest, "no right \(name): \(TokenPreset.rightNames)")
                }
                rights.insert(right)
            }
        }
        let made = try Self.refusing { try tokens.add(name: making.name, rights: rights) }
        return Self.json(["id": .string(made.token.id), "name": .string(made.token.name), "secret": .string(made.secret)])
    }

    private func rotate(_ request: HTTPRequest) throws -> HTTPResponse {
        let id = request.parameters["id"] ?? ""
        let secret = try Self.refusing { try tokens.rotate(id) }
        // A session signed in with the old secret ends at its next request
        // (`ServerAuthorizer`); the page is told when that is its own.
        return Self.json(["id": .string(id), "secret": .string(secret),
                          "signed_out": .bool(request.principal?.id == id)])
    }

    private func revoke(_ request: HTTPRequest) throws -> HTTPResponse {
        let id = request.parameters["id"] ?? ""
        let others = tokens.all().filter { $0.id != id && !$0.revoked && $0.granted.contains(.admin) }
        if others.isEmpty, tokens.all().contains(where: { $0.id == id && !$0.revoked && $0.granted.contains(.admin) }) {
            throw HTTPError(.conflict, "this is the last admin token: the console and the next start need one. "
                + "Make another admin token first.")
        }
        try Self.refusing { try tokens.revoke(id) }
        authorizer.sessions.end(principal: id)
        return Self.json(["id": .string(id), "signed_out": .bool(request.principal?.id == id)])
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
        } catch let failure as TokenStore.Failure {
            if case .duplicateName = failure { throw HTTPError(.conflict, failure.description) }
            throw HTTPError(.unprocessable, failure.description)
        }
    }

    static func refusing<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let failure as DocumentRegistry.Failure {
            throw HTTPError(.unprocessable, failure.description)
        } catch let failure as TokenStore.Failure {
            if case .duplicateName = failure { throw HTTPError(.conflict, failure.description) }
            throw HTTPError(.unprocessable, failure.description)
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
