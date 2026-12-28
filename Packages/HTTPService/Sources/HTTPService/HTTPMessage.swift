import Foundation

/// One request as the server read it: the body is whole, read by its length.
public struct HTTPRequest: Sendable {
    public var method: String
    /// The path without its query, percent-decoded per segment.
    public var path: String
    public var query: [String: String]
    /// Header names in lower case; a repeated header keeps its last value.
    public var headers: [String: String]
    public var body: Data
    /// What the route matched for each `:name` in its pattern.
    public var parameters: [String: String] = [:]
    /// Whose token the request is served on, set by the server once its
    /// authorizer has answered; nil inside a test that calls a route directly.
    public var principal: HTTPPrincipal?
    /// The client's address as the connection has it (`host:port`), set by
    /// the server; nil inside a test that calls a route directly.
    public var peer: String?
    /// Whether the client is still there, for a route that works long; nil
    /// inside a test that calls a route directly.
    public var client: HTTPClientPresence?

    public init(method: String, path: String, query: [String: String] = [:],
                headers: [String: String] = [:], body: Data = Data(),
                principal: HTTPPrincipal? = nil, peer: String? = nil) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
        self.principal = principal
        self.peer = peer
    }

    /// Whether the client is on this machine: its address is a loopback one.
    /// A request with no known address is not.
    public var isFromLoopback: Bool { peer.map(Self.isLoopback) ?? false }

    /// `127.x.x.x:port`, `::1` with or without brackets, a zone or a port,
    /// and an IPv4-mapped `::ffff:127.x.x.x`.
    static func isLoopback(_ peer: String) -> Bool {
        var host = peer
        if host.hasPrefix("[") {
            host = String(host.dropFirst().prefix { $0 != "]" })
        } else if host.filter({ $0 == ":" }).count == 1, let colon = host.lastIndex(of: ":") {
            host = String(host[..<colon])
        }
        if let zone = host.firstIndex(of: "%") { host = String(host[..<zone]) }
        host = host.lowercased()
        if host.hasPrefix("::ffff:") { host = String(host.dropFirst(7)) }
        if host.hasPrefix("127.") { return true }
        // IPv6 with a port appended by the transport: "::1:52000".
        return host == "::1" || host.hasPrefix("::1:") && !host.dropFirst(4).contains(":")
    }

    public var segments: [String] { path.split(separator: "/").map(String.init) }

    /// The body as JSON, or a 400 to answer with.
    public func json<T: Decodable>(_ type: T.Type) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: body)
        } catch {
            throw HTTPError(.badRequest, "the body is not the JSON expected: \(Self.said(error))")
        }
    }

    /// What is wrong with the body, in words a person reads.
    private static func said(_ error: Error) -> String {
        func at(_ context: DecodingError.Context) -> String {
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? "it" : "`\(path)`"
        }
        switch error as? DecodingError {
        case .keyNotFound(let key, let context)?:
            return "`\((context.codingPath + [key]).map(\.stringValue).joined(separator: "."))` is missing"
        case .typeMismatch(_, let context)?, .valueNotFound(_, let context)?: return "\(at(context)) is of another type"
        case .dataCorrupted(let context)?: return "\(at(context)) does not read"
        default: return "\(error)"
        }
    }
}

public struct HTTPStatus: Equatable, Sendable {
    public let code: Int
    public let reason: String

    public init(_ code: Int, _ reason: String) {
        self.code = code
        self.reason = reason
    }

    public static let ok = HTTPStatus(200, "OK")
    public static let noContent = HTTPStatus(204, "No Content")
    public static let badRequest = HTTPStatus(400, "Bad Request")
    public static let unauthorized = HTTPStatus(401, "Unauthorized")
    public static let forbidden = HTTPStatus(403, "Forbidden")
    public static let notFound = HTTPStatus(404, "Not Found")
    public static let methodNotAllowed = HTTPStatus(405, "Method Not Allowed")
    public static let notModified = HTTPStatus(304, "Not Modified")
    public static let seeOther = HTTPStatus(303, "See Other")
    public static let conflict = HTTPStatus(409, "Conflict")
    public static let lengthRequired = HTTPStatus(411, "Length Required")
    public static let payloadTooLarge = HTTPStatus(413, "Payload Too Large")
    public static let headersTooLarge = HTTPStatus(431, "Request Header Fields Too Large")
    public static let unprocessable = HTTPStatus(422, "Unprocessable Content")
    public static let tooManyRequests = HTTPStatus(429, "Too Many Requests")
    public static let internalError = HTTPStatus(500, "Internal Server Error")
    public static let unavailable = HTTPStatus(503, "Service Unavailable")
}

/// Where a long-lived answer writes, one piece at a time.
public struct HTTPStreamWriter: Sendable {
    let send: @Sendable (Data) async -> Bool

    /// Puts `data` on the wire now. False once the client is gone: the answer
    /// has nobody left to write to, and should end.
    public func write(_ data: Data) async -> Bool {
        await send(data)
    }
}

public struct HTTPResponse: Sendable {
    public var status: HTTPStatus
    public var headers: [String: String]
    public var body: Data
    /// Each a `Set-Cookie` line of its own: a header the protocol repeats
    /// rather than joins, which `headers` cannot hold twice.
    public var cookies: [String] = []
    /// An answer that goes on: its pieces are written as they come, chunked,
    /// and the connection ends with it. `body` is not sent.
    public var stream: (@Sendable (HTTPStreamWriter) async -> Void)?

    public init(_ status: HTTPStatus = .ok, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    /// Sorted keys, so an answer is the same bytes for the same value.
    public static func json<T: Encodable>(_ value: T, status: HTTPStatus = .ok) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            return HTTPResponse(status, headers: ["content-type": "application/json"],
                                body: try encoder.encode(value))
        } catch {
            return .error(HTTPError(.internalError, "cannot encode the answer: \(error)"))
        }
    }

    public static func bytes(_ data: Data, type: String = "application/octet-stream") -> HTTPResponse {
        HTTPResponse(.ok, headers: ["content-type": type], body: data)
    }

    /// An answer the server pushes for as long as `body` runs and the client
    /// stays. The connection holds it and nothing else.
    public static func stream(type: String,
                              _ body: @escaping @Sendable (HTTPStreamWriter) async -> Void) -> HTTPResponse {
        var response = HTTPResponse(.ok, headers: ["content-type": type, "cache-control": "no-store"])
        response.stream = body
        return response
    }

    /// `{"error": "…"}`, the shape `byteripper-cas` refuses with — and
    /// `"rights"` beside it when the refusal names the rights a token lacks,
    /// so a client says which instead of reading the sentence
    /// (`Design/SERVER_HEADLESS_PLAN.md` decision 4). `"code"` is the refusal
    /// by name, when the call has a list of them (`Design/TOOL_CONTRACTS.md` §4).
    public static func error(_ error: HTTPError) -> HTTPResponse {
        struct Failure: Encodable {
            let error: String
            let rights: [String]?
            let code: String?
        }
        var response = json(Failure(error: error.message, rights: error.rights.isEmpty ? nil : error.rights.map(\.rawValue),
                            code: error.code),
                    status: error.status)
        response.headers["retry-after"] = error.retryAfter.map(String.init)
        return response
    }

    /// The bytes on the wire, with `Content-Length` and the connection's fate.
    func serialized(keepAlive: Bool) -> Data {
        var head = "HTTP/1.1 \(status.code) \(status.reason)\r\n"
        var fields = headers
        // A 304 has no body, and a length would be read as the unchanged one's.
        if status != .notModified { fields["content-length"] = String(body.count) }
        fields["connection"] = keepAlive ? "keep-alive" : "close"
        for name in fields.keys.sorted() {
            head += "\(name): \(fields[name]!)\r\n"
        }
        for cookie in cookies {
            head += "set-cookie: \(cookie)\r\n"
        }
        head += "\r\n"
        var data = Data(head.utf8)
        data.append(body)
        return data
    }

    /// The head of a `stream` answer: chunked, no length, and the last on its
    /// connection.
    func streamHead() -> Data {
        var head = "HTTP/1.1 \(status.code) \(status.reason)\r\n"
        var fields = headers
        fields["transfer-encoding"] = "chunked"
        fields["connection"] = "close"
        for name in fields.keys.sorted() {
            head += "\(name): \(fields[name]!)\r\n"
        }
        head += "\r\n"
        return Data(head.utf8)
    }

    /// One piece of a `stream` answer on the wire.
    static func chunk(_ data: Data) -> Data {
        var chunk = Data((String(data.count, radix: 16) + "\r\n").utf8)
        chunk.append(data)
        chunk.append(Data("\r\n".utf8))
        return chunk
    }

    /// What ends a `stream` answer.
    static let lastChunk = Data("0\r\n\r\n".utf8)
}

/// A refusal a route throws; the server answers it as `HTTPResponse.error`.
public struct HTTPError: Error, Equatable, Sendable, CustomStringConvertible {
    public let status: HTTPStatus
    public let message: String
    /// The rights a 403 is about, when a route's access named them: the
    /// answer carries them as values, so a client names the rights to add
    /// rather than reading them out of a sentence.
    public let rights: [HTTPRight]
    /// The refusal by name, when the call has a list of them.
    public let code: String?
    /// Seconds after which asking again makes sense.
    /// It promises that the call was not begun: clients repeat any method on it.
    public let retryAfter: Int?

    public init(_ status: HTTPStatus, _ message: String, rights: [HTTPRight] = [], code: String? = nil,
                retryAfter: Int? = nil) {
        self.retryAfter = retryAfter
        self.code = code
        self.status = status
        self.message = message
        self.rights = rights
    }

    public var description: String { "\(status.code) \(message)" }
}
