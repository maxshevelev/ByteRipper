import Foundation
import ServerDatabase

/// The people who sign in to the console (`Design/SERVER_ACCOUNTS.md`).
/// Nothing is cached: a role taken away holds at the next request, whichever
/// process took it.
public final class AccountStore: Sendable {
    public struct Account: Equatable, Sendable, Identifiable {
        public let id: String
        /// Lower case; a new token's name begins with it.
        public let login: String
        public let name: String
        public let role: Role
        /// The role's, or for a user the one an administrator gave.
        public let level: AccessLevel
        public let disabled: Bool
        /// The password is an administrator's: the person changes it before
        /// anything else.
        public let temporaryPassword: Bool
        public let created: Date
        public let signedIn: Date?

        public var permissions: Set<Permission> {
            guard !disabled else { return [] }
            return role.permissions.union(level.permissions)
        }
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case badLogin
        case loginTaken(String)
        case badPassword
        case wrongPassword
        case samePassword
        case unknownAccount
        case lastAdministrator
        case hasAdministrator

        public var description: String {
            switch self {
            case .badLogin:
                return "a login is 2 to 32 Latin letters, digits, dots, dashes and underscores, and begins with a letter or a digit"
            case .loginTaken(let login): return "the login \(login) is taken"
            case .badPassword:
                return "a password is \(Password.shortest) to \(Password.longest) characters"
            case .wrongPassword: return "the login or the password is wrong"
            case .samePassword: return "the new password is the old one"
            case .unknownAccount: return "no such account"
            case .lastAdministrator:
                return "this is the last administrator: make another one first"
            case .hasAdministrator: return "this server has an administrator already"
            }
        }
    }

    private let database: Database
    private let rounds: Int
    private let now: @Sendable () -> Date
    /// Called between a password's check and what follows from it: a test's own.
    let checked = Hook()
    final class Hook: @unchecked Sendable { var act: (() -> Void)? }
    /// Checked against when the login is unknown, so that takes as long.
    private let decoy: String

    public convenience init(database: Database) throws {
        try self.init(database: database, rounds: Password.rounds)
    }

    /// How long a password an administrator gave lets its person in for the
    /// first time.
    static let temporaryLifetime: TimeInterval = 7 * 24 * 3600

    /// Fewer `rounds` are for tests.
    init(database: Database, rounds: Int, now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.database = database
        self.rounds = rounds
        self.now = now
        decoy = try Password.hash(UUID().uuidString, rounds: rounds)
        // One an earlier build gave runs from the first start of this one.
        try database.transaction {
            for row in try database.rows("SELECT * FROM account WHERE temporary = 1") { _ = try temporarySince(row) }
        }
    }

    // MARK: - Reading

    public func all() throws -> [Account] {
        try database.rows("SELECT * FROM account ORDER BY login").compactMap(Self.account)
    }

    public func account(_ id: String) throws -> Account? {
        try Self.account(id, in: database)
    }

    static func account(_ id: String, in database: Database) throws -> Account? {
        try database.rows("SELECT * FROM account WHERE id = ?", [.text(id)]).first.flatMap(account)
    }

    /// What an administrator hands a person: typed once, then changed.
    public static func makeTemporaryPassword() -> String {
        let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")
        var generator = SystemRandomNumberGenerator()
        return (0..<4).map { _ in
            String((0..<4).map { _ in letters.randomElement(using: &generator)! })
        }.joined(separator: "-")
    }

    /// Someone who can sign in and manage the server.
    public func hasAdministrator() throws -> Bool {
        try administrators(but: nil) > 0
    }

    // MARK: - Signing in

    public func signIn(login: String, password: String) throws -> Account {
        try signIn(login: login, password: password) { $0 }
    }

    /// `then` is what the sign-in gives, a session: made in one with a look at
    /// the account as it is after the hash, which takes most of a second. A
    /// password changed or an account disabled meanwhile gives nothing.
    func signIn<T>(login: String, password: String, then: (Account) throws -> T) throws -> T {
        let row = try database.rows("SELECT * FROM account WHERE login = ?", [.text(Self.folded(login))]).first
        // The hash is computed for an unknown and a disabled login too, and
        // all three are one answer: it does not say which logins there are.
        let right = Password.matches(password, row?.text("password") ?? decoy)
        checked.act?()
        guard right, let matched = row?.text("password") else { throw Failure.wrongPassword }
        return try database.transaction {
            guard let row = try database.rows("SELECT * FROM account WHERE id = ?", [.text(row?.text("id") ?? "")]).first,
                  row.text("password") == matched, let account = Self.account(row), !account.disabled else {
                throw Failure.wrongPassword
            }
            // Run out is the same answer too: whoever has only found it learns nothing.
            if try hasRunOut(row) { throw Failure.wrongPassword }
            try database.run("UPDATE account SET signed_in = ? WHERE id = ?",
                             [.real(Date().timeIntervalSince1970), .text(account.id)])
            return try then(account)
        }
    }

    // MARK: - Changing

    /// The first administrator, with a password of their own. Refused once
    /// there is one, whoever asks.
    public func addFirstAdministrator(login: String, name: String, password: String) throws -> Account {
        let hash = try hashed(password)
        return try database.transaction {
            guard try !hasAdministrator() else { throw Failure.hasAdministrator }
            return try insert(login: login, name: name, role: .admin, level: .read, hash: hash, temporary: false)
        }
    }

    public func add(login: String, name: String, role: Role, level: AccessLevel = .read,
                    temporaryPassword: String) throws -> Account {
        let hash = try hashed(temporaryPassword)
        return try database.transaction {
            try insert(login: login, name: name, role: role, level: level, hash: hash, temporary: true)
        }
    }

    /// An account that leaves another role to be a user reads, until it is
    /// given more.
    public func update(_ id: String, name: String? = nil, role: Role? = nil, level: AccessLevel? = nil,
                       disabled: Bool? = nil) throws -> Account {
        try database.transaction {
            guard let old = try account(id) else { throw Failure.unknownAccount }
            let role = role ?? old.role
            let disabled = disabled ?? old.disabled
            if old.role == .admin, !old.disabled, role != .admin || disabled,
               try administrators(but: id) == 0 { throw Failure.lastAdministrator }
            try database.run("UPDATE account SET name = ?, role = ?, level = ?, disabled = ? WHERE id = ?",
                             [.text(Self.named(name ?? old.name, login: old.login)), .text(role.rawValue),
                              .text(Self.kept(level ?? (old.role == .user ? old.level : .read), role)), .int(disabled ? 1 : 0),
                              .text(id)])
            if disabled { try endSessions(of: id) }
            guard let new = try account(id) else { throw Failure.unknownAccount }
            return new
        }
    }

    /// The person's own change: every session of theirs ends with it.
    public func changePassword(_ id: String, from old: String, to new: String) throws {
        try changePassword(id, from: old, to: new) { _ in }
    }

    /// Changes the password that was looked at and no later one, and does
    /// `then` in one with it.
    func changePassword<T>(_ id: String, from old: String, to new: String, then: (Account) throws -> T) throws -> T {
        guard let kept = try database.rows("SELECT password FROM account WHERE id = ?", [.text(id)])
            .first?.text("password") else { throw Failure.unknownAccount }
        guard Password.matches(old, kept) else { throw Failure.wrongPassword }
        guard !Password.matches(new, kept) else { throw Failure.samePassword }
        let hash = try hashed(new)
        checked.act?()
        return try database.transaction {
            guard let row = try database.rows("SELECT * FROM account WHERE id = ?", [.text(id)]).first,
                  row.text("password") == kept, Self.account(row)?.disabled == false else { throw Failure.wrongPassword }
            try setPassword(id, hash, temporary: false)
            guard let changed = try account(id) else { throw Failure.unknownAccount }
            return try then(changed)
        }
    }

    /// An administrator's: the person changes it at the next sign-in.
    public func resetPassword(_ id: String, to temporary: String) throws {
        try setPassword(id, try hashed(temporary), temporary: true)
    }

    // MARK: - Inside

    private func setPassword(_ id: String, _ hash: String, temporary: Bool) throws {
        try database.transaction {
            guard try database.run("UPDATE account SET password = ?, temporary = ? WHERE id = ?",
                                   [.text(hash), .int(temporary ? 1 : 0), .text(id)]) == 1 else {
                throw Failure.unknownAccount
            }
            try endSessions(of: id)
            // The browsers it was signed in from are strangers' again.
            try KnownBrowsers.forget(id, in: database)
            try noteTemporary(id, temporary ? hash : nil)
        }
    }

    /// When a temporary password was given: a record, not a column, which an
    /// earlier build would refuse the database for. `of` names the password: one
    /// given by a build that keeps no record is not taken for the one before it.
    private struct Temporary: Codable, Sendable { let at: Date; let of: String }
    private var temporaries: RecordShelf<Temporary> { RecordShelf(database: database, book: "temporary_password") }

    private func noteTemporary(_ id: String, _ hash: String?) throws {
        guard let hash else { return try temporaries.remove(id) }
        try temporaries.put(Temporary(at: now(), of: TokenStore.hash(hash)), id: id)
    }

    private func hasRunOut(_ row: Database.Row) throws -> Bool {
        try row.int("temporary") != 0 && now().timeIntervalSince(temporarySince(row)) > Self.temporaryLifetime
    }

    /// The accounts whose temporary password lets nobody in any more: only
    /// administrators are told, the person who signs in is not.
    public func withPasswordsRunOut() throws -> Set<String> {
        // One transaction: a look may write down since when, and a reset beside it wins.
        try database.transaction {
            Set(try database.rows("SELECT * FROM account WHERE temporary = 1").filter(hasRunOut).compactMap { $0.text("id") })
        }
    }

    private func temporarySince(_ row: Database.Row) throws -> Date {
        guard let id = row.text("id"), let hash = row.text("password") else { return .distantPast }
        if let kept = try temporaries.record(id), kept.of == TokenStore.hash(hash) { return kept.at }
        try noteTemporary(id, hash)
        return now()
    }

    /// Whose login this is.
    func id(of login: String) throws -> String? {
        try database.rows("SELECT id FROM account WHERE login = ?", [.text(Self.folded(login))]).first?.text("id")
    }

    private func endSessions(of id: String) throws {
        try database.run("DELETE FROM session WHERE account = ?", [.text(id)])
    }

    private func administrators(but id: String?) throws -> Int {
        Int(try database.rows("SELECT count(*) AS n FROM account WHERE role = 'admin' AND disabled = 0 AND id <> ?",
                              [.text(id ?? "")]).first?.int("n") ?? 0)
    }

    private func hashed(_ password: String) throws -> String {
        guard (Password.shortest...Password.longest).contains(password.count) else { throw Failure.badPassword }
        return try Password.hash(password, rounds: rounds)
    }

    private func insert(login: String, name: String, role: Role, level: AccessLevel, hash: String,
                        temporary: Bool) throws -> Account {
        let login = Self.folded(login)
        guard login.range(of: "^[a-z0-9][a-z0-9._-]{1,31}$", options: .regularExpression) != nil else {
            throw Failure.badLogin
        }
        let id = UUID().uuidString.lowercased()
        do {
            try database.run("""
                INSERT INTO account (id, login, name, role, level, password, temporary, created)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, [.text(id), .text(login), .text(Self.named(name, login: login)), .text(role.rawValue),
                      .text(Self.kept(level, role)), .text(hash), .int(temporary ? 1 : 0),
                      .real(Date().timeIntervalSince1970)])
        } catch let failure as Database.Failure where failure.isConstraint {
            throw Failure.loginTaken(login)
        }
        if temporary { try noteTemporary(id, hash) }
        guard let made = try account(id) else { throw Failure.unknownAccount }
        return made
    }

    /// What the row says: a level is kept for a user alone.
    private static func kept(_ level: AccessLevel, _ role: Role) -> String {
        (role.level == nil ? level : .read).rawValue
    }

    static func folded(_ login: String) -> String {
        login.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func named(_ name: String, login: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? login : String(name.prefix(100))
    }

    /// nil for a role this build does not know: such an account is let in
    /// nowhere.
    private static func account(_ row: Database.Row) -> Account? {
        guard let id = row.text("id"), let login = row.text("login"), let name = row.text("name"),
              let role = row.text("role").flatMap(Role.init(rawValue:)), let created = row.date("created") else {
            return nil
        }
        return Account(id: id, login: login, name: name, role: role,
                       // One this build does not know does less, not more.
                       level: role.level ?? row.text("level").flatMap(AccessLevel.init(rawValue:)) ?? .read,
                       disabled: row.int("disabled") != 0, temporaryPassword: row.int("temporary") != 0,
                       created: created, signedIn: row.date("signed_in"))
    }
}
