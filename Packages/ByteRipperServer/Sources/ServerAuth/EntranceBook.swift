import Foundation
import ServerDatabase

/// What each account used at the public entrance, day by day, and how much it
/// may (`Design/SERVER_ACCOUNTS.md` §9). Amounts only: not what was read.
///
/// The server alone writes it. All of it is in memory, a record for an account
/// and a day; what changed goes to the database at `flush`, about once a
/// minute. Books of the `record` table and no table of its own: an earlier
/// build refuses a database with a step it does not know, and must open this one.
public final class EntranceBook: @unchecked Sendable {
    /// What an administrator may set, for everybody and for one account.
    public enum Limit: String, CaseIterable, Sendable {
        /// Answered in a day.
        case bytes
        /// In a minute.
        case requests
        /// Made in a day.
        case reports
        case openReports = "open_reports"
        /// Live ones of the account, wherever they are made.
        case tokens

        public var standard: Int {
            switch self {
            case .bytes: return 500 << 20
            case .requests: return 1200
            case .reports: return 20
            case .openReports: return 100
            case .tokens: return 5
            }
        }

        /// The least keeps an account from being shut out by a slip of the
        /// hand: that is what disabling it is for.
        public var bounds: ClosedRange<Int> {
            switch self {
            case .bytes: return 10 << 20 ... 50 << 30
            case .requests: return 60...6000
            case .reports: return 1...200
            case .openReports: return 1...1000
            case .tokens: return 1...100
            }
        }
    }

    /// The limit that refused a call: one an administrator sets, or the server's own.
    public enum Refusal: String, CaseIterable, Sendable {
        case bytes, requests, reports
        case openReports = "open_reports"
        /// Too many calls of the account at once.
        case held
        /// Too many of all accounts.
        case together
        /// No turn or no room for the answer in time.
        case turn
    }

    public struct Used: Codable, Equatable, Sendable {
        public var requests = 0
        public var bytes = 0
        public var reports = 0
        public var refused: [String: Int] = [:]
        public internal(set) var seen: Date

        public mutating func refuse(_ why: Refusal) { refused[why.rawValue, default: 0] += 1 }
    }

    /// One account's day, UTC.
    public struct Day: Codable, Equatable, Sendable {
        public let account: String
        /// Days since 1970.
        public let day: Int
        public internal(set) var used: Used
        /// The most calls at once.
        public internal(set) var together = 0
        /// What of it each token used, by the token's id: a device has one of
        /// its own. The limits are the account's, over all of them.
        public internal(set) var tokens: [String: Used] = [:]

        public var start: Date { Date(timeIntervalSince1970: TimeInterval(day) * EntranceBook.day) }
    }

    public struct Failure: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    /// The values of one account, or everybody's.
    private struct Values: Codable {
        let account: String
        var limits: [String: Int]
    }

    private struct Key: Hashable {
        let account: String
        let day: Int
        var id: String { "\(day) \(account)" }
    }

    static let day: TimeInterval = 86_400
    /// Today, and as many days before it.
    public static let kept = 30
    private static let limitBook = "entrance_limit"
    /// No account's id, which is a UUID.
    private static let everybody = "everybody"

    private let days: RecordShelf<Day>
    private let values: RecordShelf<Values>
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    /// One write at a time; taken before `lock`, never inside it.
    private let writing = NSLock()
    private var used: [Key: Day] = [:]
    private var changed: Set<Key> = []
    private var limits: [String: [Limit: Int]] = [:]

    /// What the site of the entrance is counted under, beside the tokens' ids.
    public static let site = "site"

    /// What does not read is left out and said: a limit is then the standard
    /// one, never none.
    public init(database: Database, now: @escaping @Sendable () -> Date = { Date() },
                log: (String) -> Void = { _ in }) {
        days = RecordShelf(database: database, book: "entrance_day")
        values = RecordShelf(database: database, book: Self.limitBook)
        self.now = now
        do {
            for value in try values.all() {
                limits[value.account] = value.limits.reduce(into: [:]) { kept, given in
                    guard let limit = Limit(rawValue: given.key), limit.bounds.contains(given.value) else {
                        return log("the entrance's limit \(given.key) = \(given.value) of \(value.account) is not one, and is left out")
                    }
                    kept[limit] = given.value
                }
            }
        } catch {
            log("the entrance's limits do not read, the standard ones are in force: \(error)")
        }
        do {
            for day in try days.all() { used[Key(account: day.account, day: day.day)] = day }
        } catch {
            log("what the accounts used at the entrance does not read, and is counted anew: \(error)")
        }
    }

    // MARK: Limits

    /// The value in force.
    public func limit(_ limit: Limit, of account: String) -> Int {
        lock.withLock { limits[account]?[limit] ?? limits[Self.everybody]?[limit] ?? limit.standard }
    }

    /// The value in force as the database has it, for whoever is in a
    /// transaction of its own or in another process: a token is made in both.
    static func limit(_ limit: Limit, of account: String, in database: Database) throws -> Int {
        for who in [account, everybody] {
            guard let body = try database.rows("SELECT body FROM record WHERE book = ? AND id = ?",
                                               [.text(limitBook), .text(who)]).first?.text("body"),
                  let value = (try? JSONDecoder().decode(Values.self, from: Data(body.utf8)))?.limits[limit.rawValue],
                  limit.bounds.contains(value) else { continue }
            return value
        }
        return limit.standard
    }

    /// The account's own value, or everybody's where none is named; nil where
    /// nobody set one.
    public func given(_ limit: Limit, to account: String?) -> Int? {
        lock.withLock { limits[account ?? Self.everybody]?[limit] }
    }

    /// Sets values, or takes them away where nil. All of them or none; in force
    /// from the next request.
    public func set(_ changes: [Limit: Int?], for account: String?) throws {
        for (limit, value) in changes {
            if let value, !limit.bounds.contains(value) {
                throw Failure(description: "\(limit.rawValue) is from \(limit.bounds.lowerBound) to \(limit.bounds.upperBound)")
            }
        }
        let who = account ?? Self.everybody
        try writing.withLock {
            var own = lock.withLock { limits[who] ?? [:] }
            for (limit, value) in changes { own[limit] = value }
            if own.isEmpty {
                try values.remove(who)
            } else {
                try values.put(.init(account: who, limits: Dictionary(uniqueKeysWithValues: own.map { ($0.key.rawValue, $0.value) })), id: who)
            }
            lock.withLock { limits[who] = own }
        }
    }

    // MARK: What is used

    /// Counts for the account's today and for its token's, and answers the
    /// account's. `together` is how many calls it has at once now.
    @discardableResult
    public func count(_ account: String, token: String, together: Int = 0, _ change: (inout Used) -> Void = { _ in }) -> Day {
        let time = now()
        return lock.withLock {
            let key = Key(account: account, day: Self.number(of: time))
            var day = used[key] ?? Day(account: account, day: key.day, used: Used(seen: time))
            change(&day.used)
            day.used.seen = time
            change(&day.tokens[token, default: Used(seen: time)])
            day.tokens[token]?.seen = time
            day.together = max(day.together, together)
            used[key] = day
            changed.insert(key)
            return day
        }
    }

    /// Seconds to the next day.
    public var left: Int {
        let time = now().timeIntervalSince1970
        return max(1, Int((Self.day - time.truncatingRemainder(dividingBy: Self.day)).rounded(.up)))
    }

    /// The account's days, the newest first; one without a request is not there.
    public func days(of account: String) -> [Day] {
        lock.withLock { used.values.filter { $0.account == account } }.sorted { $0.day > $1.day }
    }

    public func today(of account: String) -> Day? {
        let key = Key(account: account, day: Self.number(of: now()))
        return lock.withLock { used[key] }
    }

    /// Writes what changed since the last time, and lets go of what is older
    /// than `kept`. What could not be written is written the next time.
    public func flush() throws {
        try writing.withLock {
            let oldest = Self.number(of: now()) - Self.kept
            let (rows, gone) = lock.withLock { () -> ([Key: Day], [Key]) in
                let gone = used.keys.filter { $0.day < oldest }
                for key in gone { used[key] = nil }
                changed.subtract(gone)
                defer { changed = [] }
                return (used.filter { changed.contains($0.key) }, gone)
            }
            guard !rows.isEmpty || !gone.isEmpty else { return }
            do {
                try days.database.transaction {
                    for (key, day) in rows { try days.put(day, id: key.id) }
                    for key in gone { try days.remove(key.id) }
                }
            } catch {
                lock.withLock { changed.formUnion(rows.keys) }
                throw error
            }
        }
    }

    private static func number(of time: Date) -> Int { Int((time.timeIntervalSince1970 / day).rounded(.down)) }
}
