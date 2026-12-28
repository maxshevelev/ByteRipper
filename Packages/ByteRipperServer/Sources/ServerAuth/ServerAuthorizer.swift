import Foundation
import HTTPService
import ServerDatabase

/// The names the console's cookies go by.
public enum AdminCookie {
    public static let session = "br_admin"
    public static let csrf = "br_csrf"
    public static let header = "x-csrf-token"
}

/// The server's door: a bearer token on any path, a console cookie **only**
/// under `/admin`, and a CSRF check on every console request a browser could
/// be tricked into making (`Design/SERVER_HEADLESS_PLAN.md` §5).
///
/// A cookie session is deliberately powerless outside `/admin`: the browser
/// carries it to whatever the address serves, and a signed-in console must not
/// turn into an open store or Ghidra. So its principal has permissions and no
/// right at all.
public final class ServerAuthorizer: HTTPAuthorizer, Sendable {
    public let tokens: TokenStore
    public let accounts: AccountStore
    public let sessions: ConsoleSessions

    public init(database: Database, tokens: TokenStore? = nil) throws {
        self.tokens = tokens ?? TokenStore(database: database)
        accounts = try AccountStore(database: database)
        sessions = ConsoleSessions(database: database)
    }

    init(tokens: TokenStore, accounts: AccountStore, sessions: ConsoleSessions) {
        self.tokens = tokens
        self.accounts = accounts
        self.sessions = sessions
    }

    /// Signs a person in to the console.
    public func signIn(login: String, password: String) throws -> (id: String, csrf: String) {
        do {
            return try accounts.signIn(login: login, password: password) { try sessions.start($0.id) }
        } catch AccountStore.Failure.wrongPassword {
            throw HTTPError(.unauthorized, AccountStore.Failure.wrongPassword.description)
        }
    }

    /// The person's own change: their sessions end, and this one begins.
    public func changePassword(of account: String, from old: String, to new: String) throws -> (id: String, csrf: String) {
        try accounts.changePassword(account, from: old, to: new) { try sessions.start($0.id) }
    }

    /// A session for an account just known to be the person's: the first
    /// administrator's, or after a password changed, which ends the others.
    public func startSession(of account: String) throws -> (id: String, csrf: String) {
        try sessions.start(account)
    }

    /// Makes the first administrator, for whoever holds an admin token
    /// (`Design/SERVER_ACCOUNTS.md` §6).
    public func setUp(secret: String, login: String, name: String, password: String) throws -> AccountStore.Account {
        guard try !accounts.hasAdministrator() else {
            throw HTTPError(.conflict, AccountStore.Failure.hasAdministrator.description)
        }
        guard let principal = try tokens.principal(for: secret) else {
            throw HTTPError(.unauthorized, "that is not a token of this server")
        }
        try principal.require(.admin)
        return try accounts.addFirstAdministrator(login: login, name: name, password: password)
    }

    public func principal(for request: HTTPRequest) throws -> HTTPPrincipal {
        if let secret = HTTPBearer.token(request.headers["authorization"]) {
            guard let principal = try tokens.principal(for: secret) else {
                throw HTTPError(.unauthorized, "the bearer token is not one of this server's")
            }
            return principal
        }
        guard Self.isConsole(request.path) else {
            throw HTTPError(.unauthorized, "a bearer token is required")
        }
        guard let id = Self.cookie(AdminCookie.session, in: request.headers),
              let session = try sessions.session(id),
              let account = try accounts.account(session.account), !account.disabled else {
            throw HTTPError(.unauthorized, "sign in at /admin/login")
        }
        if !Self.isSafe(request.method) {
            let given = request.headers[AdminCookie.header]
            let fromCookie = Self.cookie(AdminCookie.csrf, in: request.headers)
            guard let given, let fromCookie,
                  HTTPBearer.equal(given, session.csrf), HTTPBearer.equal(fromCookie, session.csrf) else {
                throw HTTPError(.forbidden, "the console's form needs its CSRF token")
            }
        }
        // With a password an administrator chose, the person may only change it.
        let permissions = account.temporaryPassword ? [] : account.permissions
        return HTTPPrincipal(id: account.id, name: account.login, rights: [], account: account.id, login: account.login,
                             permissions: Set(permissions.map(\.rawValue)), mayAnalyse: permissions.contains(.analyse))
    }

    /// By the path's first segment, as the router reads it: `//admin` reaches
    /// the console's routes too.
    public static func isConsole(_ path: String) -> Bool {
        path.split(separator: "/").first == "admin"
    }

    /// The methods that change nothing: GET, HEAD and a CORS preflight's
    /// OPTIONS, none of which a console route answers with a change.
    public static func isSafe(_ method: String) -> Bool {
        method == "GET" || method == "HEAD" || method == "OPTIONS"
    }

    public static func cookie(_ name: String, in headers: [String: String]) -> String? {
        guard let header = headers["cookie"] else { return nil }
        for part in header.split(separator: ";") {
            let piece = part.trimmingCharacters(in: .whitespaces)
            guard let equals = piece.firstIndex(of: "=") else { continue }
            if piece[..<equals] == name { return String(piece[piece.index(after: equals)...]) }
        }
        return nil
    }
}
