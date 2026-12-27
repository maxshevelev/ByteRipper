import AgentKit
import Foundation

/// The id of a remark, a proposal or a report: eight hex digits. Some clients
/// send a word that reads as a number (`775940e3`, `64897108`) as one
/// (TOOL_CONTRACTS M16).
enum RecordID {
    /// One that begins with a letter, so it never reads as a number.
    static func new() -> String {
        "abcdef".randomElement().map(String.init)! + UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(7)
    }

    /// An id as a call brings it: by itself, or as `id-775940e3`.
    static func read(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.lowercased().hasPrefix("id-") ? String(text.dropFirst(3)).lowercased() : text
    }
}

extension AgentArguments {
    /// The id of a remark, a proposal or a report.
    func recordID(_ name: String) throws -> String {
        guard let id = try optionalRecordID(name) else { return try string(name) }
        return id
    }

    func optionalRecordID(_ name: String) throws -> String? {
        guard let value = self[name] else { return nil }
        guard let text = value.stringValue else {
            throw AgentToolError("Argument `\(name)`: expected a string. An id that reads as a number, as 775940e3 does, is sent "
                + "as one by some clients: write it as `id-775940e3`.")
        }
        return RecordID.read(text)
    }
}
