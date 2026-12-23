import Foundation
import HTTPTransport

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
        receive(on: connection, parser: HTTPParser(
            maxBodyBytes: configuration.maxBodyBytes,
            admit: { Self.admit($0, router: router, authorizer: authorizer, screen: screen) }))
    }

    /// Who a request is, decided from its headers before its body is read: an
    /// open route asks for nobody, every other path — a route or not, so a
    /// stranger learns nothing of what is served — for a token the authorizer
    /// accepts (`Design/SERVER_HEADLESS_PLAN.md` §5).
    static func admit(_ head: HTTPRequest, router: HTTPRouter, authorizer: any HTTPAuthorizer,
                      screen: (@Sendable (HTTPRequest) -> HTTPError?)? = nil) -> HTTPParser.Admission {
        if let refusal = screen?(head) { return .refuse(refusal) }
        let route = router.route(method: head.method, path: head.path)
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

    private func receive(on connection: any HTTPTransportConnection, parser: HTTPParser) {
        var parser = parser
        switch parser.next() {
        case .request(let request):
            answer(request, on: connection, parser: parser)
            return
        case .refused(let status, let message):
            send(.error(HTTPError(status, message)), on: connection, keepAlive: false)
            return
        case .denied(let request, let error, let canContinue):
            report(HTTPActivity(method: request.method, path: request.path, status: error.status,
                                duration: 0, principal: request.principal, peer: connection.peer))
            let keepAlive = canContinue && request.headers["connection"]?.lowercased() != "close"
            send(.error(error), on: connection, keepAlive: keepAlive)
            if keepAlive { receive(on: connection, parser: parser) }
            return
        case .needMore:
            break
        }
        connection.receive(atMost: 1 << 20) { [weak self, parser] read in
            guard let self else { return }
            guard case .bytes(let data, let isLast) = read, !(isLast && data.isEmpty) else {
                connection.close()
                return
            }
            var fed = parser
            fed.feed(data)
            self.receive(on: connection, parser: fed)
        }
    }

    private func answer(_ request: HTTPRequest, on connection: any HTTPTransportConnection, parser: HTTPParser) {
        let keepAlive = request.headers["connection"]?.lowercased() != "close"
        let router = self.router
        let id = UUID()
        let started = Date()
        let peer = connection.peer
        var request = request
        request.peer = peer
        // The call is reported twice under one id: the console shows it while
        // the route works, then the answer takes its place.
        report(HTTPActivity(id: id, method: request.method, path: request.path, phase: .started,
                            started: started, principal: request.principal, peer: peer))
        Task {
            let response = await router.handle(request)
            self.report(HTTPActivity(id: id, method: request.method, path: request.path, phase: .finished,
                                     started: started, status: response.status,
                                     duration: Date().timeIntervalSince(started),
                                     principal: request.principal, peer: peer))
            self.queue.async {
                if let stream = response.stream {
                    self.send(stream, head: response.streamHead(), on: connection)
                    return
                }
                self.send(response, on: connection, keepAlive: keepAlive)
                if keepAlive { self.receive(on: connection, parser: parser) }
            }
        }
    }

    /// One report of a request, to the log and to the activity rows. A
    /// request's start is for the activity only: the log keeps one line per
    /// answered request, as it always has.
    private func report(_ activity: HTTPActivity) {
        if activity.phase == .finished, let status = activity.status {
            let milliseconds = Int((activity.duration * 1000).rounded())
            configuration.log?("\(activity.method) \(activity.path) \(status.code) \(milliseconds) ms")
        }
        configuration.onRequest?(activity)
    }

    private func send(_ response: HTTPResponse, on connection: any HTTPTransportConnection, keepAlive: Bool) {
        connection.send(response.serialized(keepAlive: keepAlive)) { _ in
            if !keepAlive { connection.close() }
        }
    }

    /// A long-lived answer: the head now, then each piece as `body` writes it.
    /// A client that went away ends it at its next write, and `stop` the same.
    private func send(_ body: @escaping @Sendable (HTTPStreamWriter) async -> Void, head: Data,
                      on connection: any HTTPTransportConnection) {
        connection.send(head) { _ in }
        watchForTheEnd(of: connection)
        let writer = HTTPStreamWriter { data in
            await withCheckedContinuation { written in
                connection.send(HTTPResponse.chunk(data)) { written.resume(returning: $0) }
            }
        }
        Task {
            await body(writer)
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
