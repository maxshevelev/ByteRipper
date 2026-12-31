import CASService
import CodeAnalysis
import Foundation
import GhidraHost
import HTTPService
import ServerAuth
import ServerConsole
import ServerSite

/// The entrance for people outside the server's own network
/// (`Design/SERVER_ACCOUNTS.md` §9): a listener of its own on a Unix socket,
/// which only this user and root may open, so that whoever speaks on it is the
/// proxy in front. It serves the routes listed here and no other. There is
/// none unless the configuration names the socket.
///
/// Stage 1: an account's token reads the published analyses. Nothing here
/// starts Ghidra. The site, where a person sees to their own account, is served
/// only where the configuration names its address.
enum PublicEntrance {
    /// Everything this entrance serves. A route the server gains is not here
    /// until somebody writes it here.
    static let routes: [(method: String, pattern: String)] = {
        let cas = ServedStoreProtocol.prefix, ghidra = GhidraRoutes.prefix
        return [
            ("GET", "\(cas)/hello"),
            ("GET", "\(cas)/objects/:sha"),
            ("GET", "\(cas)/objects/:sha/root"),
            ("GET", "\(cas)/objects/:sha/index"),
            ("POST", "\(cas)/objects/parts"),
            ("GET", "\(cas)/analyses"),
            ("GET", "\(cas)/analyses/:module"),
            ("GET", "\(cas)/reviews/:module"),
            ("GET", "\(cas)/guids"),
            ("GET", "\(cas)/registers"),
            ("GET", "\(cas)/registers/:chip"),
            ("GET", "\(cas)/library"),
            ("GET", "\(cas)/library/history/:id"),
            ("GET", "\(cas)/translations"),
            ("GET", "\(cas)/translations/:module"),
            ("GET", "\(cas)/changes"),
            ("GET", "\(cas)/heartbeat"),
            ("POST", "\(ghidra)/catalog"),
            ("POST", "\(ghidra)/issues"),
            ("GET", "\(ghidra)/issues/mine"),
            ("POST", "\(ghidra)/issues/:id/confirm"),
        ]
    }()

    /// The rights a token has here, whatever it has inside. With these the
    /// server also tells the app that an agent only reads
    /// (`CASService.agentTools`), so no tool is listed that answers 404.
    static let rights: Set<HTTPRight> = [.casRead]

    /// The last stop: the proxy's connections are everybody's.
    static let connections = 512

    /// The limits that protect the server, as the console names them.
    static func own(_ sizes: EntranceLimits.Sizes = .init()) -> [String: Int] {
        ["held": sizes.held, "working": sizes.working, "waits": sizes.waits, "together": sizes.together,
         "memory": sizes.memory, "account_memory": sizes.accountMemory, "indexes": sizes.indexes,
         "strangers": sizes.strangers, "connections": connections]
    }

    /// No body here is longer: a list of names, a question, a report.
    static let maxBodyBytes = 1 << 20

    /// `all` is what the server serves inside. The store's routes are made anew,
    /// without the modules' own images; so are a report's, with its limit, and
    /// its confirmation's: their words are marked as from outside.
    static func router(cas: CASService, all: HTTPRouter, ghidra host: GhidraHost?, tokens: TokenStore,
                       book: EntranceBook, site: Site? = nil,
                       log: @escaping @Sendable (String) -> Void = { _ in }) throws -> HTTPRouter {
        var router = cas.routes(outside: true)
        if let host {
            router.add("POST", "\(GhidraRoutes.prefix)/issues", maxBodyBytes: 256 << 10, access: .token) { request in
                guard let account = request.principal?.account else {
                    throw HTTPError(.unauthorized, "a token of this server is required")
                }
                do {
                    return try await GhidraRoutes.report(request, to: host, limit: .init(
                        count: book.limit(.openReports, of: account), reporters: try Console.holders(of: account, in: tokens)),
                        outside: true)
                } catch let error as HTTPError where error.status.code == 429 {
                    book.count(account, token: request.principal?.id ?? "") { $0.refuse(.openReports) }
                    throw error
                }
            }
            router.add("POST", "\(GhidraRoutes.prefix)/issues/:id/confirm", maxBodyBytes: 32 << 10, access: .token) { request in
                try await GhidraRoutes.confirm(request, to: host, outside: true)
            }
        }
        router.merge(all)
        site?.add(to: &router)
        let ghidra = GhidraRoutes.prefix
        return try router.only(routes + (site == nil ? [] : Site.routes)).through { route, request, handler in
            try await OutsideWords.guarded(request, log: { log("public \($0)") }) { request in
                var response = try await handler(request)
                if route.pattern == "\(ghidra)/catalog" {
                    response.body = try OutsideWords.catalogue(response.body)
                } else if route.pattern.hasPrefix("\(ghidra)/issues/") {
                    let words = try OutsideWords(for: request.principal?.account, in: tokens)
                    let own = try request.principal?.account.map { try Console.holders(of: $0, in: tokens) } ?? []
                    response.body = try words.reports(response.body, own: own.union([GhidraRoutes.holder(request)]))
                }
                return response
            }
        }
    }

    /// The site of the accounts in `authorizer`, at `origin`.
    static func site(origin: String, authorizer: ServerAuthorizer, book: EntranceBook, ghidra host: GhidraHost?,
                     log: @escaping @Sendable (String) -> Void) throws -> Site {
        let tokens = authorizer.tokens
        return try Site(door: SiteDoor(database: tokens.database, accounts: authorizer.accounts), accounts: authorizer.accounts,
                    tokens: tokens, records: .init(
                        usage: { .object(try Console.usage(of: $0, in: book, tokens: tokens)) },
                        issues: { account in
                            let own = try await host?.issues?.list(of: Console.holders(of: account, in: tokens)) ?? []
                            return .init(rows: own.prefix(SiteRecords.most).map { SiteRecords.issue($0, texts: false, nil) }, all: own.count)
                        }, issue: { account, id in
                            let words = try OutsideWords(for: account, in: tokens)
                            return try await host?.issues?.list(of: Console.holders(of: account, in: tokens)).first { $0.id == id }
                                .map { SiteRecords.issue($0, texts: true, words) }
                        }, tickets: { account in
                            let holders = try Console.holders(of: account, in: tokens), own = await host?.tickets?.list(of: holders) ?? []
                            return .init(rows: own.prefix(SiteRecords.most).map { SiteRecords.ticket($0, of: holders, texts: false, nil) }, all: own.count)
                        }, ticket: { account, module in
                            let holders = try Console.holders(of: account, in: tokens), words = try OutsideWords(for: account, in: tokens)
                            return await host?.tickets?.list(of: holders).first { $0.module == module }
                                .map { SiteRecords.ticket($0, of: holders, texts: true, words) }
                        }),
                    origin: origin, sender: { client(of: $0).map(EntranceLimits.sender) }, log: { log("public \($0)") })
    }

    /// What every answer here carries, a refusal too. The header that keeps a
    /// browser to HTTPS is short: it holds for the host's other ports as well,
    /// the console's under the long name too, and for an app that reads here.
    static let headers = [
        "content-security-policy": "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; "
            + "form-action 'none'; base-uri 'none'; frame-ancestors 'none'",
        "referrer-policy": "no-referrer", "strict-transport-security": "max-age=86400",
        "x-content-type-options": "nosniff", "x-frame-options": "DENY", "x-robots-tag": "noindex",
    ]

    static func server(socket: URL, router: HTTPRouter, tokens: TokenStore, book: EntranceBook, site: Site? = nil,
                       limits given: EntranceLimits? = nil, addresses: EntranceAddresses? = nil,
                       misplaced: @escaping @Sendable (String, String) -> Void = { _, _ in },
                       log: @escaping @Sendable (String) -> Void) -> HTTPServer {
        let limits = given ?? EntranceLimits(book: book, log: { log("public \($0)") })
        var configuration = HTTPServer.Configuration(
            authorizer: PublicAuthorizer(tokens: tokens, limits: limits, site: site, misplaced: misplaced, log: log),
            maxBodyBytes: maxBodyBytes,
            log: { log("public \($0)") },
            screen: { client(of: $0) == nil ? HTTPError(.badRequest, "the request names no sender") : site?.screen($0) })
        configuration.headers = headers
        configuration.onRequest = addresses.map { addresses in { addresses.count($0) } }
        configuration.socket = socket.path
        configuration.client = { client(of: $0) }
        configuration.hidesNothingServed = true
        configuration.gate = limits
        configuration.patience.send = 60
        configuration.patience.wholeBody = 60
        configuration.connections = connections
        return HTTPServer(configuration: configuration, router: router)
    }

    /// The socket's folder, made when there is none. It is what keeps others
    /// off the socket from the moment it is bound, so one that anybody but the
    /// server's user may open is refused, a mounted one too.
    static func prepareFolder(of socket: URL) throws {
        let folder = socket.deletingLastPathComponent().path
        let files = FileManager.default
        if !files.fileExists(atPath: folder) {
            try files.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let found = try files.attributesOfItem(atPath: folder)
        guard found[.type] as? FileAttributeType == .typeDirectory,
              (found[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid(),
              let mode = (found[.posixPermissions] as? NSNumber)?.intValue, mode & 0o077 == 0 else {
            throw ServerCommand.Failure(description: "the public entrance does not start: \(folder) has to be a folder of the "
                + "server's own user (\(geteuid())), closed to everybody else (mode 700)")
        }
    }

    /// The one address the proxy names. The parser refuses a second header;
    /// a list of addresses is a proxy that passes on what a caller wrote.
    static func client(of request: HTTPRequest) -> String? {
        guard let text = request.headers["x-forwarded-for"] else { return nil }
        var v4 = in_addr(), v6 = in6_addr()
        // A Mac's `inet_pton` takes a zone after the address ("fe80::1%eth0"),
        // Linux's refuses it, and so does the entrance.
        guard !text.contains("%") else { return nil }
        return inet_pton(AF_INET, text, &v4) == 1 || inet_pton(AF_INET6, text, &v6) == 1 ? text : nil
    }
}

/// Takes the token of an account and no other, and at the site its session and
/// no other. An administrator's and one of
/// nobody's are answered as a token this server does not know: a stranger who
/// found one learns nothing from the answer.
struct PublicAuthorizer: HTTPAuthorizer {
    let tokens: TokenStore
    let limits: EntranceLimits
    var site: Site?
    /// Told of a token refused here, its name and why: `admin` or `no_account`.
    var misplaced: @Sendable (String, String) -> Void = { _, _ in }
    let log: @Sendable (String) -> Void

    func principal(for request: HTTPRequest) throws -> HTTPPrincipal {
        if Site.isSite(request) {
            if let signedIn = try site?.principal(for: request) { return signedIn }
            guard limits.visitor(from: PublicEntrance.client(of: request) ?? "") else {
                throw HTTPError(.tooManyRequests, "too many requests: wait a minute")
            }
            throw HTTPError(.unauthorized, "sign in first")
        }
        let known = try HTTPBearer.token(request.headers["authorization"]).flatMap { try tokens.principal(for: $0) }
        guard let known, known.account != nil, !known.rights.contains(.admin) else {
            // Told of beyond the address's share too: who tries out a list of
            // found tokens is past it soon.
            if let known, limits.tells(ofToken: known.id) {
                misplaced(known.name, known.rights.contains(.admin) ? "admin" : "no_account")
            }
            guard limits.stranger(from: PublicEntrance.client(of: request) ?? "") else {
                throw HTTPError(.tooManyRequests, "too many requests without a token of this server")
            }
            if let known {
                // Used in the wrong place, or lost: worth a look either way.
                log("public: the token \"\(HTTPServer.loggable(known.name))\" is refused here: "
                    + (known.rights.contains(.admin) ? "it is an administrator's" : "it is no account's"))
            }
            throw HTTPError(.unauthorized, "a token of this server is required")
        }
        return HTTPPrincipal(id: known.id, name: known.name, rights: known.rights.intersection(PublicEntrance.rights),
                             account: known.account, login: known.login, readOnly: true, mayAnalyse: known.mayAnalyse)
    }
}
