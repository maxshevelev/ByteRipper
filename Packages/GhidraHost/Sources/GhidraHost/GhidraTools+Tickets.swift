import AgentKit
import CodeAnalysis
import Foundation

/// The review board as tools: a verifier writes what is wrong in a module's
/// review, the reviewer answers and fixes it there, and a verifier other than
/// the reviewer closes the module's ticket (`TicketBook`).
extension GhidraTools {
    static let agentProperty = AgentSchema.string(
        "Your own name as an agent, e.g. \"Review Manager\" or \"Verifier · devex-macbook\": several agents share "
            + "one token, and the board tells them apart by it. Use the same name every time.")

    static func ticketTools(_ backend: GhidraBackend) -> [AgentTool] {
        [ticketsTool(backend), remarkTool(backend), replyTool(backend), closeTicketTool(backend)]
    }

    static func ticketsTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_tickets",
            title: "Read the review board",
            description: """
                The review board: one ticket per module, holding the remarks verifying agents made on its \
                review, each with its author, severity (`wrong`, `misleading`, `cosmetic`), status (`open`, \
                `answered`, `fixed`, `wont_fix`, `verified`) and thread of replies. With `module`, that \
                module's ticket (`state: "none"` when it has none): each remark's id, severity, status, \
                author, place and revision, its text cut at 200 characters, and `replies`, how many its \
                thread has. Without, the tickets under `tickets`, newest activity first, each as its \
                module, name, state, reviewer, `remarks` and `open_remarks` counts and, when closed, \
                `closed` (at, by, note); paged by `limit` and `after`, with `total`. They are narrowed \
                by `state` — `open` (a remark is still to be dealt with), `settled` (none is, not yet \
                closed), `closed` — and by `author`, an agent's name: a reviewer reads `author` = its \
                own name to find the remarks on its work, and `state: "open"` for what waits. A \
                ticket's `reviewer` is the agent that took the module into work last. `verbose: true` \
                gives the tickets whole: every remark's full text and thread.
                """,
            inputSchema: AgentSchema.object([
                "module": moduleProperty,
                "state": AgentSchema.choice(["open", "settled", "closed"], "Only tickets in this state."),
                "author": AgentSchema.string("Only tickets where this agent wrote, replied or is the reviewer."),
                "limit": AgentSchema.limit(default: 50, maximum: 500),
                "after": AgentSchema.string("The `next` of the page before."),
                "verbose": AgentSchema.boolean("The tickets whole: every remark's full text and its thread.")
            ]),
            annotations: .readOnly
        ) { call in
            let arguments = call.arguments
            let module = try arguments.optionalString("module")
            let request = TicketBook.Request(action: module == nil ? .list : .read, module: module,
                                             state: try arguments.optionalString("state"),
                                             author: try arguments.optionalString("author"))
            let verbose = try arguments.bool("verbose", default: false)
            let answered = try await answer { try await backend.tickets(request) }
            guard case .json(let value) = answered else { return answered }
            return .json(try ticketsAnswer(value, module: module != nil, verbose: verbose, arguments: arguments))
        }
    }

    static func remarkTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_ticket_remark",
            title: "Write a remark on a module's review",
            description: """
                Writes a remark on the module's ticket — made if the module has none, opened again if it \
                was closed: a closed module is open again until a verifier closes it once more. One remark \
                per finding: what the review says, what the code does, where (`function`, `address`), and \
                `severity`: `wrong` (the review says what the code does not do), `misleading` (true, but a \
                reader gets a wrong idea), `cosmetic` (wording, a name's style). The remark is raised \
                against the module's published revision unless `revision` names another. It stays open \
                across revisions until a verifier marks it `verified`. Answers with the new remark and the \
                ticket's state and counts; `ghidra_tickets` with `module` and `verbose: true` reads the whole ticket.
                """,
            inputSchema: AgentSchema.object([
                "agent": agentProperty,
                "module": moduleProperty,
                "severity": AgentSchema.choice(TicketBook.Severity.allCases.map(\.rawValue), "How much it matters."),
                "text": AgentSchema.string("The finding: what the review says, what the code does, what it should say."),
                "function": AgentSchema.string("The function it is in, by name or entry."),
                "address": AgentSchema.string("The address it is about, hex."),
                "revision": AgentSchema.integer("The revision read, when not the last published.")
            ], required: ["agent", "module", "severity", "text"]),
            annotations: .edit
        ) { call in
            let arguments = call.arguments
            guard let severity = TicketBook.Severity(rawValue: try arguments.string("severity")) else {
                throw AgentToolError("`severity` is wrong, misleading or cosmetic.")
            }
            let remark = TicketBook.NewRemark(
                severity: severity, text: try arguments.string("text"),
                function: try arguments.optionalString("function"), address: try arguments.optionalString("address"),
                revision: arguments["revision"] == nil ? nil : Int(clamping: try arguments.integer("revision")))
            let request = TicketBook.Request(action: .add, agent: try arguments.string("agent"),
                                             module: try arguments.string("module"), remark: remark)
            return try await answer { ticketWrite(try await backend.tickets(request), remark: .last) }
        }
    }

    static func replyTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_ticket_reply",
            title: "Reply to a remark",
            description: """
                Replies in a remark's thread and, with `status`, moves it on. The reviewer sets `answered` \
                (a reply, the review unchanged — say why), `fixed` (with the `revision` the fix is \
                published in) or `wont_fix` (say why). Another agent — not the one that took the module \
                into work — sets `verified` after reading the fix or accepting the answer, or `open` when \
                it is not right yet; the reviewer setting either is refused. A reply with no `status` is \
                part of the conversation. Answers with that remark (its last reply) and the ticket's state \
                and counts.
                """,
            inputSchema: AgentSchema.object([
                "agent": agentProperty,
                "module": moduleProperty,
                "id": AgentSchema.string("The remark's `id`, as `ghidra_tickets` lists it."),
                "text": AgentSchema.string("The reply."),
                "status": AgentSchema.choice(TicketBook.Status.allCases.map(\.rawValue), "The remark's new status."),
                "revision": AgentSchema.integer("For `fixed`: the revision the fix is published in.")
            ], required: ["agent", "module", "id"]),
            annotations: .edit
        ) { call in
            let arguments = call.arguments
            var status: TicketBook.Status?
            if let text = try arguments.optionalString("status") {
                guard let value = TicketBook.Status(rawValue: text) else {
                    throw AgentToolError("`status` is one of: "
                        + TicketBook.Status.allCases.map(\.rawValue).joined(separator: ", ") + ".")
                }
                status = value
            }
            let request = TicketBook.Request(
                action: .reply, agent: try arguments.string("agent"), module: try arguments.string("module"),
                id: try arguments.recordID("id"), text: try arguments.optionalString("text"), status: status,
                revision: arguments["revision"] == nil ? nil : Int(clamping: try arguments.integer("revision")))
            let id = try arguments.recordID("id")
            return try await answer { ticketWrite(try await backend.tickets(request), remark: .id(id)) }
        }
    }

    static func closeTicketTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_ticket_close",
            title: "Close a module's review",
            description: """
                Closes the module's ticket: its review is checked and stands. Refused while a remark is \
                `open`, `answered` or `fixed` and not yet `verified`, naming them, and refused to the agent \
                that took the module into work — another verifier closes it. A module with no remarks is \
                closed with none: checked and found right. A later remark opens it again. Answers with the \
                ticket's state, counts and closing.
                """,
            inputSchema: AgentSchema.object([
                "agent": agentProperty,
                "module": moduleProperty,
                "note": AgentSchema.string("What was checked, in a line.")
            ], required: ["agent", "module"]),
            annotations: .edit
        ) { call in
            let arguments = call.arguments
            let request = TicketBook.Request(action: .close, agent: try arguments.string("agent"),
                                             module: try arguments.string("module"),
                                             note: try arguments.optionalString("note"))
            return try await answer { ticketWrite(try await backend.tickets(request), remark: nil) }
        }
    }

    enum WrittenRemark { case last, id(String) }

    /// What `ghidra_tickets` answers. With a module, its ticket — each remark
    /// in a line unless `verbose`. Without, a page of the list: each ticket in
    /// a row (`ticketRow`) unless `verbose`, so the board stays readable when
    /// it holds many closed tickets with long threads.
    static func ticketsAnswer(_ value: JSONValue, module: Bool, verbose: Bool,
                              arguments: AgentArguments) throws -> JSONValue {
        if module {
            guard !verbose, let lines = try? JSONValue.parse(ticketSummary(value.encoded())) else { return value }
            return lines
        }
        guard let tickets = value.arrayValue else { return value }
        let rows = verbose ? tickets : tickets.map(ticketRow)
        let limit = try arguments.limit(default: 50, maximum: 500)
        let page = try AgentPage(arguments, fingerprint: AgentPage.fingerprint([
            String(decoding: value.encoded(), as: UTF8.self), try arguments.optionalString("state"), try arguments.optionalString("author"), verbose
        ]), changed: "The board changed since that page, or the question did; ask again without `after`.")
        var envelope: [String: JSONValue] = ["total": .int(Int64(rows.count))]
        if !verbose {
            envelope["read"] = "ghidra_tickets with a module reads its remarks; verbose: true gives the tickets whole"
        }
        return try page.answer(envelope, key: "tickets", items: Array(rows.dropFirst(page.first).prefix(limit)),
                               total: rows.count, bound: arguments.answerBound)
    }

    /// One ticket of the list: who and where it stands, without its remarks.
    static func ticketRow(_ ticket: JSONValue) -> JSONValue {
        guard let object = ticket.objectValue else { return ticket }
        var row: [String: JSONValue] = [:]
        for key in ["module", "name", "state", "reviewer", "open_remarks"] where object[key] != nil {
            row[key] = object[key]
        }
        row["remarks"] = .int(Int64(object["remarks"]?.arrayValue?.count ?? 0))
        if let closed = object["closed"]?.objectValue {
            row["closed"] = .object(closed.filter { ["at", "by", "note", "forced"].contains($0.key) })
        }
        return .object(row)
    }

    /// What `ghidra_tickets` with `module` answers by default: the ticket's
    /// state and counts and every remark in a line — its text cut at 200
    /// characters and its thread counted, not sent. `verbose` is the ticket
    /// whole.
    static func ticketSummary(_ data: Data) -> Data {
        guard var ticket = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let remarks = ticket["remarks"] as? [[String: Any]] else { return data }
        ticket["remarks"] = remarks.map { remark -> [String: Any] in
            var line: [String: Any] = [:]
            for key in ["id", "severity", "status", "author", "function", "address", "revision"]
            where remark[key] != nil {
                line[key] = remark[key]
            }
            let text = remark["text"] as? String ?? ""
            line["text"] = text.count > 200 ? String(text.prefix(199)) + "…" : text
            line["replies"] = (remark["thread"] as? [Any])?.count ?? 0
            return line
        }
        ticket["read"] = "ghidra_tickets with this module and verbose: true gives the full texts and the threads"
        return (try? JSONSerialization.data(withJSONObject: ticket, options: [.sortedKeys])) ?? data
    }

    /// What a write on the board answers: the ticket's state and counts and
    /// the remark the call wrote or moved — not every remark's text, which a
    /// run of remarks would send again and again. The ticket itself is
    /// `ghidra_tickets` with `module`.
    static func ticketWrite(_ data: Data, remark which: WrittenRemark?) -> Data {
        guard let ticket = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return data }
        let remarks = ticket["remarks"] as? [[String: Any]] ?? []
        var answer: [String: Any] = ["remarks": remarks.count]
        for key in ["module", "name", "reviewer", "state", "open_remarks", "closed"] where ticket[key] != nil {
            answer[key] = ticket[key]
        }
        let remark: [String: Any]?
        switch which {
        case .last?: remark = remarks.last
        case .id(let id)?: remark = remarks.first { ($0["id"] as? String) == id }
        case nil: remark = nil
        }
        if var remark {
            let thread = remark.removeValue(forKey: "thread") as? [[String: Any]] ?? []
            if let text = remark["text"] as? String, text.count > 240 { remark["text"] = String(text.prefix(239)) + "…" }
            remark["replies"] = thread.count
            if let last = thread.last { remark["last_reply"] = last }
            answer["remark"] = remark
        }
        answer["read"] = "ghidra_tickets with this module and verbose: true reads the whole ticket"
        return (try? JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])) ?? data
    }

    /// What `ghidra_create` and `ghidra_take` add of the module's ticket: its
    /// state and the remarks still to be dealt with, each in a line. Nothing
    /// when the module has no ticket or the backend keeps no board.
    static func reviewSummary(_ data: Data) -> [String: Any]? {
        guard let ticket = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let state = ticket["state"] as? String, state != "none" else { return nil }
        var summary: [String: Any] = ["state": state, "open_remarks": ticket["open_remarks"] ?? 0]
        let remarks = (ticket["remarks"] as? [[String: Any]] ?? []).filter {
            ["open", "answered", "fixed"].contains($0["status"] as? String ?? "")
        }
        if !remarks.isEmpty {
            summary["remarks"] = remarks.prefix(20).map { remark -> [String: Any] in
                var line: [String: Any] = [:]
                for key in ["id", "severity", "status", "author", "function", "address"] where remark[key] != nil {
                    line[key] = remark[key]
                }
                let text = remark["text"] as? String ?? ""
                line["text"] = text.count > 240 ? String(text.prefix(239)) + "…" : text
                return line
            }
            summary["read"] = "ghidra_tickets with this module and verbose: true reads the threads"
        }
        return summary
    }
}
