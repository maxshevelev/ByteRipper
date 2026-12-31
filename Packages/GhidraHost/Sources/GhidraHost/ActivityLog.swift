import CodeAnalysis
import Foundation
import ServerDatabase

/// What happened to the store's modules and to the server that keeps it, as
/// the console's Activity page shows it live: revisions published, publishes
/// that stored nothing new or were refused, leases taken, given back and
/// closed — each with its holder — documents uploaded and deleted, and the
/// server's starts and stops with its version. A start with no stop before it is a server that died.
///
/// Rows of the server's database: no object of the CAS, and no mirror takes
/// them. What is older than `keep` goes, at most once per `pruneEvery`.
public final class ActivityLog: @unchecked Sendable {
    public struct Event: Codable, Equatable, Sendable {
        /// Numbered by the log, from 1, so a reader asks for what came after
        /// the last it has.
        public var seq: Int = 0
        /// ISO 8601, UTC.
        public var at: String = ""
        /// One of `Kind`'s values; a reader shows one it does not know as it is.
        public var kind: String
        public var module: String?
        /// The module's name, as its project has it.
        public var name: String?
        /// Who holds or held the module: a token's name, or the local MCP.
        public var holder: String?
        /// Who closed a lease, or published for a holder.
        public var by: String?
        public var revision: Int?
        /// Whose agent published the revision, as the revision says it.
        public var publisher: RevisionPublisher?
        /// The server's version and commit, on a start and a stop.
        public var version: String?
        public var commit: String?
        public var pid: Int32?
        /// Why a publish was refused; on a give-back, `discarded` when the
        /// holder's changes went unpublished.
        public var reason: String?
        /// On a start: the server before it ended with no stop.
        public var unclean: Bool?

        public init(kind: String, module: String? = nil, name: String? = nil, holder: String? = nil,
                    by: String? = nil, revision: Int? = nil, version: String? = nil, commit: String? = nil,
                    pid: Int32? = nil, reason: String? = nil, unclean: Bool? = nil,
                    publisher: RevisionPublisher? = nil) {
            self.kind = kind
            self.module = module
            self.name = name
            self.holder = holder
            self.by = by
            self.revision = revision
            self.version = version
            self.commit = commit
            self.pid = pid
            self.reason = reason
            self.unclean = unclean
            self.publisher = publisher
        }
    }

    public enum Kind {
        public static let serverStart = "server_start"
        public static let serverStop = "server_stop"
        /// A new revision of the module's review.
        public static let publish = "publish"
        /// A publish that stored the revision the module had.
        public static let publishUnchanged = "publish_unchanged"
        public static let publishRefused = "publish_refused"
        public static let leaseTake = "lease_take"
        public static let leaseRelease = "lease_release"
        public static let leaseClose = "lease_close"
        /// A kept project let go: `reason` counts the changes that went with it.
        public static let projectForget = "project_forget"
        /// A document uploaded and deleted through the console: `name` is the
        /// document's, `by` the token's, `reason` its id, file and bytes.
        public static let documentAdd = "document_add"
        public static let documentDelete = "document_delete"
        /// Limits of the public entrance changed: `name` is the account's login
        /// or `everybody`, `reason` the values before and after.
        public static let entranceLimit = "entrance_limit"
        /// What the server may use changed: `reason` the values before and after.
        public static let resources = "resources"
        /// The public entrance opened or closed: `reason` says which.
        public static let entranceSwitch = "entrance_switch"
        /// A token of this server that the public entrance refuses was shown
        /// there: `name` is the token's, `reason` `admin` or `no_account`.
        public static let entranceToken = "entrance_token"
    }

    public let database: Database
    public let keep: TimeInterval
    public let pruneEvery: TimeInterval
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var prunedAt: Date?

    private static let stamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// `earlier` is the file of JSON lines an earlier build kept the log in:
    /// taken in once, numbers and all, and left there.
    public init(database: Database, earlier: URL? = nil, keep: TimeInterval = 14 * 86_400,
                pruneEvery: TimeInterval = 86_400, now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.database = database
        self.keep = keep
        self.pruneEvery = pruneEvery
        self.now = now
        if let earlier { try takeOver(earlier) }
        pruneIfDue()
    }

    /// The event written down, numbered and stamped now. One that cannot be
    /// written is lost, with the number 0: what it tells of goes on.
    @discardableResult
    public func append(_ event: Event) -> Event {
        var event = event
        event.at = Self.stamp.string(from: now())
        do {
            event.seq = try database.transaction {
                try insert(event, seq: nil)
                return try lastGiven()
            }
        } catch {
            event.seq = 0
        }
        pruneIfDue()
        return event
    }

    /// The events after `seq`, oldest first, at most `limit` — the newest
    /// ones when there are more.
    public func events(after seq: Int = 0, limit: Int = 500) -> [Event] {
        read("WHERE seq > ? ORDER BY seq DESC LIMIT ?", [.int(Int64(seq)), .int(Int64(max(0, limit)))]).reversed()
    }

    /// The last number given; the next event gets the one after it.
    public var lastNumber: Int { (try? lastGiven()) ?? 0 }

    /// The last event of these kinds.
    public func last(of kinds: Set<String>) -> Event? {
        let places = Array(repeating: "?", count: kinds.count).joined(separator: ", ")
        return read("WHERE kind IN (\(places)) ORDER BY seq DESC LIMIT 1", kinds.map { .text($0) }).first
    }

    // MARK: -

    private func insert(_ event: Event, seq: Int?) throws {
        let body = String(decoding: try Self.encoder.encode(event), as: UTF8.self)
        try database.run("INSERT INTO event (seq, at, kind, body) VALUES (?, ?, ?, ?)",
                         [seq.map { .int(Int64($0)) } ?? .null, .text(event.at), .text(event.kind), .text(body)])
    }

    /// SQLite's own count of the numbers given, which a pruning leaves.
    private func lastGiven() throws -> Int {
        Int(try database.rows("SELECT seq FROM sqlite_sequence WHERE name = 'event'").first?.int("seq") ?? 0)
    }

    /// The row's number is the event's; a row that does not read is skipped.
    private func read(_ which: String, _ values: [Database.Value]) -> [Event] {
        let decoder = JSONDecoder()
        return ((try? database.rows("SELECT seq, body FROM event \(which)", values)) ?? []).compactMap { row in
            guard let body = row.text("body"),
                  var event = try? decoder.decode(Event.self, from: Data(body.utf8)) else { return nil }
            event.seq = Int(row.int("seq") ?? 0)
            return event
        }
    }

    /// What is older than `keep` goes, when the last pruning was `pruneEvery`
    /// ago or more. A stamp sorts as its text does.
    private func pruneIfDue() {
        lock.lock()
        defer { lock.unlock() }
        let moment = now()
        if let then = prunedAt, moment.timeIntervalSince(then) < pruneEvery { return }
        let cutoff = Self.stamp.string(from: moment.addingTimeInterval(-keep))
        guard (try? database.run("DELETE FROM event WHERE at < ?", [.text(cutoff)])) != nil else { return }
        prunedAt = moment
    }

    private func takeOver(_ file: URL) throws {
        // Beside it, the last number at the last pruning: one that dropped
        // every event must not have them numbered again.
        let pruned = file.deletingPathExtension().appendingPathExtension("pruned")
        try database.once("event from its file", from: [file, pruned]) {
            let decoder = JSONDecoder()
            let data = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : Data()
            // A line cut short by a server that died is skipped.
            let earlier = data.split(separator: UInt8(ascii: "\n"))
                .compactMap { try? decoder.decode(Event.self, from: Data($0)) }
            var last = 0
            for event in earlier where event.seq > last {
                try insert(event, seq: event.seq)
                last = event.seq
            }
            let given = ((try? String(contentsOf: pruned, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline)
                .dropFirst().first.flatMap { Int($0) } ?? 0
            if given > last {
                try insert(Event(kind: "none"), seq: given)
                try database.run("DELETE FROM event WHERE seq = ?", [.int(Int64(given))])
            }
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}
