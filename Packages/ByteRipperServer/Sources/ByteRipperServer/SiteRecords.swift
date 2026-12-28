import AgentKit
import Foundation
import GhidraHost
import ServerConsole
import ServerSite

/// The reports and tickets of one account as the site shows them: a short list,
/// and one record with its texts. The fields are named here one by one, so that
/// what a record gains later is not public by itself: who reported, answered or
/// reviewed is left out.
enum SiteRecords {
    static let most = 50
    /// A ticket has any number of remarks and replies: the newest that fit.
    static let largest = 900 << 10

    static func issue(_ issue: IssueBook.Issue, texts: Bool) -> JSONValue {
        var row: [String: JSONValue] = ["id": .string(issue.id), "at": date(issue.at), "tool": .string(issue.tool),
                                        "status": .string(issue.status.rawValue)]
        guard texts else { return .object(row) }
        for (name, text) in [("module", issue.module), ("expected", issue.expected), ("arguments", issue.arguments), ("answer", issue.answer),
                             ("note", issue.note), ("resolution", issue.resolved?.note)] { row[name] = text.map { .string($0) } }
        return .object(row)
    }

    static func ticket(_ ticket: TicketBook.Ticket, of holders: Set<String>, texts: Bool) -> JSONValue {
        var row: [String: JSONValue] = [
            "module": .string(ticket.module), "name": ticket.name.map { .string($0) } ?? .null, "opened": date(ticket.opened),
            "state": .string(ticket.state), "remarks": .int(Int64(ticket.remarks.count)), "open_remarks": .int(Int64(ticket.openRemarks)),
        ]
        guard texts else { return .object(row) }
        var room = largest, leftOut = 0
        func fits(_ value: JSONValue) -> Bool {
            let size = value.encoded().count
            guard leftOut == 0, size <= room else { leftOut += 1; return false }
            room -= size
            return true
        }
        var shown: [JSONValue] = []
        for remark in ticket.remarks.reversed() {
            var members: [String: JSONValue] = [
                "at": date(remark.at), "own": .bool(holders.contains(remark.holder)), "severity": .string(remark.severity.rawValue),
                "status": .string(remark.status.rawValue), "text": .string(remark.text),
            ]
            members["function"] = remark.function.map { .string($0) }
            members["address"] = remark.address.map { .string($0) }
            guard fits(.object(members)) else { continue }
            var thread: [JSONValue] = []
            for reply in remark.thread.reversed() {
                var said: [String: JSONValue] = ["at": date(reply.at), "own": .bool(holders.contains(reply.holder))]
                said["text"] = reply.text.map { .string($0) }
                said["status"] = reply.status.map { .string($0.rawValue) }
                if fits(.object(said)) { thread.append(.object(said)) }
            }
            members["thread"] = .array(thread.reversed())
            shown.append(.object(members))
        }
        row["shown"] = .array(shown.reversed())
        row["left_out"] = .int(Int64(leftOut))
        return .object(row)
    }

    private static func date(_ date: Date) -> JSONValue { .string(date.formatted(.iso8601)) }
}
