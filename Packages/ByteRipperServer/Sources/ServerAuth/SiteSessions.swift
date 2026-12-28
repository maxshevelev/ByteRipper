import Foundation
import ServerDatabase

/// Who is signed in to the site at the public entrance
/// (`Design/SERVER_ACCOUNTS.md` §9). In the console's table, so that a new
/// password, a disabled account and "sign out everywhere" end these too, and
/// under a key no console cookie can reach: the console looks for a bare hash,
/// whatever text its cookie holds, and an earlier build does as well.
public final class SiteSessions: Sendable {
    static let prefix = "site:"
    static let touchInterval: TimeInterval = 5 * 60

    private let database: Database
    private let limits: SiteLimits

    public init(database: Database, limits: SiteLimits = SiteLimits()) {
        self.database = database
        self.limits = limits
    }

    private static func key(_ id: String) -> String { prefix + TokenStore.hash(id) }

    public func start(_ account: String, now: Date = Date()) throws -> String {
        let id = TokenStore.makeSecret(), time = now.timeIntervalSince1970
        try database.transaction {
            try database.run("DELETE FROM session WHERE id LIKE 'site:%' AND (seen < ? OR started < ?)",
                             [.real(time - limits.sessionIdle), .real(time - limits.sessionLongest)])
            // No CSRF token here: a change needs the site's own Origin.
            try database.run("INSERT INTO session (id, account, csrf, started, seen) VALUES (?, ?, '', ?, ?)",
                             [.text(Self.key(id)), .text(account), .real(time), .real(time)])
            try database.run("""
                DELETE FROM session WHERE account = ?1 AND id LIKE 'site:%' AND rowid NOT IN
                    (SELECT rowid FROM session WHERE account = ?1 AND id LIKE 'site:%' ORDER BY started DESC, rowid DESC LIMIT ?2)
                """, [.text(account), .int(Int64(limits.sessions))])
        }
        return id
    }

    /// The account signed in, nil when the session has ended or the account may
    /// not sign in any more.
    public func account(_ id: String, now: Date = Date()) throws -> AccountStore.Account? {
        let key = Self.key(id)
        guard let row = try database.rows("SELECT * FROM session WHERE id = ?", [.text(key)]).first,
              let seen = row.date("seen"), let started = row.date("started"),
              now.timeIntervalSince(seen) <= limits.sessionIdle, now.timeIntervalSince(started) <= limits.sessionLongest,
              let account = try row.text("account").flatMap({ try AccountStore.account($0, in: database) }),
              !account.disabled else { return nil }
        if now.timeIntervalSince(seen) > Self.touchInterval {
            try database.run("UPDATE session SET seen = ? WHERE id = ?", [.real(now.timeIntervalSince1970), .text(key)])
        }
        return account
    }

    public func end(_ id: String) throws {
        try database.run("DELETE FROM session WHERE id = ?", [.text(Self.key(id))])
    }

    /// At both entrances.
    public func endAll(of account: String) throws {
        try database.run("DELETE FROM session WHERE account = ?", [.text(account)])
    }
}
