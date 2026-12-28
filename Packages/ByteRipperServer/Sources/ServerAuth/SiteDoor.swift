import Foundation
import HTTPService
import ServerDatabase

/// Signing in at the public entrance's site, and the change of a password
/// there (`Design/SERVER_ACCOUNTS.md` §9). Apart from the console's sign-in:
/// what happens here neither slows nor closes that.
public final class SiteDoor: Sendable {
    public struct SignedIn: Sendable {
        public let account: AccountStore.Account
        /// The session's id, for its cookie.
        public let session: String
        /// What this browser is known by from now on, for a cookie of its own.
        public let browser: String
    }

    public let sessions: SiteSessions
    let database: Database
    let accounts: AccountStore
    let tokens: TokenStore
    private let browsers: KnownBrowsers
    let shares: SignInShares
    private let places: HashPlaces

    public convenience init(database: Database, accounts: AccountStore, limits: SiteLimits = SiteLimits()) {
        self.init(database: database, accounts: accounts, limits: limits, now: { ProcessInfo.processInfo.systemUptime })
    }

    init(database: Database, accounts: AccountStore, limits: SiteLimits, now: @escaping @Sendable () -> TimeInterval) {
        sessions = SiteSessions(database: database, limits: limits)
        self.database = database
        self.accounts = accounts
        tokens = TokenStore(database: database)
        browsers = KnownBrowsers(database: database, most: limits.browsers)
        shares = SignInShares(limits, now: now)
        places = HashPlaces(limits)
    }

    /// `address` is one sender, as the limits count them; `browser` what this
    /// one was given when somebody signed in from it. An unknown login, a wrong
    /// password, a disabled account and a temporary password that has run out
    /// are one answer after one hash.
    public func signIn(login: String, password: String, address: String, browser: String?) async throws -> SignedIn {
        // Longer is no login, and would only fill the table.
        let login = String(AccountStore.folded(login).prefix(64))
        let known = try browser.flatMap { try browsers.known($0, to: accounts.id(of: login)) }
        let who: SignInShares.Who = known.map { .browser($0) } ?? .stranger(address: address, login: login)
        return try await attempt(who, known: known != nil) { [self] in
            try accounts.signIn(login: login, password: password) { try enter($0, browser: known == nil ? nil : browser) }
        }
    }

    /// Ends every session of the account at both entrances, forgets its
    /// browsers, and signs this one in anew.
    public func changePassword(of account: AccountStore.Account, from old: String, to new: String,
                               address: String) async throws -> SignedIn {
        try await attempt(.change(account: account.id, address: address), known: true) { [self] in
            try accounts.changePassword(account.id, from: old, to: new) { try enter($0, browser: nil) }
        }
    }

    /// In the transaction that looked at the account: over the bound, all of it
    /// is undone, a change of the password too.
    private func enter(_ account: AccountStore.Account, browser: String?) throws -> SignedIn {
        _ = try shares.reserve(.right(account: account.id))
        return SignedIn(account: account, session: try sessions.start(account.id),
                        browser: try browsers.remember(account.id, presented: browser))
    }

    private static var refused: HTTPError { HTTPError(.unauthorized, AccountStore.Failure.wrongPassword.description) }

    private func attempt<T: Sendable>(_ who: SignInShares.Who, known: Bool,
                                      _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let reservation = try shares.reserve(who)
        do {
            let done = try await places.run(known: known, work)
            shares.giveBack(reservation)
            return done
        } catch AccountStore.Failure.wrongPassword {
            throw Self.refused
        } catch {
            shares.giveBack(reservation)
            throw error
        }
    }
}

/// The browsers an account was signed in from: each holds a secret of its own,
/// the database its hash. It opens nothing; it says only that a sign-in for
/// this account is not a stranger's.
struct KnownBrowsers: Sendable {
    struct Browser: Codable, Sendable { var at: Date }

    static let book = "known_browser"
    let database: Database
    let most: Int
    private var shelf: RecordShelf<Browser> { RecordShelf(database: database, book: Self.book) }

    /// What the shares count it by, nil when it is not one of the account's.
    func known(_ secret: String, to account: String?) throws -> String? {
        guard let account else { return nil }
        let id = Self.id(secret, account)
        return try database.rows("SELECT id FROM record WHERE book = ? AND id = ?", [.text(Self.book), .text(id)]).isEmpty ? nil : id
    }

    func remember(_ account: String, presented: String?) throws -> String {
        let secret = presented ?? TokenStore.makeSecret()
        try database.transaction {
            // Taken out first: one signed in from again is the newest, and the
            // oldest go.
            try shelf.remove(Self.id(secret, account))
            try shelf.put(Browser(at: Date()), id: Self.id(secret, account))
            try database.run("""
                DELETE FROM record WHERE book = ?1 AND id LIKE ?2 AND seq NOT IN
                    (SELECT seq FROM record WHERE book = ?1 AND id LIKE ?2 ORDER BY seq DESC LIMIT ?3)
                """, [.text(Self.book), .text(account + "/%"), .int(Int64(most))])
        }
        return secret
    }

    static func forget(_ account: String, in database: Database) throws {
        try database.run("DELETE FROM record WHERE book = ? AND id LIKE ?", [.text(book), .text(account + "/%")])
    }

    private static func id(_ secret: String, _ account: String) -> String { account + "/" + TokenStore.hash(secret) }
}
