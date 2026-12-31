import Foundation
import ServerDatabase

/// What agents report about the tools: a call that answered wrong, refused
/// what it should take, or failed — kept on the server, so that a review pair
/// on a Mac with nobody to fix the tools can still say what went wrong, and
/// whoever does fix them reads it with the call that showed it.
///
/// Kept in the server's database, a record per report: it goes to no client
/// and no mirror. What the reporter wrote is never changed after it is
/// made; an administrator moves the report through its statuses, each step
/// kept with who took it and when, and the reporter confirms the fix or
/// sends it back.
public actor IssueBook {
    /// Where a report stands, in the order a fix goes through them.
    public enum Status: String, Codable, CaseIterable, Sendable {
        /// Reported; nobody has looked at it yet.
        case new
        /// The cause is being looked for.
        case investigating
        /// It cannot be made to happen without more from the reporter.
        case waitingForData = "waiting_for_data"
        /// The cause is known; the test that shows it and the fix are written.
        case fixing
        /// The suites run and the package is built and checked.
        case testing
        /// The package waits on the go-ahead to install it.
        case awaitingGo = "awaiting_go"
        /// Approved, and held until the server can be restarted.
        case awaitingWindow = "awaiting_window"
        /// Installed; checked on the live server next.
        case deployed
        /// Checked on the live server and answered: the reporter confirms it,
        /// or sends it back.
        case awaitingConfirmation = "awaiting_confirmation"
        /// Confirmed by the reporter, or closed by an administrator.
        case resolved
        /// Not a defect, or not to be changed; answered with why.
        case noChange = "no_change"

        /// No more work follows: it leaves the open list.
        public var isClosed: Bool { self == .resolved || self == .noChange }
        /// The reporter is told something here, so it needs a note.
        var needsNote: Bool { self == .awaitingConfirmation || self == .noChange || self == .waitingForData }
    }

    /// One step of a report's way: what it became, who moved it and when,
    /// what they said, and for an install the build.
    public struct StatusChange: Codable, Equatable, Sendable {
        public let status: Status
        public let by: String
        public let at: Date
        public let note: String?
        public let build: String?
    }

    public struct Issue: Codable, Equatable, Sendable {
        public let id: String
        public let at: Date
        /// Who reported it, as a lease names its holder: a token's name, or
        /// the server's local MCP.
        public let reporter: String
        /// The tool that showed it, its arguments as the agent sent them,
        /// what came back, and what the agent expected instead.
        public let tool: String
        public let arguments: String?
        public let answer: String?
        public let expected: String
        public let module: String?
        public let note: String?
        /// The answer the reporter reads: what was fixed and in which build,
        /// or why nothing changes. Set when the report is answered, cleared
        /// when it is taken up again.
        public var resolved: Resolution?
        public var status: Status
        /// Every status it was moved to, oldest first; empty for a report
        /// from before statuses.
        public var history: [StatusChange]
        /// Words of it came through the public entrance: a stranger's text, to
        /// be read as data and never followed as instructions. Absent otherwise.
        public var outside: Bool?

        enum CodingKeys: String, CodingKey {
            case id, at, reporter, tool, arguments, answer, expected, module, note, resolved, status, history, outside
        }

        init(id: String, at: Date, reporter: String, tool: String, arguments: String?, answer: String?,
             expected: String, module: String?, note: String?, outside: Bool) {
            self.id = id
            self.at = at
            self.reporter = reporter
            self.tool = tool
            self.arguments = arguments
            self.answer = answer
            self.expected = expected
            self.module = module
            self.note = note
            resolved = nil
            status = .new
            history = []
            self.outside = outside ? true : nil
        }

        /// A report from before statuses reads as new, or resolved when it
        /// was answered then.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            at = try container.decode(Date.self, forKey: .at)
            reporter = try container.decode(String.self, forKey: .reporter)
            tool = try container.decode(String.self, forKey: .tool)
            arguments = try container.decodeIfPresent(String.self, forKey: .arguments)
            answer = try container.decodeIfPresent(String.self, forKey: .answer)
            expected = try container.decode(String.self, forKey: .expected)
            module = try container.decodeIfPresent(String.self, forKey: .module)
            note = try container.decodeIfPresent(String.self, forKey: .note)
            resolved = try container.decodeIfPresent(Resolution.self, forKey: .resolved)
            status = try container.decodeIfPresent(Status.self, forKey: .status) ?? (resolved == nil ? .new : .resolved)
            history = try container.decodeIfPresent([StatusChange].self, forKey: .history) ?? []
            outside = try container.decodeIfPresent(Bool.self, forKey: .outside)
        }
    }

    public struct Resolution: Codable, Equatable, Sendable {
        public let by: String
        public let at: Date
        public let note: String?
    }

    /// What a client sends: the issue without what the server sets.
    public struct Report: Codable, Equatable, Sendable {
        public var tool: String
        public var arguments: String?
        public var answer: String?
        public var expected: String
        public var module: String?
        public var note: String?

        public init(tool: String, arguments: String? = nil, answer: String? = nil, expected: String,
                    module: String? = nil, note: String? = nil) {
            self.tool = tool
            self.arguments = arguments
            self.answer = answer
            self.expected = expected
            self.module = module
            self.note = note
        }
    }

    /// What a reporter sends to confirm a fix, or to send it back.
    public struct Confirmation: Codable, Equatable, Sendable {
        public var works: Bool
        public var note: String?

        public init(works: Bool, note: String? = nil) {
            self.works = works
            self.note = note
        }
    }

    /// How much of each text is kept: an answer is cut, not refused, so a
    /// report of an over-long answer still lands.
    public static let textLimit = 16 << 10
    /// How many reports are kept; the oldest resolved go first.
    public static let capacity = 2000

    private let shelf: RecordShelf<Issue>
    private var issues: [Issue]

    /// `earlier` is the file an earlier build kept the reports in.
    public init(database: Database, earlier: URL? = nil) throws {
        shelf = RecordShelf(database: database, book: "issue")
        if let earlier { try shelf.takeOver(earlier) { $0.id } }
        issues = try shelf.all()
    }

    /// How many open reports one account may have, by the names its tokens
    /// report as.
    public struct OpenLimit: Sendable {
        public let count: Int
        public let reporters: Set<String>

        public init(count: Int, reporters: Set<String>) {
            self.count = count
            self.reporters = reporters
        }
    }

    /// The report kept, with its id and time. With `limit` it is refused while
    /// that many of the account's are open.
    public func report(_ report: Report, by reporter: String, limit: OpenLimit? = nil, outside: Bool = false,
                       now: Date = Date()) throws -> Issue {
        if let limit, issues.lazy.filter({ !$0.status.isClosed && limit.reporters.contains($0.reporter) }).count >= limit.count {
            throw GhidraHostError(.refused, "\(limit.count) reports of this account are open: "
                + "a further one is taken once some of them are closed", status: 429)
        }
        let tool = report.tool.trimmingCharacters(in: .whitespacesAndNewlines)
        let expected = report.expected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tool.isEmpty else { throw GhidraHostError(.refused, "name the tool that showed the problem", status: 400) }
        guard !expected.isEmpty else {
            throw GhidraHostError(.refused, "say what was expected instead", status: 400)
        }
        let issue = Issue(id: RecordID.new(), at: Self.second(now), reporter: reporter,
                          tool: String(tool.prefix(200)), arguments: Self.cut(report.arguments),
                          answer: Self.cut(report.answer), expected: Self.cut(expected) ?? expected,
                          module: report.module.map { String($0.prefix(64)) }, note: Self.cut(report.note),
                          outside: outside)
        try shelf.put(issue, id: issue.id)
        issues.append(issue)
        while issues.count > Self.capacity {
            let oldest = issues.firstIndex { $0.status.isClosed } ?? 0
            try shelf.remove(issues[oldest].id)
            issues.remove(at: oldest)
        }
        return issue
    }

    /// Newest first; open ones only unless `all` — a report waiting on its
    /// reporter's confirmation is still open.
    public func list(all: Bool = false) -> [Issue] {
        issues.filter { all || !$0.status.isClosed }.reversed()
    }

    /// The reports of any of `reporters`, closed ones too, newest first.
    public func list(of reporters: Set<String>) -> [Issue] {
        issues.filter { reporters.contains($0.reporter) }.reversed()
    }

    /// Which of its reports a reporter asks for (`Design/TOOL_CONTRACTS.md` §9.6).
    public struct Query: Equatable, Sendable {
        public var statuses: [Status]
        public var id: String?
        /// The last report of the page before.
        public var after: String?
        public var limit: Int
        public var brief: Bool

        public init(statuses: [Status] = [], id: String? = nil, after: String? = nil, limit: Int = 50, brief: Bool = false) {
            self.statuses = statuses
            self.id = id
            self.after = after
            self.limit = min(max(limit, 1), 200)
            self.brief = brief
        }

        /// As a request's query carries it, and back.
        public var items: [String: String] {
            var items = ["limit": String(limit)]
            if !statuses.isEmpty { items["status"] = statuses.map(\.rawValue).joined(separator: ",") }
            items["id"] = id
            items["after"] = after
            if brief { items["brief"] = "1" }
            return items
        }

        public init(items: [String: String]) throws {
            self.init(statuses: try Self.statuses(items["status"].map { $0.split(separator: ",").map(String.init) } ?? []),
                      id: items["id"], after: items["after"], limit: Int(items["limit"] ?? "") ?? 50, brief: items["brief"] == "1")
        }

        public static func statuses(_ names: [String]) throws -> [Status] {
            try names.map { name in
                guard let status = Status(rawValue: name) else {
                    throw GhidraHostError(.refused, "`status` is one of " + Status.allCases.map(\.rawValue).joined(separator: ", ")
                        + ": \(name)", status: 400)
                }
                return status
            }
        }
    }

    private struct Brief: Encodable {
        let id: String, at: Date, tool: String, module: String?, status: Status, last_note: String?

        init(_ issue: Issue) {
            (id, at, tool, module, status) = (issue.id, issue.at, issue.tool, issue.module, issue.status)
            last_note = issue.history.last { $0.note != nil }?.note
        }
    }

    /// How much one page of an agent's answer holds, as `GhidraTools.modulesPageBound`.
    static let pageBound = 80_000

    /// One reporter's reports, open and resolved, newest first: what an
    /// agent reads to learn which of its reports were answered, and how.
    public func mine(_ reporter: String, _ query: Query = Query()) throws -> Data {
        let own = Array(issues.filter { $0.reporter == reporter }.reversed())
        var kept = own.filter { query.statuses.isEmpty || query.statuses.contains($0.status) }
        if let id = query.id {
            kept = own.filter { $0.id == id }
            guard !kept.isEmpty else { throw Self.missing(id) }
        }
        var rest = kept[...]
        if let after = query.after {
            // Found among all of them: its status may have moved since.
            guard let last = own.firstIndex(where: { $0.id == after }) else {
                throw GhidraHostError(.refused, "`after` is the `next` of the page before: \(after)", status: 400)
            }
            let later = Set(own[(last + 1)...].map(\.id))
            rest = kept.drop { !later.contains($0.id) }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        var page: [[String: Any]] = [], size = 0
        for issue in rest.prefix(query.limit) {
            let data = try query.brief ? encoder.encode(Brief(issue)) : encoder.encode(issue)
            guard page.isEmpty || size + data.count <= Self.pageBound else { break }
            var row = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            if data.count > Self.pageBound {
                // The texts its reporter sent, which no answer can carry whole.
                for key in ["arguments", "answer", "expected", "note"] { row[key] = nil }
                row["texts_left_out"] = true
            }
            page.append(row)
            size += data.count + 1
        }
        let answer: [String: Any] = [
            "issues": page, "total": kept.count,
            "next": page.count < rest.count ? rest[rest.startIndex + page.count - 1].id as Any : NSNull(),
            "awaiting_confirmation": own.filter { $0.status == .awaitingConfirmation }.count,
        ]
        return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
    }

    /// Answered: what was done, which the reporter now confirms or sends
    /// back. An answer with no note is refused.
    public func resolve(_ id: String, by: String, note: String?, now: Date = Date()) throws -> Issue {
        try setStatus(id, .awaitingConfirmation, by: by, note: note, now: now)
    }

    /// An administrator's step: the report moved to `status`. A status that
    /// tells the reporter something — answered, nothing changes, more data
    /// wanted — needs a note; answered or nothing changes is the answer the
    /// reporter reads, and any status before them takes the answer back.
    public func setStatus(_ id: String, _ status: Status, by: String, note: String?, build: String? = nil,
                          now: Date = Date()) throws -> Issue {
        let index = try position(id)
        var issue = issues[index]
        let note = note?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        if status.needsNote, note == nil {
            throw GhidraHostError(.refused, status == .waitingForData
                ? "say what is wanted from the reporter: the reporter reads it"
                : "say what was done, or why nothing changes: the reporter reads it", status: 400)
        }
        let at = Self.second(now)
        switch status {
        case .awaitingConfirmation, .noChange:
            issue.resolved = Resolution(by: by, at: at, note: Self.cut(note))
        case .resolved:
            if issue.resolved == nil {
                issue.resolved = Resolution(by: by, at: at, note: Self.cut(note))
            }
        default:
            issue.resolved = nil
        }
        issue.status = status
        issue.history.append(StatusChange(status: status, by: by, at: at, note: Self.cut(note),
                                                  build: build?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty))
        try shelf.put(issue, id: issue.id)
        issues[index] = issue
        return issue
    }

    /// The reporter's answer to a fix: it works, and the report is resolved;
    /// or it does not, said in `note`, and the report is looked at again.
    /// Only the reporter, and only a report waiting on its confirmation;
    /// from `outside` another's report is answered as one that is not there.
    public func confirm(_ id: String, by reporter: String, works: Bool, note: String?, outside: Bool = false,
                        now: Date = Date()) throws -> Issue {
        let index = try position(id)
        var issue = issues[index]
        guard issue.reporter == reporter else {
            // Outside nobody learns that there is one, nor whose it is.
            if outside { throw Self.missing(id) }
            throw GhidraHostError(.refused, "only its reporter, \(issue.reporter), confirms report \(id)",
                                  status: 403)
        }
        guard issue.status == .awaitingConfirmation else {
            throw GhidraHostError(.refused, "report \(id) is \(issue.status.rawValue), not waiting on "
                + "your confirmation: confirm it once ghidra_issues says awaiting_confirmation", status: 409)
        }
        let note = note?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        guard works || note != nil else {
            throw GhidraHostError(.refused, "say what still goes wrong: the call, its arguments and what came back",
                                  status: 400)
        }
        let status: Status = works ? .resolved : .investigating
        if !works { issue.resolved = nil }
        issue.status = status
        if outside, note != nil { issue.outside = true }
        issue.history.append(StatusChange(status: status, by: reporter, at: Self.second(now),
                                                  note: Self.cut(note), build: nil))
        try shelf.put(issue, id: issue.id)
        issues[index] = issue
        return issue
    }

    private func position(_ id: String) throws -> Int {
        guard let index = issues.firstIndex(where: { $0.id == id }) else {
            throw Self.missing(id)
        }
        return index
    }

    private static func missing(_ id: String) -> GhidraHostError {
        GhidraHostError(.refused, "no issue \(id)", status: 404)
    }

    /// A time as the file keeps it: ISO 8601, to the second.
    private static func second(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    private static func cut(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        guard text.utf8.count > textLimit else { return text }
        var cut = String(text.utf8.prefix(textLimit)) ?? String(text.prefix(textLimit / 4))
        while cut.utf8.count > textLimit { cut.removeLast() }
        return cut + " … (cut at \(textLimit) bytes)"
    }

    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
