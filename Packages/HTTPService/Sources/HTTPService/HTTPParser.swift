import Foundation

/// Reads requests out of a connection's bytes as they arrive.
///
/// Pure, so a request split across reads, two requests in one read and every
/// refusal are tested without a socket. A body is read by `Content-Length`
/// only: the server's clients are `URLSession` and the skill, which send a
/// length, and a chunked upload is refused with 411 rather than half-supported.
public struct HTTPParser: Sendable {
    public enum Result: Equatable {
        case needMore
        case request(HTTPRequest)
        case refused(HTTPStatus, String)
        /// What `admit` refused, with the head it was asked about. Its body is
        /// never read: `canContinue` says whether the connection may go on —
        /// only when there was no body to skip.
        case denied(HTTPRequest, HTTPError, canContinue: Bool)
    }

    /// What the server answers about a request once its headers are in.
    public enum Admission: Equatable, Sendable {
        /// Read the body, up to `maxBodyBytes` (nil: the parser's default),
        /// and hand the request on as `principal`'s.
        case admit(maxBodyBytes: Int?, principal: HTTPPrincipal?)
        case refuse(HTTPError)
    }

    public var maxHeaderBytes = 64 * 1024
    public var maxBodyBytes: Int
    /// Asked once the request line and headers are in, with an empty body:
    /// whether to read the body at all, how much of it a route takes, and as
    /// whose (`Design/SERVER_HEADLESS_PLAN.md` §5). A request without a token
    /// is refused here, before the server holds its body. nil admits every
    /// request with the default limit.
    public var admit: (@Sendable (HTTPRequest) -> Admission)?

    private var buffer = Data()
    /// The answer for the request at the front of `buffer`, kept while its
    /// body arrives so `admit` is asked once per request.
    private var admitted: Admission?

    public init(maxBodyBytes: Int, admit: (@Sendable (HTTPRequest) -> Admission)? = nil) {
        self.maxBodyBytes = maxBodyBytes
        self.admit = admit
    }

    /// What the bytes still to come belong to, after `next` said `needMore`.
    enum Awaited: Equatable { case request, headers, body(known: Bool) }

    /// `known`: the body is a request's whose sender the server knows.
    var awaited: Awaited {
        if case .admit(_, let principal) = admitted { return .body(known: principal != nil) }
        return buffer.isEmpty ? .request : .headers
    }

    public mutating func feed(_ data: Data) {
        buffer.append(data)
    }

    /// The next whole request, if the bytes so far hold one.
    public mutating func next() -> Result {
        let separator = Data("\r\n\r\n".utf8)
        guard let end = buffer.range(of: separator) else {
            return buffer.count > maxHeaderBytes
                ? .refused(.headersTooLarge, "the request's headers are longer than \(maxHeaderBytes) bytes")
                : .needMore
        }
        guard end.lowerBound - buffer.startIndex <= maxHeaderBytes else {
            return .refused(.headersTooLarge, "the request's headers are longer than \(maxHeaderBytes) bytes")
        }
        guard let head = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8) else {
            return .refused(.badRequest, "the request's headers are not UTF-8")
        }
        // One reading only: a proxy in front may send many clients' requests
        // over one connection, and a line the two read differently makes a part
        // of one client's request the next client's. So nothing is guessed, and
        // the lines are read by their bytes: a `Character` can hold a colon and
        // an accent, and a no-break space counts as white space.
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.contains(where: { $0.utf8.contains { $0 == 0x0D || $0 == 0x0A || $0 == 0 } }) else {
            return .refused(.badRequest, "a lone line end or a zero in the request's headers")
        }
        let start = lines.removeFirst()
        let requestLine = start.split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, !start.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
              ["HTTP/1.1", "HTTP/1.0"].contains(where: { $0.utf8.elementsEqual(requestLine[2].utf8) }) else {
            return .refused(.badRequest, "not an HTTP/1.x request line")
        }
        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.utf8.firstIndex(of: UInt8(ascii: ":")) else {
                return .refused(.badRequest, "a header line without a colon")
            }
            guard Self.isToken(line.utf8[..<colon]) else {
                return .refused(.badRequest, "a header's name is not one")
            }
            let name = String(decoding: line.utf8[..<colon], as: UTF8.self).lowercased()
            guard headers[name] == nil || !Self.once.contains(name) else {
                return .refused(.badRequest, "more than one \(name)")
            }
            var value = line.utf8[line.utf8.index(after: colon)...]
            while let first = value.first, first == 0x20 || first == 0x09 { value = value.dropFirst() }
            while let last = value.last, last == 0x20 || last == 0x09 { value = value.dropLast() }
            headers[name] = String(decoding: value, as: UTF8.self)
        }
        if headers["transfer-encoding"] != nil {
            return .refused(.lengthRequired, "send the body with a Content-Length")
        }
        var length = 0
        if let text = headers["content-length"] {
            guard text.utf8.allSatisfy({ (0x30...0x39).contains($0) }), let value = Int(text) else {
                return .refused(.badRequest, "Content-Length is not a number")
            }
            length = value
        }
        let target = String(requestLine[1])
        let (path, query) = Self.split(target)
        guard let path else { return .refused(.badRequest, "the path is not percent-encoded UTF-8") }
        var request = HTTPRequest(method: String(requestLine[0]), path: path, query: query, headers: headers)
        let admission = admitted ?? admit?(request) ?? .admit(maxBodyBytes: nil, principal: nil)
        let bodyStart = end.upperBound
        switch admission {
        case .refuse(let error):
            admitted = nil
            // A refused body is not read: with none to skip the next request
            // can follow, otherwise the connection goes.
            guard length == 0 else { return .denied(request, error, canContinue: false) }
            buffer = Data(buffer[bodyStart...])
            return .denied(request, error, canContinue: true)
        case .admit(let routeLimit, let principal):
            let limit = routeLimit ?? maxBodyBytes
            guard length <= limit else {
                admitted = nil
                return .refused(.payloadTooLarge, "the body is longer than \(limit) bytes")
            }
            guard buffer.endIndex - bodyStart >= length else {
                admitted = admission
                return .needMore
            }
            admitted = nil
            request.body = Data(buffer[bodyStart..<(bodyStart + length)])
            request.principal = principal
            buffer = Data(buffer[(bodyStart + length)...])
            return .request(request)
        }
    }

    /// The headers whose second line is refused: where a body ends, who asks
    /// and from where are said once. Of any other the last line counts.
    private static let once: Set = ["content-length", "host", "authorization", "x-forwarded-for"]

    /// A header's name (RFC 9110, 5.6.2).
    private static func isToken(_ name: some Collection<UInt8>) -> Bool {
        !name.isEmpty && name.allSatisfy {
            switch $0 {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"): return true
            default: return "!#$%&'*+-.^_`|~".utf8.contains($0)
            }
        }
    }

    static func split(_ target: String) -> (String?, [String: String]) {
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var segments: [String] = []
        for segment in parts[0].split(separator: "/", omittingEmptySubsequences: false) {
            guard let decoded = String(segment).removingPercentEncoding else { return (nil, [:]) }
            segments.append(decoded)
        }
        var query: [String: String] = [:]
        if parts.count == 2 {
            for pair in parts[1].split(separator: "&") {
                let field = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = String(field[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? ""
                let value = field.count == 2
                    ? String(field[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? ""
                    : ""
                query[name] = value
            }
        }
        return (segments.joined(separator: "/"), query)
    }
}

extension HTTPRequest: Equatable {
    public static func == (a: HTTPRequest, b: HTTPRequest) -> Bool {
        a.method == b.method && a.path == b.path && a.query == b.query
            && a.headers == b.headers && a.body == b.body && a.parameters == b.parameters
            && a.principal == b.principal
    }
}
