import Foundation

/// Where events go: an analytics service — the app plugs one in at launch
/// (`AnalyticsPostHog`'s `PostHogSink` today) — or a list in the tests. The
/// rest of the app and the tool-modules never see which: they record
/// `AnalyticsEvent`s, and changing the service is a new sink.
@MainActor
public protocol AnalyticsSink: AnyObject {
    /// Sending may begin.
    func start(superProperties: [String: AnalyticsValue])
    /// Sending stops, and what identifies this installation is forgotten.
    func stop()
    func capture(_ name: String, properties: [String: AnalyticsValue])
}

/// The one gate every event passes: nothing reaches the sink while the user
/// has switched statistics off, an event that is not well formed is dropped,
/// and a key held down counts once.
///
/// On unless switched off: the switch is kept in the given defaults under
/// `enabledKey`, and only an explicit `false` there stops sending.
@MainActor
public final class Analytics {
    public static let enabledKey = "SendsUsageStatistics"

    /// The instance the app reports through; a no-op until `configure`.
    public private(set) static var shared = Analytics(sink: nil, defaults: .standard)

    /// Configures the shared instance. Called once at launch; `sink` is nil
    /// when the build carries no project token or runs the tests, and then
    /// nothing is sent.
    public static func configure(sink: AnalyticsSink?, defaults: UserDefaults,
                                 superProperties: [String: AnalyticsValue]) {
        shared = Analytics(sink: sink, defaults: defaults)
        shared.superProperties = superProperties
        if shared.isEnabled { sink?.start(superProperties: superProperties) }
    }

    private let sink: AnalyticsSink?
    private let defaults: UserDefaults
    private var superProperties: [String: AnalyticsValue] = [:]
    /// The clock, for the tests of the repeat rule.
    var now: () -> Date = Date.init
    /// When each event that folds its repeats last counted.
    private var lastCounted: [String: Date] = [:]
    /// Agent tool calls since the last summary, by tool and client.
    private var agentCalls: [AgentCallKey: Int] = [:]

    private struct AgentCallKey: Hashable {
        let tool: String
        let client: AnalyticsEvent.AgentClient
    }
    private var unrecordedDepth = 0

    /// A command given again within this time is a key held down or tapped in
    /// a run — ⌘G through the matches, ⌘Z through the history — and counts once.
    static let repeatInterval: TimeInterval = 2

    public init(sink: AnalyticsSink?, defaults: UserDefaults) {
        self.sink = sink
        self.defaults = defaults
    }

    /// Whether statistics are sent: true unless the user switched them off.
    public var isEnabled: Bool {
        defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    /// Records the Settings switch and starts or stops sending at once.
    public func setEnabled(_ value: Bool) {
        let was = isEnabled
        defaults.set(value, forKey: Self.enabledKey)
        guard was != value else { return }
        if value {
            sink?.start(superProperties: superProperties)
        } else {
            agentCalls = [:]
            sink?.stop()
        }
    }

    public func record(_ event: AnalyticsEvent) {
        guard unrecordedDepth == 0, isEnabled, let sink, event.isWellFormed else { return }
        if let key = event.foldKey {
            let time = now()
            defer { lastCounted[key] = time }
            if let last = lastCounted[key], time.timeIntervalSince(last) < Self.repeatInterval {
                return
            }
        }
        sink.capture(event.name, properties: event.properties)
    }

    /// One call of an agent's tool, counted for the next summary
    /// (`sendAgentCalls`). Only the tool's name and the client's kind are kept.
    public func countAgentCall(tool: String, client: AnalyticsEvent.AgentClient) {
        guard isEnabled, sink != nil, AnalyticsEvent.isIdentifier(tool) else { return }
        agentCalls[AgentCallKey(tool: tool, client: client), default: 0] += 1
    }

    /// Whether any agent call is waiting for a summary.
    public var hasAgentCalls: Bool { !agentCalls.isEmpty }

    /// The agent's calls since the last summary, one `mcp_tool_calls` per tool
    /// and client, and the count starts again. Nothing when there were none.
    public func sendAgentCalls() {
        let calls = agentCalls
        agentCalls = [:]
        for (key, count) in calls.sorted(by: { ($0.key.tool, $0.key.client.rawValue) < ($1.key.tool, $1.key.client.rawValue) }) {
            record(.mcpToolCalls(tool: key.tool, calls: count, client: key.client))
        }
    }

    /// Runs `body` with nothing recorded: what it does is not the user's
    /// doing — an agent opening a file goes through the same code as Open.
    /// Only what `body` does before it returns; a continuation it leaves
    /// behind (a Save As it waits on) is recorded as usual.
    public func withoutRecording<T>(_ body: () throws -> T) rethrows -> T {
        unrecordedDepth += 1
        defer { unrecordedDepth -= 1 }
        return try body()
    }
}

public extension Analytics {
    /// A `tool_action`, as a tool-module reports one of its controls:
    /// `Analytics.shared.record(tool: Self.identifier, "node_search")`.
    func record(tool: String, _ action: String, option: String? = nil, on: Bool? = nil) {
        record(.toolAction(tool: tool, action: action, option: option, on: on))
    }
}
