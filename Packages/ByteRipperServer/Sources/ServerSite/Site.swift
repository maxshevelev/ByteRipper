import AgentKit
import Foundation
import HTTPService
import ServerAuth

/// The site at the public entrance (`Design/SERVER_ACCOUNTS.md` §9): a
/// person's own account, its tokens, what they used and what was reported with
/// them. Of the session's account alone, an administrator's too: nothing here
/// takes an account, or asks what a person may do elsewhere.
public struct Site: Sendable {
    /// What the server knows of one account, in the shapes the console shows.
    public struct Records: Sendable {
        let usage: @Sendable (_ account: String) throws -> JSONValue
        let issues: @Sendable (_ account: String) async throws -> Newest
        let issue: @Sendable (_ account: String, _ id: String) async throws -> JSONValue?
        let tickets: @Sendable (_ account: String) async throws -> Newest
        let ticket: @Sendable (_ account: String, _ module: String) async throws -> JSONValue?

        /// The newest rows, without their texts, and how many there are: of
        /// those still open, and of the closed ones apart, so that no number of
        /// closed ones keeps an open one off the list.
        public struct Newest: Sendable {
            public typealias Part = (rows: [JSONValue], all: Int)
            let open: [JSONValue], allOpen: Int, closed: [JSONValue], allClosed: Int
            public init(open: Part, closed: Part) {
                (self.open, allOpen, self.closed, allClosed) = (open.rows, open.all, closed.rows, closed.all)
            }
            var json: JSONValue {
                ["rows": .array(open), "all": .int(Int64(allOpen)),
                 "closed": ["rows": .array(closed), "all": .int(Int64(allClosed))]]
            }
        }

        public init(usage: @escaping @Sendable (_ account: String) throws -> JSONValue,
                    issues: @escaping @Sendable (_ account: String) async throws -> Newest,
                    issue: @escaping @Sendable (_ account: String, _ id: String) async throws -> JSONValue?,
                    tickets: @escaping @Sendable (_ account: String) async throws -> Newest,
                    ticket: @escaping @Sendable (_ account: String, _ module: String) async throws -> JSONValue?) {
            self.usage = usage
            self.issues = issues
            self.issue = issue
            self.tickets = tickets
            self.ticket = ticket
        }
    }

    public static let prefix = "/site/v1"
    static let session = "__Host-byteripper-site", browser = "__Host-byteripper-browser"

    /// Everything the site serves, for the entrance's table.
    public static let routes = SitePages.routes + calls

    static let calls: [(method: String, pattern: String)] = [
        ("POST", "\(prefix)/sign-in"),
        ("POST", "\(prefix)/sign-out"),
        ("POST", "\(prefix)/sign-out-everywhere"),
        ("GET", "\(prefix)/me"),
        ("POST", "\(prefix)/password"),
        ("POST", "\(prefix)/profile"),
        ("GET", "\(prefix)/tokens"),
        ("POST", "\(prefix)/tokens"),
        ("POST", "\(prefix)/tokens/:id/rotate"),
        ("POST", "\(prefix)/tokens/:id/revoke"),
        ("GET", "\(prefix)/usage"),
        ("GET", "\(prefix)/issues"),
        ("GET", "\(prefix)/issues/:id"),
        ("GET", "\(prefix)/tickets"),
        ("GET", "\(prefix)/tickets/:id"),
    ]

    private let pages: SitePages
    private let door: SiteDoor
    private let accounts: AccountStore
    private let tokens: TokenStore
    private let records: Records
    /// The one address the site is at, as a browser names it.
    private let origin: String
    /// Who sent the request, as the entrance's limits count senders.
    private let sender: @Sendable (HTTPRequest) -> String?
    private let log: @Sendable (String) -> Void
    private let signIns = SignInLines()

    public init(door: SiteDoor, accounts: AccountStore, tokens: TokenStore, records: Records, origin: String,
                sender: @escaping @Sendable (HTTPRequest) -> String?, log: @escaping @Sendable (String) -> Void) throws {
        pages = try SitePages()
        self.door = door
        self.accounts = accounts
        self.tokens = tokens
        self.records = records
        self.origin = origin
        self.sender = sender
        self.log = log
    }

    /// Whether this path is one of the site's, its pages aside. By its segments, as the router
    /// reads them: `//site` is the site too.
    public static func isSite(_ request: HTTPRequest) -> Bool { request.segments.first == "site" }

    /// Whether nobody has to be signed in for it: the pages, which hold nothing
    /// of an account, and signing in.
    public static func isOpen(_ request: HTTPRequest) -> Bool {
        let path = request.segments
        return isSite(request) || path.isEmpty || path.first == "assets" || SitePages.pages.contains("/" + path.joined(separator: "/"))
    }

    /// `https://name`, with a port where it is not 443: what a browser sends as
    /// `Origin`, which is compared whole. Nil for anything else.
    public static func origin(_ text: String) -> String? {
        text.range(of: "^https://[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[1-9][0-9]{0,4})?\\z", options: .regularExpression) != nil
            && !text.hasSuffix(":443") ? text : nil
    }

    // MARK: - Who a request is

    /// Looked at before the route and the session, so that no change is without
    /// it: signing in and out as well. A browser sends `Origin` with every POST,
    /// and lets no other site choose it; a JSON body is what no form sends.
    public func screen(_ request: HTTPRequest) -> HTTPError? {
        guard Self.isSite(request), request.method != "GET", request.method != "HEAD" else { return nil }
        guard request.headers["origin"] == origin else { return HTTPError(.forbidden, "this request is not from the site's own page") }
        let type = request.headers["content-type"]?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        guard type == "application/json" else { return HTTPError(.badRequest, "the body has to be JSON") }
        return nil
    }

    /// The session's cookie and nothing else: a bearer token is not looked at,
    /// so that a lost one makes no further ones. No rights: none are asked for
    /// here, and none are to be had elsewhere.
    public func principal(for request: HTTPRequest) throws -> HTTPPrincipal? {
        guard let id = ServerAuthorizer.cookie(Self.session, in: request.headers),
              let account = try door.sessions.account(id) else { return nil }
        return HTTPPrincipal(id: EntranceBook.site, name: account.login, rights: [], account: account.id, login: account.login,
                             readOnly: true, mayAnalyse: false)
    }

    // MARK: - Routes

    public func add(to router: inout HTTPRouter) {
        pages.add(to: &router)
        router.add("POST", "\(Self.prefix)/sign-in", maxBodyBytes: 4096, access: .open) { request in
            await answer { try await signIn(request) }
        }
        add("POST", "sign-out", temporary: true, to: &router) { request, _ in
            if let id = ServerAuthorizer.cookie(Self.session, in: request.headers) { try door.sessions.end(id) }
            return Self.signedOut
        }
        add("POST", "sign-out-everywhere", to: &router) { _, account in
            try door.sessions.endAll(of: account.id)
            return Self.signedOut
        }
        add("GET", "me", temporary: true, to: &router) { _, account in Self.json(Self.me(account)) }
        add("POST", "password", temporary: true, to: &router) { request, account in
            struct Change: Decodable { let old: String; let new: String }
            let change = try request.json(Change.self)
            guard let sender = sender(request) else { throw Self.noSender }
            do {
                let entered = try await door.changePassword(of: account, from: change.old, to: change.new, address: sender)
                log("site: \(account.login) changed the password")
                return Self.signedIn(entered)
            } catch let error as HTTPError where error.status == .unauthorized {
                // Not a session that has ended.
                throw HTTPError(.unauthorized, "the current password is wrong", code: "wrong_password")
            }
        }
        add("POST", "profile", to: &router) { request, account in
            struct Change: Decodable { let name: String }
            return Self.json(Self.me(try door.rename(account, to: try request.json(Change.self).name)))
        }
        add("GET", "tokens", to: &router) { _, account in
            // Those in use, then the newest of the revoked.
            let all = try tokens.tokens(of: account.id).sorted { $0.created < $1.created }
            let own = all.filter { !$0.revoked } + all.filter(\.revoked).suffix(50).reversed()
            return Self.json(["tokens": .array(own.map(Self.token)),
                              "most": .int(Int64(try door.mostTokens(of: account)))])
        }
        add("POST", "tokens", to: &router) { request, account in
            struct Making: Decodable { let name: String }
            let made = try door.makeToken(named: try request.json(Making.self).name, for: account)
            return Self.json(["id": .string(made.token.id), "name": .string(made.token.name), "secret": .string(made.secret)])
        }
        add("POST", "tokens/:id/rotate", to: &router) { request, account in
            let id = request.parameters["id"] ?? ""
            return Self.json(["id": .string(id), "secret": .string(try door.renewToken(id, of: account))])
        }
        add("POST", "tokens/:id/revoke", to: &router) { request, account in
            let id = request.parameters["id"] ?? ""
            try door.revokeToken(id, of: account)
            return Self.json(["id": .string(id), "revoked": true])
        }
        add("GET", "usage", to: &router) { _, account in Self.json(try records.usage(account.id)) }
        add("GET", "issues", to: &router) { _, account in Self.json(try await records.issues(account.id).json) }
        add("GET", "issues/:id", to: &router) { request, account in
            Self.json(try Self.found(try await records.issue(account.id, request.parameters["id"] ?? "")))
        }
        add("GET", "tickets", to: &router) { _, account in Self.json(try await records.tickets(account.id).json) }
        add("GET", "tickets/:id", to: &router) { request, account in
            Self.json(try Self.found(try await records.ticket(account.id, request.parameters["id"] ?? "")))
        }
    }

    /// A route of a session. `temporary`: it answers one who still has to
    /// change the password too.
    private func add(_ method: String, _ path: String, temporary: Bool = false, to router: inout HTTPRouter,
                     _ work: @escaping @Sendable (HTTPRequest, AccountStore.Account) async throws -> HTTPResponse) {
        router.add(method, "\(Self.prefix)/\(path)", maxBodyBytes: 4096, access: .token) { request in
            await answer {
                // Its own principal, whatever let the request in: a token's
                // has another id.
                guard let principal = request.principal, principal.id == EntranceBook.site,
                      let account = try principal.account.flatMap({ try accounts.account($0) }), !account.disabled else {
                    throw HTTPError(.unauthorized, "sign in first")
                }
                guard temporary || !account.temporaryPassword else {
                    throw HTTPError(.forbidden, "the temporary password has to be changed first", code: "password_must_change")
                }
                return try await work(request, account)
            }
        }
    }

    /// Every answer of the site goes through here: what failed inside is for
    /// the log and not for the reader.
    private func answer(_ work: () async throws -> HTTPResponse) async -> HTTPResponse {
        var response: HTTPResponse
        do {
            response = try await work()
        } catch let error as HTTPError {
            response = .error(error)
        } catch TokenStore.Failure.nameOfAnother {
            // Not that another account has it: that is nobody's to learn here.
            response = .error(HTTPError(.conflict, "this name cannot be taken: choose another"))
        } catch let error as TokenStore.Failure {
            response = .error(HTTPError(Self.status(of: error), error.description))
        } catch let error as AccountStore.Failure {
            response = .error(HTTPError(.unprocessable, error.description))
        } catch {
            log("site: \(HTTPServer.loggable("\(error)"))")
            response = .error(HTTPError(.internalError, "the server could not do that"))
        }
        response.headers["cache-control"] = "no-store"
        return response
    }

    private static func status(of failure: TokenStore.Failure) -> HTTPStatus {
        switch failure {
        case .duplicateName, .nameOfAnother, .tooMany, .revokedToken: return .conflict
        case .unknownToken: return .notFound
        case .rightsBeyondAccount: return .forbidden
        default: return .unprocessable
        }
    }

    private static var noSender: HTTPError { HTTPError(.badRequest, "the request names no sender") }

    private func signIn(_ request: HTTPRequest) async throws -> HTTPResponse {
        struct SignIn: Decodable { let login: String; let password: String }
        let given = try request.json(SignIn.self)
        guard let sender = sender(request) else { throw Self.noSender }
        do {
            let entered = try await door.signIn(login: given.login, password: given.password, address: sender,
                                                browser: ServerAuthorizer.cookie(Self.browser, in: request.headers))
            signIns.count("signed in", "\(entered.account.login) signed in").forEach { log("site: \($0)") }
            return Self.signedIn(entered)
        } catch let error as HTTPError {
            // Never the login: people type a password in its place.
            signIns.count("sign-ins refused", "a sign-in refused, \(error.status.code)").forEach { log("site: \($0)") }
            throw error
        }
    }

    // MARK: - Answers

    private static func json(_ value: JSONValue) -> HTTPResponse {
        HTTPResponse(.ok, headers: ["content-type": "application/json"], body: value.encoded())
    }

    /// Another account's is answered as one that is not there.
    private static func found(_ record: JSONValue?) throws -> JSONValue {
        guard let record else { throw HTTPError(.notFound, "no such record") }
        return record
    }

    /// `__Host-`: a browser takes such a cookie only from this very host, over
    /// HTTPS and for the whole of it, so no neighbour plants one.
    private static func cookie(_ name: String, _ value: String, seconds: Int) -> String {
        "\(name)=\(value); Path=/; Max-Age=\(seconds); Secure; HttpOnly; SameSite=Strict"
    }

    private static func signedIn(_ entered: SiteDoor.SignedIn) -> HTTPResponse {
        var response = json(me(entered.account))
        response.cookies = [cookie(session, entered.session, seconds: Int(SiteLimits().sessionLongest)),
                            cookie(browser, entered.browser, seconds: 365 * 24 * 3600)]
        return response
    }

    /// The browser stays known: that opens nothing.
    private static var signedOut: HTTPResponse {
        var response = json(["signed_out": true])
        response.cookies = [cookie(session, "", seconds: 0)]
        return response
    }

    private static func me(_ account: AccountStore.Account) -> JSONValue {
        ["login": .string(account.login), "name": .string(account.name), "level": .string(account.level.rawValue),
         "must_change_password": .bool(account.temporaryPassword)]
    }

    private static func token(_ token: TokenStore.Token) -> JSONValue {
        ["id": .string(token.id), "name": .string(token.name), "created": .string(token.created.formatted(.iso8601)),
         "last_used": token.lastUsed.map { .string($0.formatted(.iso8601)) } ?? .null, "revoked": .bool(token.revoked),
         "renewable": .bool(!token.revoked && SiteDoor.mayRenew(token))]
    }
}
