import Foundation
import HTTPTransport

/// Decides whether an admitted request is served now: a listener's limits.
public protocol HTTPGate: Sendable {
    /// Asked once its headers are in and its sender is known, before its body
    /// is read. Nil lets it in, and `leave` follows.
    func enter(_ request: HTTPRequest) -> HTTPError?
    /// Runs `work`, the request's route, when its turn comes.
    func serve(_ request: HTTPRequest, _ work: @Sendable () async -> HTTPResponse) async -> HTTPResponse
    /// The answer has gone, or its client has, perhaps before all of the
    /// request came. `bytes` is the answer's body, a stream's not counted.
    func leave(_ request: HTTPRequest, sent bytes: Int)
    /// A request was refused from its headers. Whether the log says so.
    func logsRefusal(of request: HTTPRequest, _ error: HTTPError) -> Bool
    /// A route answered. Whether the log says so.
    func logsAnswer(of request: HTTPRequest, _ status: HTTPStatus) -> Bool
}

extension HTTPGate {
    public func serve(_ request: HTTPRequest, _ work: @Sendable () async -> HTTPResponse) async -> HTTPResponse { await work() }
    public func logsRefusal(of request: HTTPRequest, _ error: HTTPError) -> Bool { true }
    public func logsAnswer(of request: HTTPRequest, _ status: HTTPStatus) -> Bool { true }
}

/// The listener: one address, one authorizer, one router.
///
/// Requests on a connection are answered in order, one at a time; a slow
/// handler — a long poll — holds its own connection and nothing else. There is
/// no anonymous mode: every request is served as the principal its authorizer
/// names, on loopback as much as anywhere else
/// (`Design/SERVER_HEADLESS_PLAN.md` §2, decision 3).
public final class HTTPServer: @unchecked Sendable {
    public struct Configuration: Sendable {
        public var host: String
        /// 0 lets the system choose; `start` returns the port it chose.
        public var port: UInt16
        public var authorizer: any HTTPAuthorizer
        public var maxBodyBytes: Int
        /// One line per answered request: method, path, status, time.
        public var log: (@Sendable (String) -> Void)?
        /// Every answered request as a value, refusals included: where the
        /// console's REST activity rows come from.
        public var onRequest: (@Sendable (HTTPActivity) -> Void)?
        /// Asked about every request on its headers, before the route and the
        /// authorizer — an open route included: a refusal here is the answer.
        /// Where a check that no route may skip lives, such as the console's
        /// `Host` and `Origin` (`Design/SERVER_HEADLESS_PLAN.md` decision 19).
        public var screen: (@Sendable (HTTPRequest) -> HTTPError?)?
        public var patience = Patience()
        /// Listen on this Unix socket, and on no address.
        public var socket: String?
        /// Where the client is, from its request: for a listener behind a
        /// proxy, whose own address says nothing. Read anew for each request,
        /// since a proxy sends many clients' requests over one connection.
        public var client: (@Sendable (HTTPRequest) -> String?)?
        /// A path nothing is served at is "not found" to anybody, a stranger
        /// too, and no token is looked at for it.
        public var hidesNothingServed = false
        /// Asked before each admitted request is served, and told when its
        /// answer has gone.
        public var gate: (any HTTPGate)?
        /// Headers every answer carries, a refusal before any route too, unless
        /// it has its own.
        public var headers: [String: String] = [:]
        /// Open connections on a `socket`; nil for no limit.
        public var connections: Int?

        public init(host: String = "127.0.0.1", port: UInt16 = 8765,
                    authorizer: any HTTPAuthorizer,
                    maxBodyBytes: Int = 512 * 1024 * 1024,
                    log: (@Sendable (String) -> Void)? = nil,
                    onRequest: (@Sendable (HTTPActivity) -> Void)? = nil,
                    screen: (@Sendable (HTTPRequest) -> HTTPError?)? = nil) {
            self.host = host
            self.port = port
            self.authorizer = authorizer
            self.maxBodyBytes = maxBodyBytes
            self.log = log
            self.onRequest = onRequest
            self.screen = screen
        }

        /// One bearer token that opens every route: the package's own tests and
        /// a server of one person. A deployment with `tokens.json` uses
        /// `authorizer:` instead.
        public init(host: String = "127.0.0.1", port: UInt16 = 8765, token: String,
                    maxBodyBytes: Int = 512 * 1024 * 1024,
                    log: (@Sendable (String) -> Void)? = nil,
                    onRequest: (@Sendable (HTTPActivity) -> Void)? = nil) {
            self.init(host: host, port: port, authorizer: StaticAuthorizer(token: token),
                      maxBodyBytes: maxBodyBytes, log: log, onRequest: onRequest)
        }

    }

    /// How long, in seconds, a connection may keep the server waiting for bytes
    /// before it is closed. No limit runs while a route works, an answer is
    /// being sent or a stream is written.
    public struct Patience: Sendable {
        /// For a request's headers from their first byte, and for everything of
        /// a sender the server does not know: a new connection's first byte, a
        /// body, the next request.
        public var stranger: TimeInterval = 30
        /// For the next piece of a known sender's body, however long the whole.
        public var body: TimeInterval = 60
        /// For the whole of a known sender's body; nil for no limit.
        public var wholeBody: TimeInterval?
        /// For the next request of a known sender.
        public var idle: TimeInterval = 300
        /// For a client to take the next piece of an answer; nil waits for
        /// ever.
        public var send: TimeInterval?

        public init() {}
    }

    /// One connection's waiting. Touched on the server's queue alone.
    private final class Waiting: @unchecked Sendable {
        /// Whether the last request was a known sender's.
        var known = false
        /// When the request begun has to be in.
        var due: DispatchTime?
        /// When a known sender's body has to be in.
        var bodyDue: DispatchTime?
        /// The request the gate let in and nobody has answered yet.
        var entered: HTTPRequest?
        /// Counts the reads: a timer closes only the read it was set for.
        var read = 0
    }

    /// The address a host name stands for, as a literal the listener can bind
    /// to: a transport takes no name (Network.framework, given one as the
    /// local endpoint, listens on every interface, on a port of its choosing),
    /// so the name is resolved here. IPv4 first, the address a tailnet or a
    /// LAN name is usually meant by.
    public static func resolve(_ host: String) throws -> String {
        if host == "localhost" { return "127.0.0.1" }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_flags = AI_ADDRCONFIG
        var list: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &list)
        guard status == 0, let first = list else {
            throw StartError.cannotListen("\(host) does not resolve to an address of this machine")
        }
        defer { freeaddrinfo(first) }
        var found: [String] = []
        var entry: UnsafeMutablePointer<addrinfo>? = first
        while let current = entry {
            var buffer = [CChar](repeating: 0, count: 1025)
            if getnameinfo(current.pointee.ai_addr, current.pointee.ai_addrlen, &buffer, socklen_t(buffer.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                found.append(String(cString: buffer))
            }
            entry = current.pointee.ai_next
        }
        // The resolver's order changes from one call to the next, on a machine with
        // several addresses under one name: the same name has to mean the same
        // address, and an alias on the loopback is not where a client comes from.
        let v4 = found.filter { !$0.contains(":") }.sorted()
        guard let address = v4.first(where: { !$0.hasPrefix("127.") }) ?? v4.first ?? found.sorted().first else {
            throw StartError.cannotListen("\(host) does not resolve to an address")
        }
        return address
    }

    public enum StartError: Error, Equatable, CustomStringConvertible {
        case cannotListen(String)

        public var description: String {
            switch self {
            case .cannotListen(let reason):
                return "cannot listen: \(reason)"
            }
        }
    }

    public let configuration: Configuration
    /// The address the listener is bound to, once `start` resolved it.
    public private(set) var boundAddress: String?
    private let router: HTTPRouter
    private let queue = DispatchQueue(label: "HTTPServer")
    private var transport: (any HTTPTransport)?

    public init(configuration: Configuration, router: HTTPRouter) {
        self.configuration = configuration
        self.router = router
    }

    /// Listens, and returns the port it listens on.
    @discardableResult
    public func start() async throws -> UInt16 {
        if let path = configuration.socket {
            let transport = SystemTransport()
            self.transport = transport
            do {
                try await transport.start(socket: path, atMost: configuration.connections, queue: queue) { [weak self] in self?.accept($0) }
            } catch let error as HTTPTransportError {
                throw StartError.cannotListen(error.description)
            }
            boundAddress = path
            return 0
        }
        let address = try Self.resolve(configuration.host)
        boundAddress = address
        let transport = SystemTransport()
        self.transport = transport
        let actual: UInt16
        do {
            actual = try await transport.start(address: address, port: configuration.port, queue: queue) {
                [weak self] connection in
                self?.accept(connection)
            }
        } catch let error as HTTPTransportError {
            throw StartError.cannotListen(error.description)
        }
        // A listener that did not take the port asked for is not the server
        // the person started: a client cannot find it.
        if configuration.port != 0, actual != configuration.port {
            stop()
            throw StartError.cannotListen("asked for port \(configuration.port), the system gave \(actual)")
        }
        return actual
    }

    public func stop() {
        queue.sync {
            transport?.stop()
            transport = nil
        }
    }

    // MARK: - Connections

    private func accept(_ connection: any HTTPTransportConnection) {
        let router = self.router
        let authorizer = configuration.authorizer
        let screen = configuration.screen
        let hides = configuration.hidesNothingServed
        let gate = configuration.gate, waiting = Waiting()
        receive(on: connection, parser: HTTPParser(maxBodyBytes: configuration.maxBodyBytes, admit: { head in
            let admission = Self.admit(head, router: router, authorizer: authorizer, screen: screen, hides: hides)
            guard let gate, case .admit(_, let principal) = admission else { return admission }
            var head = head
            head.principal = principal
            if let refusal = gate.enter(head) { return .refuse(refusal) }
            waiting.entered = head
            return admission
        }), waiting: waiting)
    }

    /// Who a request is, decided from its headers before its body is read: an
    /// open route asks for nobody, every other path — a route or not, so a
    /// stranger learns nothing of what is served — for a token the authorizer
    /// accepts (`Design/SERVER_HEADLESS_PLAN.md` §5).
    static func admit(_ head: HTTPRequest, router: HTTPRouter, authorizer: any HTTPAuthorizer,
                      screen: (@Sendable (HTTPRequest) -> HTTPError?)? = nil, hides: Bool = false) -> HTTPParser.Admission {
        if let refusal = screen?(head) { return .refuse(refusal) }
        let route = router.route(method: head.method, path: head.path)
        if hides, route == nil { return .refuse(HTTPError(.notFound, "nothing is served here")) }
        if route?.access == .open {
            // The body would be held in memory for anybody at all, so an open
            // route takes none it did not name a limit for.
            return .admit(maxBodyBytes: route?.maxBodyBytes ?? 0, principal: nil)
        }
        do {
            return .admit(maxBodyBytes: route?.maxBodyBytes, principal: try authorizer.principal(for: head))
        } catch let error as HTTPError {
            return .refuse(error)
        } catch {
            return .refuse(HTTPError(.internalError, "\(error)"))
        }
    }

    private func receive(on connection: any HTTPTransportConnection, parser: HTTPParser, waiting: Waiting) {
        var parser = parser
        switch parser.next() {
        case .request(let request):
            waiting.due = nil
            waiting.bodyDue = nil
            waiting.known = request.principal != nil
            answer(request, on: connection, parser: parser, waiting: waiting)
            return
        case .refused(let status, let message):
            leave(waiting)
            send(.error(HTTPError(status, message)), on: connection)
            return
        case .denied(let request, let error, let canContinue):
            waiting.due = nil
            waiting.known = false
            report(HTTPActivity(method: request.method, path: request.path, status: error.status,
                                duration: 0, principal: request.principal, peer: peer(of: request, on: connection)),
                   logged: configuration.gate?.logsRefusal(of: request, error) ?? true)
            let keepAlive = canContinue && request.headers["connection"]?.lowercased() != "close"
            send(.error(error), on: connection, next: keepAlive ? (parser, waiting) : nil)
            return
        case .needMore:
            break
        }
        closeUnlessRead(connection, by: due(parser.awaited, waiting), waiting)
        connection.receive(atMost: 1 << 20) { [weak self, parser] read in
            waiting.read += 1
            guard let self else { return }
            guard case .bytes(let data, let isLast) = read, !(isLast && data.isEmpty) else {
                self.leave(waiting)
                connection.close()
                return
            }
            var fed = parser
            fed.feed(data)
            self.receive(on: connection, parser: fed, waiting: waiting)
        }
    }

    /// The gate hears that a request it let in never came whole.
    private func leave(_ waiting: Waiting) {
        guard let request = waiting.entered else { return }
        waiting.entered = nil
        configuration.gate?.leave(request, sent: 0)
    }

    /// When the read about to be asked for has to bring something.
    private func due(_ awaited: HTTPParser.Awaited, _ waiting: Waiting) -> DispatchTime {
        let patience = configuration.patience
        switch awaited {
        case .request:
            return .now() + (waiting.known ? patience.idle : patience.stranger)
        case .body(known: true):
            guard let whole = patience.wholeBody else { return .now() + patience.body }
            let due = waiting.bodyDue ?? .now() + whole
            waiting.bodyDue = due
            return min(due, .now() + patience.body)
        case .headers, .body(known: false):
            // One time for the whole of it: a byte now and then buys no more.
            let due = waiting.due ?? .now() + patience.stranger
            waiting.due = due
            return due
        }
    }

    private func closeUnlessRead(_ connection: any HTTPTransportConnection, by due: DispatchTime, _ waiting: Waiting) {
        let read = waiting.read
        queue.asyncAfter(deadline: due) { [weak connection] in
            if waiting.read == read { connection?.close() }
        }
    }

    private func answer(_ request: HTTPRequest, on connection: any HTTPTransportConnection, parser: HTTPParser,
                        waiting: Waiting) {
        let keepAlive = request.headers["connection"]?.lowercased() != "close"
        let router = self.router
        let id = UUID()
        let started = Date()
        let peer = peer(of: request, on: connection)
        var request = request
        request.peer = peer
        let presence = HTTPClientPresence { [weak self] presence in
            guard let self else { return }
            self.queue.async { self.watch(presence, on: connection) }
        }
        request.client = presence
        // The call is reported twice under one id: the console shows it while
        // the route works, then the answer takes its place.
        report(HTTPActivity(id: id, method: request.method, path: request.path, phase: .started,
                            started: started, principal: request.principal, peer: peer))
        let gate = configuration.gate
        waiting.entered = nil
        Task { [request] in
            let work: @Sendable () async -> HTTPResponse = { await router.handle(request) }
            let response = if let gate { await gate.serve(request, work) } else { await work() }
            let left: @Sendable (Int) -> Void = { gate?.leave(request, sent: $0) }
            self.report(HTTPActivity(id: id, method: request.method, path: request.path, phase: .finished,
                                     started: started, status: response.status,
                                     duration: Date().timeIntervalSince(started),
                                     principal: request.principal, peer: peer),
                        logged: gate?.logsAnswer(of: request, response.status) ?? true)
            self.queue.async {
                if let stream = response.stream {
                    self.send(stream, head: self.dressed(response).streamHead(), on: connection, left: left)
                    return
                }
                self.send(response, on: connection, next: keepAlive && !presence.isWatched ? (parser, waiting) : nil,
                          left: left)
            }
        }
    }

    private func peer(of request: HTTPRequest, on connection: any HTTPTransportConnection) -> String? {
        configuration.client.map { $0(request) } ?? connection.peer
    }

    /// Reads only to learn that the client has gone, while its route works.
    private func watch(_ presence: HTTPClientPresence, on connection: any HTTPTransportConnection) {
        connection.receive(atMost: 1 << 12) { [weak self] read in
            if case .bytes(_, isLast: false) = read { self?.watch(presence, on: connection) } else { presence.markGone() }
        }
    }

    /// A text a client chose, as one line of a log takes it: cut, and with
    /// nothing in it that ends the line or changes how it is shown.
    public static func loggable(_ text: String, limit: Int = 200) -> String {
        var line = ""
        for scalar in text.unicodeScalars.prefix(limit) {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator:
                line += "\\u{\(String(scalar.value, radix: 16))}"
            default: line.unicodeScalars.append(scalar)
            }
        }
        return text.unicodeScalars.count > limit ? line + "…" : line
    }

    /// One report of a request, to the log and to the activity rows. A
    /// request's start is for the activity only: the log keeps one line per
    /// answered request, as it always has.
    private func report(_ activity: HTTPActivity, logged: Bool = true) {
        if logged, activity.phase == .finished, let status = activity.status {
            let milliseconds = Int((activity.duration * 1000).rounded())
            configuration.log?("\(Self.loggable(activity.method)) \(Self.loggable(activity.path)) \(status.code) \(milliseconds) ms")
        }
        configuration.onRequest?(activity)
    }

    /// With `next` the connection goes on once the answer has gone, and not
    /// before: the wait for another request does not run against a client
    /// still reading this one's. Without it the connection is closed.
    private func send(_ response: HTTPResponse, on connection: any HTTPTransportConnection,
                      next: (parser: HTTPParser, waiting: Waiting)? = nil,
                      left: @escaping @Sendable (Int) -> Void = { _ in }) {
        write(dressed(response).serialized(keepAlive: next != nil), on: connection) { [weak self] went in
            left(response.body.count)
            guard went, let next, let self else { return connection.close() }
            self.receive(on: connection, parser: next.parser, waiting: next.waiting)
        }
    }

    private func dressed(_ response: HTTPResponse) -> HTTPResponse {
        guard !configuration.headers.isEmpty else { return response }
        var response = response
        response.headers.merge(configuration.headers) { own, _ in own }
        return response
    }

    /// Sends `data`, in pieces where a client is given a time to take each.
    private func write(_ data: Data, on connection: any HTTPTransportConnection,
                       _ completion: @escaping @Sendable (Bool) -> Void) {
        guard let patience = configuration.patience.send else { return connection.send(data, completion) }
        final class Taken: @unchecked Sendable { var value = false }   // the server's queue alone
        let piece = data.prefix(256 << 10), rest = data.dropFirst(piece.count), taken = Taken()
        connection.send(Data(piece)) { [weak self] went in
            taken.value = true
            guard went, !rest.isEmpty, let self else { return completion(went && rest.isEmpty) }
            self.write(rest, on: connection, completion)
        }
        queue.asyncAfter(deadline: .now() + patience) { [weak connection] in
            if !taken.value { connection?.close() }
        }
    }

    /// A long-lived answer: the head now, then each piece as `body` writes it.
    /// A client that went away ends it at its next write, and `stop` the same.
    private func send(_ body: @escaping @Sendable (HTTPStreamWriter) async -> Void, head: Data,
                      on connection: any HTTPTransportConnection, left: @escaping @Sendable (Int) -> Void) {
        connection.send(head) { _ in }
        watchForTheEnd(of: connection)
        let queue = self.queue
        let writer = HTTPStreamWriter { [weak self] data in
            await withCheckedContinuation { written in
                queue.async {
                    guard let self else { return written.resume(returning: false) }
                    self.write(HTTPResponse.chunk(data), on: connection) { written.resume(returning: $0) }
                }
            }
        }
        Task {
            await body(writer)
            left(0)
            connection.send(HTTPResponse.lastChunk) { _ in connection.close() }
        }
    }

    /// Nothing more is read as a request on a connection that holds a stream:
    /// a read only tells when the client has gone.
    private func watchForTheEnd(of connection: any HTTPTransportConnection) {
        connection.receive(atMost: 1 << 12) { [weak self] read in
            if case .bytes(_, isLast: false) = read {
                self?.watchForTheEnd(of: connection)
            } else {
                connection.close()
            }
        }
    }
}
