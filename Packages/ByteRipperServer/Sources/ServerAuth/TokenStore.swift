import Foundation
import HTTPService
import PlatformKit
import ServerDatabase

/// The server's tokens, in `server.db`: each token's identity, the account it
/// belongs to, its rights and the SHA-256 of its secret — never the secret
/// itself (`Design/SERVER_ACCOUNTS.md` §3).
///
/// Nothing is cached but `last_used`, so a token revoked by a command beside
/// the live server, or an account disabled, is refused at the next request.
/// `last_used` is kept in memory and written at most once a minute, and at
/// stop: never a write per request.
public final class TokenStore: @unchecked Sendable {
    public struct Token: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        /// Lower-case hex of SHA-256 over the secret's bytes.
        public var hash: String
        /// The rights it was made with, sorted by name. What it may do now is
        /// cut to what its account may (`principal(for:)`).
        public var rights: [HTTPRight]
        public var created: Date
        public var lastUsed: Date?
        public var revoked: Bool
        /// nil for a token from before accounts, and for one a command made.
        public var account: String?

        public var granted: Set<HTTPRight> { Set(rights) }
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case readableByOthers(String)
        case unreadable(String)
        case noAdmin(String)
        case duplicateName(String)
        case unknownToken(String)
        case revokedToken(String)
        case emptyName
        case slashInName
        case badName
        case rightsBeyondAccount([HTTPRight])
        case nameOfAnother(String)
        case tooMany(Int)
        case lastAdminToken(String)

        public var description: String {
            switch self {
            case .readableByOthers(let path):
                return "\(path) may be read by others; chmod 600 it"
            case .unreadable(let path):
                return "cannot read \(path)"
            case .noAdmin(let path):
                return "\(path) holds no administrator and no admin token: make one with "
                    + "`byteripper-server token add --name admin --rights admin`"
            case .duplicateName(let name):
                return "a token named \(name) is already there"
            case .unknownToken(let id):
                return "no token \(id)"
            case .revokedToken(let id):
                return "token \(id) is revoked"
            case .emptyName:
                return "a token needs a name"
            case .slashInName:
                return "a token's name has no slash: what stands before one is its account's login"
            case .badName:
                return "a token's name is at most 40 characters, all of them visible"
            case .rightsBeyondAccount(let rights):
                return "this account may not have a token with \(rights.map(\.rawValue).joined(separator: ", "))"
            case .nameOfAnother(let name):
                return "another account has had a token named \(name), and its reports and tickets go by that name: "
                    + "take another name"
            case .tooMany(let most):
                return "an account has at most \(most) live tokens: revoke one to make room"
            case .lastAdminToken(let name):
                return "\(name) is the last admin token and there is no administrator: make the administrator's "
                    + "account first, or nobody could open the console"
            }
        }
    }

    /// How often `last_used` may reach the file while the server runs.
    public static let lastUsedInterval: TimeInterval = 60

    public let database: Database
    private let lock = NSLock()
    private var flushQueued = false
    private let flushQueue = DispatchQueue(label: "TokenStore.flush", qos: .utility)
    /// A use seen since the last flush, by token id.
    private var pending: [String: Date] = [:]
    private var lastFlush = Date()

    public init(database: Database) {
        self.database = database
    }

    /// The tokens of the server whose `tokens.json` was, or would be, `url`:
    /// `server.db` beside it, with that file's tokens taken over once.
    public static func open(at url: URL) throws -> TokenStore {
        let store = TokenStore(database: try ServerSchema.open(in: url.deletingLastPathComponent()))
        try store.takeOver(url)
        return store
    }

    // MARK: - Reading

    public func all() throws -> [Token] {
        try database.rows("SELECT * FROM token ORDER BY created, rowid").compactMap(Self.token)
    }

    public func tokens(of account: String) throws -> [Token] {
        try database.rows("SELECT * FROM token WHERE account = ? ORDER BY created, rowid", [.text(account)])
            .compactMap(Self.token)
    }

    /// A live token that administers and belongs to nobody, or an account
    /// that does: without either the console cannot be opened.
    public func hasAdmin() throws -> Bool {
        try all().contains { !$0.revoked && $0.account == nil && $0.granted.contains(.admin) }
            || !database.rows("SELECT id FROM account WHERE role = 'admin' AND disabled = 0 LIMIT 1").isEmpty
    }

    /// Who a secret makes a request, marking its token used — the one call
    /// every HTTP request goes through. nil when no live token has that
    /// secret, or its account is disabled.
    public func principal(for secret: String) throws -> HTTPPrincipal? {
        guard !secret.isEmpty, let token = try live(Self.hash(secret)) else { return nil }
        var rights = token.granted
        var readOnly = false, mayAnalyse = true
        var login: String?
        if let id = token.account {
            guard let account = try AccountStore.account(id, in: database), !account.disabled else { return nil }
            rights.formIntersection(account.permissions.tokenRights)
            readOnly = !account.permissions.contains(.review)
            mayAnalyse = account.permissions.contains(.analyse)
            login = account.login
        }
        noteUse(of: token.id)
        // An administrator's token drives the console's API from a script.
        let permissions: Set<Permission> = rights.contains(.admin) ? Set(Permission.allCases) : []
        return HTTPPrincipal(id: token.id, name: token.name, rights: rights, account: token.account, login: login,
                             permissions: Set(permissions.map(\.rawValue)), readOnly: readOnly, mayAnalyse: mayAnalyse)
    }

    /// Whether a live token has this secret — a check, not a use.
    public func holds(secret: String) -> Bool {
        guard !secret.isEmpty else { return false }
        return (try? live(Self.hash(secret))) != nil
    }

    // MARK: - Changing

    /// A new token and its secret, which is the only time the secret exists
    /// outside the caller. Every token carries `cas.read`. An account's is
    /// named `login/name` and has no right its account may not have.
    @discardableResult
    public func add(name: String, rights: Set<HTTPRight>,
                    account: AccountStore.Account? = nil) throws -> (token: Token, secret: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure.emptyName }
        guard !name.contains("/") else { throw Failure.slashInName }
        // Whoever reads a list sees what the name is: nothing that ends a line
        // or turns the direction of the text.
        guard Self.isVisible(name, atMost: 40) else { throw Failure.badName }
        let rights = rights.union([.casRead])
        if let account {
            let beyond = rights.subtracting(account.permissions.tokenRights)
            guard beyond.isEmpty else { throw Failure.rightsBeyondAccount(Self.sorted(beyond)) }
        }
        let secret = Self.makeSecret()
        let full = account.map { "\($0.login)/\(name)" } ?? name
        let token = Token(id: UUID().uuidString.lowercased(), name: full, hash: Self.hash(secret),
                          rights: Self.sorted(rights), created: Date(), lastUsed: nil, revoked: false,
                          account: account?.id)
        do {
            try database.transaction {
                guard try !isAnothers(full, than: account?.id) else { throw Failure.nameOfAnother(full) }
                if let account { try checkRoom(in: account.id) }
                try insert(token)
            }
        } catch let failure as Database.Failure where failure.isConstraint {
            throw Failure.duplicateName(full)
        }
        return (token, secret)
    }

    /// A new secret for a live token; the old one stops working at once.
    @discardableResult
    public func rotate(_ idOrName: String) throws -> String {
        let secret = Self.makeSecret()
        try database.transaction {
            let token = try find(idOrName)
            guard !token.revoked else { throw Failure.revokedToken(idOrName) }
            try database.run("UPDATE token SET hash = ? WHERE id = ?", [.text(Self.hash(secret)), .text(token.id)])
        }
        return secret
    }

    public func revoke(_ idOrName: String) throws {
        try database.transaction {
            try database.run("UPDATE token SET revoked = 1 WHERE id = ?", [.text(try find(idOrName).id)])
        }
    }

    /// Gives a token of nobody's, or another account's, to `account`; its
    /// reports and tickets go with it. The name stays: leases and records
    /// hold it, which is why one name is never two accounts'. Refused where it
    /// would leave the server with nobody to administer it.
    public func give(_ id: String, to account: String) throws {
        try database.transaction {
            let token = try find(id)
            guard try AccountStore.account(account, in: database) != nil else {
                throw AccountStore.Failure.unknownAccount
            }
            guard try !isAnothers(token.name, than: account, besides: token.id) else {
                throw Failure.nameOfAnother(token.name)
            }
            if !token.revoked, token.account != account { try checkRoom(in: account) }
            let had = try hasAdmin()
            try database.run("UPDATE token SET account = ? WHERE id = ?", [.text(account), .text(token.id)])
            guard try !had || hasAdmin() else { throw Failure.lastAdminToken(token.name) }
        }
    }

    /// Writes what `last_used` has collected. `Server` calls it at stop.
    public func flush() throws {
        lock.lock()
        let times = pending
        pending.removeAll()
        lastFlush = Date()
        lock.unlock()
        guard !times.isEmpty else { return }
        do {
            try database.transaction {
                for (id, used) in times {
                    try database.run("UPDATE token SET last_used = ? WHERE id = ?",
                                     [.real(used.timeIntervalSince1970), .text(id)])
                }
            }
        } catch {
            lock.lock()
            for (id, used) in times { pending[id] = max(used, pending[id] ?? used) }
            lock.unlock()
            throw error
        }
    }

    // MARK: - Inside

    static func isVisible(_ text: String, atMost most: Int) -> Bool {
        text.count <= most && text.unicodeScalars.count <= 2 * most && text.unicodeScalars.allSatisfy {
            ![.control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned].contains($0.properties.generalCategory)
        }
    }

    /// Refused where the account has all the live tokens it may, or more: those
    /// it keeps. Called in the transaction that adds one.
    private func checkRoom(in account: String) throws {
        let most = try EntranceBook.limit(.tokens, of: account, in: database)
        let live = try database.rows("SELECT count(*) AS n FROM token WHERE account = ? AND revoked = 0", [.text(account)])
            .first?.int("n") ?? 0
        guard live < Int64(most) else { throw Failure.tooMany(most) }
    }

    /// Whether an account other than `account` has, or had, a token so named.
    private func isAnothers(_ name: String, than account: String?, besides id: String = "") throws -> Bool {
        try !database.rows("""
            SELECT id FROM token WHERE name = ? AND id <> ? AND account IS NOT NULL AND account IS NOT ? LIMIT 1
            """, [.text(name), .text(id), account.map { .text($0) } ?? .null]).isEmpty
    }

    private func noteUse(of id: String) {
        lock.lock()
        defer { lock.unlock() }
        pending[id] = Date()
        guard !flushQueued, Date().timeIntervalSince(lastFlush) >= Self.lastUsedInterval else { return }
        // The write happens off the request.
        flushQueued = true
        flushQueue.async { [weak self] in
            guard let self else { return }
            try? self.flush()
            self.lock.lock()
            self.flushQueued = false
            self.lock.unlock()
        }
    }

    private func live(_ hash: String) throws -> Token? {
        try database.rows("SELECT * FROM token WHERE hash = ? AND revoked = 0", [.text(hash)]).first
            .flatMap(Self.token)
    }

    private func find(_ idOrName: String) throws -> Token {
        guard let row = try database.rows("""
            SELECT * FROM token WHERE id = ?1 OR (name = ?1 AND revoked = 0) ORDER BY id = ?1 DESC LIMIT 1
            """, [.text(idOrName)]).first, let token = Self.token(row) else { throw Failure.unknownToken(idOrName) }
        return token
    }

    private func insert(_ token: Token) throws {
        try database.run("""
            INSERT INTO token (id, name, hash, rights, created, last_used, revoked, account)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, [.text(token.id), .text(token.name), .text(token.hash),
                  .text(token.rights.map(\.rawValue).joined(separator: " ")),
                  .real(token.created.timeIntervalSince1970),
                  token.lastUsed.map { .real($0.timeIntervalSince1970) } ?? .null,
                  .int(token.revoked ? 1 : 0), token.account.map { .text($0) } ?? .null])
    }

    /// A right this build does not know is left out: the token does less, not
    /// more.
    private static func token(_ row: Database.Row) -> Token? {
        guard let id = row.text("id"), let name = row.text("name"), let hash = row.text("hash"),
              let rights = row.text("rights"), let created = row.date("created") else { return nil }
        return Token(id: id, name: name, hash: hash,
                     rights: rights.split(separator: " ").compactMap { HTTPRight(rawValue: String($0)) },
                     created: created, lastUsed: row.date("last_used"), revoked: row.int("revoked") != 0,
                     account: row.text("account"))
    }

    // MARK: - tokens.json

    /// What the builds before accounts kept.
    private struct Earlier: Decodable {
        struct Token: Decodable {
            var id: String
            var name: String
            var hash: String
            var rights: [HTTPRight]
            var created: Date
            var lastUsed: Date?
            var revoked: Bool
        }
        var tokens: [Token]
    }

    /// Takes the tokens of `tokens.json` while the database has none: their
    /// secrets go on working. Once the database holds every one of them the
    /// file is deleted, with the lock and the sessions kept beside it.
    public func takeOver(_ url: URL) throws {
        try database.transaction {
            guard try database.rows("SELECT id FROM token LIMIT 1").isEmpty,
                  FileManager.default.fileExists(atPath: url.path) else { return }
            let mode = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?
                .intValue ?? 0o777
            guard mode & 0o077 == 0 else { throw Failure.readableByOthers(url.path) }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let data = try? Data(contentsOf: url),
                  let earlier = try? decoder.decode(Earlier.self, from: data) else { throw Failure.unreadable(url.path) }
            for token in earlier.tokens {
                try insert(Token(id: token.id, name: token.name, hash: token.hash, rights: Self.sorted(Set(token.rights)),
                                 created: token.created, lastUsed: token.lastUsed, revoked: token.revoked, account: nil))
            }
        }
        // Also a file a stopped server left; one with a token the database has
        // not got is somebody's and stays.
        let files = FileManager.default
        if let data = try? Data(contentsOf: url) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let held = Set(try all().map(\.id))
            guard let earlier = try? decoder.decode(Earlier.self, from: data),
                  earlier.tokens.allSatisfy({ held.contains($0.id) }) else { return }
            try? files.removeItem(at: url)
        }
        guard !files.fileExists(atPath: url.path) else { return }
        for left in [url.appendingPathExtension("lock"),
                     url.deletingLastPathComponent().appendingPathComponent("sessions.json")] {
            try? files.removeItem(at: left)
        }
    }

    // MARK: - Values

    private static func sorted(_ rights: Set<HTTPRight>) -> [HTTPRight] {
        rights.sorted { $0.rawValue < $1.rawValue }
    }

    /// 32 random bytes, base64url — the platform's cryptographic generator.
    static func makeSecret() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The secret is 32 random bytes, so a slow hash buys nothing; what the
    /// hash buys is that a copied file does not hand over the secrets.
    static func hash(_ secret: String) -> String {
        Platform.sha256Hex(of: Data(secret.utf8))
    }
}
