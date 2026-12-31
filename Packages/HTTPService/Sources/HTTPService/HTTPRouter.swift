import Foundation

/// Routes by method and path. A pattern's `:name` segment matches one segment
/// and hands it to the handler as `request.parameters[name]`; a trailing
/// `*name` takes the rest of the path.
///
/// A path that some route matches with another method is answered 405, not
/// 404, so a client calling `PUT` where only `GET` exists hears which mistake
/// it made.
public struct HTTPRouter: Sendable {
    public typealias Handler = @Sendable (HTTPRequest) async throws -> HTTPResponse

    struct Route: Sendable {
        let method: String
        let pattern: [String]
        /// The body this route alone accepts; nil is the server's default.
        /// Asked at each request: an administrator may change one.
        let bodyLimit: @Sendable () -> Int?
        let access: HTTPAccess
        let handler: Handler
    }

    private var routes: [Route] = []

    public init() {}

    /// `maxBodyBytes` gives this route a body limit of its own, in place of the
    /// server's rather than in addition to it — an upload route exists to take
    /// more than every other route does (`Design/SERVER_HEADLESS_PLAN.md`
    /// decision 12). An `.open` route that names none takes no body.
    /// `access` is who may call it: any token by default, the
    /// rights it names, or — for the console's sign-in alone — nobody's.
    public mutating func add(_ method: String, _ pattern: String, maxBodyBytes: Int? = nil,
                             access: HTTPAccess = .token, _ handler: @escaping Handler) {
        add(method, pattern, bodyLimit: { maxBodyBytes }, access: access, handler)
    }

    /// The same, with a limit that may change while the server runs.
    public mutating func add(_ method: String, _ pattern: String, bodyLimit: @escaping @Sendable () -> Int?,
                             access: HTTPAccess = .token, _ handler: @escaping Handler) {
        routes.append(Route(method: method.uppercased(),
                            pattern: pattern.split(separator: "/").map(String.init),
                            bodyLimit: bodyLimit,
                            access: access,
                            handler: handler))
    }

    /// The body limit and the access of the route that will answer `method`
    /// and `path`, or nil when none will. The server asks this once the
    /// headers are in, before it reads the body (`Design/SERVER_HEADLESS_PLAN.md`
    /// §5).
    public func route(method: String, path: String) -> (maxBodyBytes: Int?, access: HTTPAccess)? {
        let segments = path.split(separator: "/").map(String.init)
        for route in routes {
            guard Self.match(route.pattern, segments) != nil else { continue }
            guard route.method == method || (method == "HEAD" && route.method == "GET") else { continue }
            return (route.bodyLimit(), route.access)
        }
        return nil
    }

    /// The routes `table` names and no other, for an entrance that lists what
    /// it serves. A name no route has is an error: the table and the routes
    /// went apart.
    public func only(_ table: [(method: String, pattern: String)]) throws -> HTTPRouter {
        var router = HTTPRouter()
        for name in table {
            let pattern = name.pattern.split(separator: "/").map(String.init)
            guard let route = routes.first(where: { $0.method == name.method && $0.pattern == pattern }) else {
                throw HTTPError(.internalError, "no route is \(name.method) \(name.pattern)")
            }
            router.routes.append(route)
        }
        return router
    }

    /// Every route of `other`, under its own patterns.
    public mutating func merge(_ other: HTTPRouter) {
        routes += other.routes
    }

    /// The same routes, each answered through `around`, which is
    /// told the route's own method and pattern: a path is written in many ways.
    public func through(_ around: @escaping @Sendable (_ route: (method: String, pattern: String), HTTPRequest, Handler) async throws -> HTTPResponse) -> HTTPRouter {
        var router = HTTPRouter()
        router.routes = routes.map { route in
            let name = (method: route.method, pattern: "/" + route.pattern.joined(separator: "/"))
            return Route(method: route.method, pattern: route.pattern, bodyLimit: route.bodyLimit, access: route.access,
                  handler: { try await around(name, $0, route.handler) })
        }
        return router
    }

    public func handle(_ request: HTTPRequest) async -> HTTPResponse {
        let segments = request.segments
        var pathMatched = false
        for route in routes {
            guard let parameters = Self.match(route.pattern, segments) else { continue }
            pathMatched = true
            // HEAD is answered by the GET route, without its body.
            guard route.method == request.method
                    || (request.method == "HEAD" && route.method == "GET") else { continue }
            var matched = request
            matched.parameters = parameters
            do {
                try Self.check(route.access, request.principal)
                var response = try await route.handler(matched)
                if request.method == "HEAD" {
                    response.headers["content-length"] = String(response.body.count)
                    response.body = Data()
                }
                return response
            } catch let error as HTTPError {
                return .error(error)
            } catch {
                return .error(HTTPError(.internalError, "\(error)"))
            }
        }
        return pathMatched
            ? .error(HTTPError(.methodNotAllowed, "\(request.method) is not served at \(request.path)"))
            : .error(HTTPError(.notFound, "nothing is served at \(request.path)"))
    }

    /// The rights a route names, on the principal the server set. A route
    /// that names rights refuses a request with no principal at all — one a
    /// test or a caller handed in directly — rather than serving it.
    static func check(_ access: HTTPAccess, _ principal: HTTPPrincipal?) throws {
        guard case .rights(let rights) = access else { return }
        guard let principal else { throw HTTPError(.unauthorized, "a bearer token is required") }
        try principal.require(rights)
    }

    static func match(_ pattern: [String], _ segments: [String]) -> [String: String]? {
        var parameters: [String: String] = [:]
        for (index, part) in pattern.enumerated() {
            if part.hasPrefix("*") {
                parameters[String(part.dropFirst())] = segments.dropFirst(index).joined(separator: "/")
                return parameters
            }
            guard index < segments.count else { return nil }
            if part.hasPrefix(":") {
                parameters[String(part.dropFirst())] = segments[index]
            } else if part != segments[index] {
                return nil
            }
        }
        return pattern.count == segments.count ? parameters : nil
    }
}
