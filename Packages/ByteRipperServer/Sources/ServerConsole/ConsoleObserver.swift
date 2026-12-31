import AgentKit
import Foundation

/// What an account without `console.manage` is given of the console's answers
/// (`Design/SERVER_ACCOUNTS.md` §9): who works on what, which calls run, how
/// long and whether they failed — not what was in them, where a client
/// connects from, or where the server keeps its files. Left out of the answer,
/// not hidden on the page.
enum ConsoleObserver {
    /// What of a call and of a request goes out, by name: a field added later
    /// stays with the administrator until it is put here.
    private static let callFields: Set<String> = ["id", "tool", "started", "finished", "running", "outcome", "duration_ms",
                                                  "answer_bytes"]
    private static let requestFields: Set<String> = ["id", "method", "path", "started", "finished", "running", "duration_ms",
                                                     "status"]

    /// `/admin/api/activity`.
    static func activity(_ answer: JSONValue) -> JSONValue {
        guard var members = answer.objectValue else { return .null }
        members["mcp"] = rows(members["mcp"]) { row in
            row["log"] = rows(row["log"]) { call in call = call.filter { callFields.contains($0.key) } }
        }
        members["rest"] = rows(members["rest"]) { row in
            row["last"] = row["last"]?.stringValue.map { .string(route($0)) }
            row["log"] = rows(row["log"]) { request in
                request = request.filter { requestFields.contains($0.key) }
                request["path"] = request["path"]?.stringValue.map { .string(route($0)) }
            }
        }
        return .object(members)
    }

    /// `/admin/api/events`: a `reason` is kept only for the kinds whose reason
    /// is a word of the server's own, a document's file or a limit's number, so that a kind added
    /// later says nothing here until it is named.
    static func events(_ answer: Data) -> Data {
        guard case .object(var members)? = try? JSONValue.parse(answer) else {
            return Data(#"{"events":[],"last":0}"#.utf8)
        }
        members["events"] = rows(members["events"]) { event in
            guard !["lease_release", "document_add", "document_delete", "resources", "entrance_limit", "entrance_switch", "entrance_token"].contains(event["kind"]?.stringValue) else { return }
            event["reason"] = nil
        }
        return JSONValue.object(members).encoded()
    }

    /// `/admin/api/status`.
    static func status(_ answer: JSONValue) -> JSONValue {
        guard var members = answer.objectValue else { return .null }
        for name in ["store", "socket", "tokens_file"] { members[name] = nil }
        // `12.1.2 at /opt/ghidra`, or why there is none, which names a folder too.
        if let ghidra = members["ghidra"]?.stringValue {
            let version = ghidra.components(separatedBy: " at ")[0]
            members["ghidra"] = .string(version.contains("/") ? "see the server's log" : version)
        }
        return .object(members)
    }

    /// A request's path without what it asked for: no query, no function or
    /// address an owner's call names in the path itself (`function/extend` is a
    /// call of its own), and no name of a store's reference.
    static func route(_ path: String) -> String {
        var asked = false, named = false
        return path.prefix { $0 != "?" }.split(separator: "/", omittingEmptySubsequences: false).map { part in
            defer {
                asked = ["function", "disassembly"].contains(part)
                named = named || part == "refs"
            }
            return named ? ":name" : asked && part != "extend" ? ":at" : String(part)
        }.joined(separator: "/")
    }

    private static func rows(_ list: JSONValue?, _ change: (inout [String: JSONValue]) -> Void) -> JSONValue? {
        guard let rows = list?.arrayValue else { return list }
        return .array(rows.map { row in
            guard var members = row.objectValue else { return row }
            change(&members)
            return .object(members)
        })
    }
}
