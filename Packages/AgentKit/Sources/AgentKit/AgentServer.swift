import Foundation

/// What a connection serves: who the server is, what it tells a model about
/// itself, the tools, and the bounds on what goes over the wire.
///
/// A value, shared by every connection. A panel that is closed does not take
/// its tools away, it makes them answer that the panel is closed
/// (`Design/AGENT_PLAN.md`). The list changes with what the person's account
/// may use (`Design/SERVER_ACCOUNTS.md` §8): the host then gives each
/// connection another value (`AgentConnection.serve`), which tells its client.
/// The relay in front of a server that is away does so too (`RelayStandIn`).
public struct AgentServer: Sendable {
    public let info: AgentServerInfo
    /// Guidance for the model on how to use the tools together; sent in
    /// `initialize` and `server/discover`.
    public let instructions: String?
    public let tools: [AgentTool]
    /// Prompts and resources, when the server offers any; nil declares
    /// neither capability.
    public let content: AgentContent?
    public let limits: Limits
    /// Why the tool of that name is not here, for one the host left out; nil
    /// for a name it does not know either.
    let leftOut: @Sendable (String) -> String?

    private let toolsByName: [String: AgentTool]

    public init(info: AgentServerInfo, instructions: String? = nil, tools: [AgentTool],
                content: AgentContent? = nil, limits: Limits = Limits(),
                leftOut: @escaping @Sendable (String) -> String? = { _ in nil }) {
        self.leftOut = leftOut
        self.info = info
        self.instructions = instructions
        self.tools = tools
        self.content = content
        self.limits = limits
        // Two tools with one name is a mistake in the code that built the
        // list; the first one wins and the second is never reachable, which a
        // test of the list will show.
        self.toolsByName = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func tool(named name: String) -> AgentTool? { toolsByName[name] }

    /// How much may cross in one message.
    public struct Limits: Equatable, Sendable {
        /// The longest line read from a client. A request is a few hundred
        /// bytes; this is room for a large write and no more.
        public var maxLineBytes: Int
        /// The longest answer a tool may give. Every byte of it lands in a
        /// model's context, and one answer that fills the context costs more
        /// than the server saves — so an answer over this is not sent, and the
        /// model is told to ask for less.
        public var maxAnswerBytes: Int

        public init(maxLineBytes: Int = 4 << 20, maxAnswerBytes: Int = 24 << 10) {
            self.maxLineBytes = maxLineBytes
            self.maxAnswerBytes = maxAnswerBytes
        }
    }
}

/// One call, as the Agent window's log shows it.
public struct AgentCallRecord: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case answered
        /// The tool said why it could not answer; the message went to the
        /// model.
        case toolError(String)
        /// The answer was over `Limits.maxAnswerBytes` and was not sent.
        case overBound
        /// The client withdrew the request; nothing was sent.
        case cancelled
        /// The tool is still working on it: the record a call is given when
        /// it starts, which its finished record replaces (same `id`).
        case running
    }

    /// Which call this is, so a list that drops its oldest rows can still
    /// find the one a reader selected — and so a call's finished record can
    /// take the place of the one it was given when it started.
    public let id: UUID
    /// When the call came in, by this Mac's clock.
    public let started: Date
    /// The client's own name for itself, when it gave one.
    public let client: String?
    /// Which connection the call came on, as the host tags it, so calls from
    /// two clients of the same name are told apart.
    public let connection: AgentConnectionTag?
    public let tool: String
    public let arguments: JSONValue
    public let duration: Duration
    /// When the call ended, by this Mac's clock.
    public let finished: Date
    /// The size of the answer as the tool produced it, sent or not.
    public let answerBytes: Int
    public let outcome: Outcome

    public init(id: UUID = UUID(), client: String?, connection: AgentConnectionTag? = nil, tool: String, arguments: JSONValue,
                started: Date? = nil, duration: Duration, finished: Date,
                answerBytes: Int, outcome: Outcome) {
        self.id = id
        self.client = client
        self.connection = connection
        self.tool = tool
        self.arguments = arguments
        self.started = started ?? finished
        self.duration = duration
        self.finished = finished
        self.answerBytes = answerBytes
        self.outcome = outcome
    }

    /// Whether the tool is still working on the call.
    public var isRunning: Bool { outcome == .running }
}

/// A connection as the host's log names it: its number since the host
/// started, and what is behind it — the client process and its id.
public struct AgentConnectionTag: Equatable, Sendable {
    public let number: Int
    public let about: String?

    public init(number: Int, about: String?) {
        self.number = number
        self.about = about
    }
}
