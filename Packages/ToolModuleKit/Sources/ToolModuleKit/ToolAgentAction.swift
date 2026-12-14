import AgentKit

/// Something a tool-module does in its open panel at an agent's asking —
/// choose a node in the tree, say which node the reader chose.
///
/// Declared on the type like a query, so the list an agent sees does not
/// change with what is open; it runs on the **live session** of that module
/// in the tab holding the document. With no session there, the app answers
/// that the panel is not open, and the agent can open it (`open_panel`) or
/// point at the bytes instead.
public struct ToolAgentAction: Sendable {
    public let name: String
    public let title: String
    public let description: String
    public let properties: [String: JSONValue]
    public let required: [String]
    /// Whether the action changes what is on screen, as opposed to reading
    /// what the panel has chosen.
    public let changesView: Bool
    public let run: @MainActor @Sendable (any ToolSession, AgentArguments) async throws -> AgentAnswer

    public init(
        name: String, title: String, description: String,
        properties: [String: JSONValue] = [:], required: [String] = [],
        changesView: Bool,
        run: @escaping @MainActor @Sendable (any ToolSession, AgentArguments) async throws -> AgentAnswer
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.properties = properties
        self.required = required
        self.changesView = changesView
        self.run = run
    }
}

extension ToolModule {
    /// A tool-module that answers no questions is one an agent cannot ask.
    public static var agentQueries: [ToolAgentQuery] { [] }
    /// Nor compare two documents.
    public static var agentComparisons: [ToolAgentComparison] { [] }
    /// Nor change the file.
    public static var agentEdits: [ToolAgentEdit] { [] }
    /// Nor say where a range of the file is.
    public static var agentLocator: ToolAgentLocator? { nil }
    /// Nor act in its panel.
    public static var agentActions: [ToolAgentAction] { [] }
}
