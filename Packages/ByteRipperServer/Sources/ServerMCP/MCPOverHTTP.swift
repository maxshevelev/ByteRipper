import AgentKit
import CodeAnalysis
import Foundation
import GhidraHost
import HTTPService

/// The server's MCP over HTTP: the tools the local socket serves, for an
/// agent on another machine (`Design/SERVER_HEADLESS_PLAN.md` §7). One route,
/// `/mcp`, behind a token with the `agent` right; the token's name is who the
/// calls are made by, so a module an agent takes is held by that name. It
/// answers a client on this machine only, unless the configuration opens it
/// to the network (`remoteMCP`): an agent writes reviews, and a server that
/// listens on the LAN for its console has not by that chosen to let agents in.
///
/// The transport is MCP's Streamable HTTP in its plainest form: a client
/// POSTs one JSON-RPC message; a request is answered with its response as
/// `application/json` once it is ready — a Ghidra call that takes minutes
/// keeps the request open that long — and a notification or a response with
/// 202. Progress notifications are not sent: there is no stream to put them
/// on. A legacy client's `initialize` starts a session, named by the
/// `Mcp-Session-Id` header the answer carries and the client sends back; a
/// modern request without one is served on a connection of its own.
public actor MCPOverHTTP {
    public let server: AgentServer
    /// What a client whose account may not review is served from.
    public let reading: AgentServer
    private let activity: ServerActivity
    /// A session nobody used for this long is closed.
    public let idleLimit: TimeInterval
    /// Whether a client on another machine is served.
    public let remote: Bool

    private var sessions: [String: Session] = [:]

    private struct Session {
        let connection: AgentConnection
        let mailbox: Mailbox
        /// The token the session was opened with: another token's request
        /// names a session it cannot use.
        let principal: String
        /// Whether it was opened for reading alone.
        let readOnly: Bool
        let number: Int
        var lastUsed: Date
    }

    public init(server: AgentServer, reading: AgentServer, activity: ServerActivity, remote: Bool = false, idleLimit: TimeInterval = 3600) {
        self.server = server
        self.reading = reading
        self.activity = activity
        self.remote = remote
        self.idleLimit = idleLimit
    }

    static let localOnly = "the MCP is served to this machine only; remoteMCP in the server's configuration "
        + "(or --remote-mcp) opens it to the network"

    /// Refuses a client on another machine unless the MCP is open to it.
    nonisolated func admit(_ request: HTTPRequest) throws {
        guard remote || request.isFromLoopback else { throw HTTPError(.forbidden, Self.localOnly) }
    }

    /// The routes: POST answers a message, DELETE ends a session, GET says
    /// there is no stream to open.
    public nonisolated func routes() -> HTTPRouter {
        var router = HTTPRouter()
        let access = HTTPAccess.rights([.agent])
        router.add("POST", "/mcp", maxBodyBytes: server.limits.maxLineBytes, access: access) { request in
            try self.admit(request)
            return try await self.post(request)
        }
        router.add("DELETE", "/mcp", access: access) { request in
            try self.admit(request)
            return await self.end(request)
        }
        router.add("GET", "/mcp", access: access) { request in
            try self.admit(request)
            return HTTPResponse(.methodNotAllowed, headers: ["allow": "POST, DELETE"])
        }
        return router
    }

    static let sessionHeader = "mcp-session-id"

    func post(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard let principal = request.principal else { throw HTTPError(.unauthorized, "a bearer token is required") }
        guard let message = try? JSONValue.parse(request.body), case .object(let members) = message else {
            throw HTTPError(.badRequest, "the body is one JSON-RPC message")
        }
        closeIdle()
        let method = members["method"]?.stringValue
        let id = members["id"]
        let isRequest = method != nil && id != nil && id != .null

        // The session the message belongs to: the header's, a new one for an
        // `initialize`, or a connection of its own for anything else.
        var sessionID = request.headers[Self.sessionHeader]
        let session: Session
        if let given = sessionID {
            guard let found = sessions[given], found.principal == principal.id,
                  // Review given or taken away since: the tools are others.
                  found.readOnly == principal.readOnly else {
                throw HTTPError(.notFound, "no such MCP session: start again with initialize")
            }
            session = found
        } else {
            session = await open(principal)
            if method == "initialize" {
                let made = UUID().uuidString
                sessions[made] = session
                sessionID = made
            }
        }
        if let sessionID { sessions[sessionID]?.lastUsed = Date() }
        let lone = sessionID == nil

        var line = request.body
        line.append(0x0A)
        let connection = session.connection
        let reply: Data?
        if isRequest, let id {
            let waiting = session.mailbox.expect(id)
            await Self.receive(line, on: connection, from: principal, client: request.client)
            reply = await waiting.value
        } else {
            await Self.receive(line, on: connection, from: principal, client: request.client)
            reply = nil
        }
        if lone {
            await connection.waitUntilIdle()
            await connection.close()
            let number = session.number
            await MainActor.run { activity.closed(number) }
        }
        var headers: [String: String] = [:]
        if let sessionID { headers["mcp-session-id"] = sessionID }
        guard let reply else { return HTTPResponse(HTTPStatus(202, "Accepted"), headers: headers) }
        headers["content-type"] = "application/json"
        return HTTPResponse(.ok, headers: headers, body: reply)
    }

    /// The message, its calls made by the token's name and published as its
    /// account's: as the token stands at this request, not at the session's start.
    private static func receive(_ line: Data, on connection: AgentConnection, from principal: HTTPPrincipal,
                                client: HTTPClientPresence?) async {
        await GhidraHost.$caller.withValue(principal.name) {
            await GhidraHost.$publisher.withValue(.agent(of: principal.login, token: principal.name)) {
                await GhidraHost.$callerAdministers.withValue(principal.rights.contains(.admin)) {
                    await GhidraHost.$callerGone.withValue(client.map { client in { client.isGone() } }) {
                        await GhidraHost.$patience.withValue(CallPatience()) { await connection.receive(line) }
                    }
                }
            }
        }
    }

    func end(_ request: HTTPRequest) async -> HTTPResponse {
        guard let id = request.headers[Self.sessionHeader], let session = sessions[id],
              session.principal == request.principal?.id else {
            return HTTPResponse(.notFound)
        }
        sessions[id] = nil
        await close(session)
        return HTTPResponse(.ok)
    }

    private func open(_ principal: HTTPPrincipal) async -> Session {
        let mailbox = Mailbox()
        let activity = self.activity
        let about = "token \(principal.name), over HTTP"
        let number = await MainActor.run {
            let number = activity.nextNumber()
            activity.opened(number: number, about: about)
            return number
        }
        let connection = AgentConnection(
            server: principal.readOnly ? reading : server,
            connection: AgentConnectionTag(number: number, about: about),
            send: { mailbox.deliver($0) },
            observer: { record in
                Task { @MainActor in activity.finished(record, connection: number) }
            },
            onFirstMessage: {
                Task { @MainActor in activity.spoke(number) }
            },
            onCallStarted: { record in
                Task { @MainActor in activity.started(record, connection: number) }
            })
        return Session(connection: connection, mailbox: mailbox, principal: principal.id,
                       readOnly: principal.readOnly, number: number,
                       lastUsed: Date())
    }

    private func close(_ session: Session) async {
        await session.connection.close()
        session.mailbox.abandon()
        let number = session.number
        await MainActor.run { activity.closed(number) }
    }

    private func closeIdle(now: Date = Date()) {
        for (id, session) in sessions where now.timeIntervalSince(session.lastUsed) > idleLimit {
            sessions[id] = nil
            Task { await close(session) }
        }
    }

    /// How many sessions are open: for a test.
    public var sessionCount: Int { sessions.count }
}

/// The answers a connection writes, handed to the request waiting for each
/// by its id. What nobody waits for — a progress notification — is dropped.
final class Mailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [Data: CheckedContinuation<Data?, Never>] = [:]
    private var early: [Data: Data] = [:]
    private var abandoned = false

    /// The answer to the request `id`, once it is written; nil if the
    /// session ends first.
    func expect(_ id: JSONValue) -> Task<Data?, Never> {
        let key = id.encoded()
        return Task {
            await withCheckedContinuation { continuation in
                lock.lock()
                if let answer = early.removeValue(forKey: key) {
                    lock.unlock()
                    continuation.resume(returning: answer)
                } else if abandoned {
                    lock.unlock()
                    continuation.resume(returning: nil)
                } else {
                    waiting[key] = continuation
                    lock.unlock()
                }
            }
        }
    }

    /// One line the connection wrote.
    func deliver(_ line: Data) {
        var body = line
        if body.last == 0x0A { body.removeLast() }
        guard let message = try? JSONValue.parse(body), case .object(let members) = message,
              members["method"] == nil, let id = members["id"] else { return }
        let key = id.encoded()
        lock.lock()
        if let continuation = waiting.removeValue(forKey: key) {
            lock.unlock()
            continuation.resume(returning: body)
        } else {
            early[key] = body
            lock.unlock()
        }
    }

    func abandon() {
        lock.lock()
        abandoned = true
        let all = waiting.values
        waiting.removeAll()
        lock.unlock()
        for continuation in all { continuation.resume(returning: nil) }
    }
}
