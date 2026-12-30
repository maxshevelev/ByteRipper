import AgentKit
import CodeAnalysis
import Foundation

/// Which of the tools that show code an agent is given through the app
/// (`Design/SERVER_ACCOUNTS.md` §8, "What an agent sees through the app"). The
/// list is a convenience: the server checks every call that reaches it.
public enum AgentAccess: Equatable, Sendable {
    /// No server named: the analyses kept on this Mac.
    case local
    /// A server that has never said what the account may use.
    case unknown
    /// The server's word.
    case told(ServedStoreProtocol.AgentTools)
    /// A server from before it said so: everything, as then.
    case earlier

    /// What a server's `hello` says; nil from an earlier one.
    public init(word: String?) {
        self = word.map { .told(.init(word: $0)) } ?? .earlier
    }

    /// The tools of the code, by the form of the name, so that a new one is left
    /// out until `given` holds it. Any other tool is the app's own and is
    /// always listed.
    static func isOfCode(_ name: String) -> Bool {
        name.hasPrefix("ghidra_") || name.hasPrefix("code_") || name.hasPrefix("description_")
            || name.hasSuffix("_registry")
    }

    static let registries: Set<String> = ["library_registry", "guid_registry", "register_registry"]

    /// The tools of the code that are given; nil for all. Named one by one: a
    /// new tool is a reader's only when it is put here.
    var given: Set<String>? {
        switch self {
        case .earlier, .told(.review): return nil
        case .told(.reading):
            return Self.registries.union(["code_query", "code_modules", "code_catalog",
                                          "ghidra_report_issue", "ghidra_issues", "ghidra_issue_confirm"])
        case .told(.none): return Self.registries.union(["code_modules", "code_catalog"])
        case .unknown: return Self.registries.union(["code_modules"])
        case .local: return Self.registries.union(["code_query", "code_modules"])
        }
    }

    /// Whether the review kit is offered: it describes a review's tools.
    public var offersKit: Bool { self == .earlier || self == .told(.review) }

    /// `tools` as this access lists them: those left out gone, and the words of
    /// the others without their names.
    public func tools(of tools: [AgentTool]) -> [AgentTool] {
        guard let given else { return tools }
        return tools.filter { !Self.isOfCode($0.name) || given.contains($0.name) }.map { tool in
            var properties = tool.inputSchema["properties"]?.objectValue ?? [:]
            var description = tool.description
            if tool.name == "library_registry", !given.contains("code_query") {
                // An entry's code and comments are what the level does not give.
                properties["part"] = nil
                properties["verbose"] = nil
                properties["body"] = nil
                description = Self.replacing(Self.libraryParts, in: description)
            }
            description = Self.replacing(Self.wordsOfReview, in: description)
            if !given.contains("code_query") { description = Self.replacing(Self.wordsOfReading, in: description) }
            properties = properties.mapValues { property in
                guard case .object(var members) = property, let text = members["description"]?.stringValue else { return property }
                members["description"] = .string(Self.replacing(Self.wordsOfReview, in: text))
                return .object(members)
            }
            guard case .object(var schema) = tool.inputSchema else { return tool }
            schema["properties"] = .object(properties)
            // A call is held to the schema: what is gone from it is refused.
            return AgentTool(name: tool.name, title: tool.title, description: description,
                             inputSchema: .object(schema), annotations: tool.annotations, run: tool.run)
        }
    }

    /// Why the tool is not listed, in the same words whether it ever was; nil
    /// for a tool that is given and for a name no tool has.
    public func refusal(of name: String, among all: Set<String>) -> String? {
        guard let given, all.contains(name), Self.isOfCode(name), !given.contains(name) else { return nil }
        switch self {
        case .told(.reading):
            return "\(name) is not available: the account on the analysis server lets an agent read published analyses "
                + "and change none (level `analyse`). The server's administrator gives the level `review`."
        case .told(.none):
            return "\(name) is not available: the account on the analysis server gives an agent no code (level `read`). "
                + "The server's administrator gives another level."
        case .unknown:
            return "\(name) is not available: the analysis server has not been reached yet, so what the account may use is not known."
        case .local:
            return "\(name) is not available: no analysis server is named in Settings ▸ Code Analysis."
        case .earlier, .told(.review):
            return nil
        }
    }

    // MARK: - Words

    private static func replacing(_ words: [(String, String)], in text: String) -> String {
        words.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// Phrases that name a review's tools, and what stands there without them.
    private static let wordsOfReview: [(String, String)] = [
        (" — the `ghidra_*` tools read that program, `code_query` reads the stored analysis — and,", ", whose writes are not in this answer — and,"),
        (": publish to bring them across", ""),
        (" (`ghidra_describe`'s `origin`)", ""),
        (" (`ghidra_set_interfaces`: `installs`", " (`installs`"),
        (" a GUID it does not hold is added with `ghidra_guid_add` where the server offers it.", " a GUID it does not hold has no agreed name yet."),
        (" A publish takes a review's `ghidra_library_candidate` functions here, and a module then holds a link.", ""),
        ("e.g. \"ghidra_rename_variable\"", "e.g. \"code_query\""),
        (", as `ghidra_modules` lists it", ", as `code_modules` lists it")
    ]

    /// And those that name `code_query`.
    private static let wordsOfReading: [(String, String)] = [
        (" Read one with `code_query`, show it with `open_code`.", " Show one with `open_code`."),
        (", which `code_query` reads", "")
    ]

    private static let libraryParts: [(String, String)] = [
        ("The rest of the review is read apart: `function_parts` says how large each part is, and `part` reads one — "
         + "`c`, the recorded function's C, whole; `comments` (step comments by offset from the entry), `locals` (by storage), "
         + "`constants`, `c_sites`, `instructions`, `c_spans` and `c_fields` paged. `verbose: true` answers the review with "
         + "everything but `instructions`, `c_spans` and `c_fields`. ", "`function_parts` says how large the rest of the review is. ")
    ]
}
