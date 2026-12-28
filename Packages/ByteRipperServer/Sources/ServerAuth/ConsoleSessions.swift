import Foundation
import HTTPService
import ServerDatabase

/// Who is signed in to the console (`Design/SERVER_ACCOUNTS.md` §4). The
/// database holds the hash of each session's id, so a copy of it signs nobody
/// in, and a restart signs nobody out.
public final class ConsoleSessions: Sendable {
    public struct Session: Equatable, Sendable {
        public let account: String
        /// What the CSRF cookie and the `X-CSRF-Token` header must both carry.
        public let csrf: String
    }

    /// How long a session may go without a request before it ends.
    public static let lifetime: TimeInterval = 30 * 24 * 3600
    /// How often a used session's date is written: the console asks every
    /// second.
    static let touchInterval: TimeInterval = 5 * 60

    private let database: Database

    public init(database: Database) { self.database = database }

    func start(_ account: String) throws -> (id: String, csrf: String) {
        let id = TokenStore.makeSecret()
        let csrf = TokenStore.makeSecret()
        let now = Date().timeIntervalSince1970
        try database.transaction {
            try database.run("DELETE FROM session WHERE seen < ?", [.real(now - Self.lifetime)])
            try database.run("INSERT INTO session (id, account, csrf, started, seen) VALUES (?, ?, ?, ?, ?)",
                             [.text(TokenStore.hash(id)), .text(account), .text(csrf), .real(now), .real(now)])
        }
        return (id, csrf)
    }

    /// The session, its date brought up now and then; nil when it has ended.
    func session(_ id: String, now: Date = Date()) throws -> Session? {
        let key = TokenStore.hash(id)
        guard let row = try database.rows("SELECT * FROM session WHERE id = ?", [.text(key)]).first,
              let account = row.text("account"), let csrf = row.text("csrf"), let seen = row.date("seen"),
              now.timeIntervalSince(seen) <= Self.lifetime else { return nil }
        if now.timeIntervalSince(seen) > Self.touchInterval {
            try database.run("UPDATE session SET seen = ? WHERE id = ?",
                             [.real(now.timeIntervalSince1970), .text(key)])
        }
        return Session(account: account, csrf: csrf)
    }

    public func end(_ id: String) throws {
        try database.run("DELETE FROM session WHERE id = ?", [.text(TokenStore.hash(id))])
    }

    public func count() throws -> Int {
        Int(try database.rows("SELECT count(*) AS n FROM session WHERE seen >= ? AND id NOT LIKE 'site:%'",
                              [.real(Date().timeIntervalSince1970 - Self.lifetime)]).first?.int("n") ?? 0)
    }
}
