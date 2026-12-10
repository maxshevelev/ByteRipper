import Foundation

/// The user's answer to "send anonymous usage statistics?".
public enum AnalyticsConsent: String, Sendable {
    /// Not asked yet: nothing is sent, and the app asks once.
    case undecided
    case granted
    case declined
}

/// Where events go: PostHog in the app (`PostHogSink`), a list in the tests.
@MainActor
public protocol AnalyticsSink: AnyObject {
    /// Sending may begin — the user agreed.
    func start(superProperties: [String: AnalyticsValue])
    /// Sending stops, and what identifies this installation is forgotten.
    func stop()
    func capture(_ name: String, properties: [String: AnalyticsValue])
}

/// The one gate every event passes: nothing reaches the sink unless the user
/// agreed, the event is well formed, and it is not a key held down.
///
/// The answer is kept in the given defaults under `consentKey`, so the
/// Settings checkbox and the question at first launch read and write one value.
@MainActor
public final class Analytics {
    public static let consentKey = "UsageStatisticsConsent"

    /// The instance the app reports through; a no-op until `configure`.
    public private(set) static var shared = Analytics(sink: nil, defaults: .standard)

    /// Configures the shared instance. Called once at launch; `sink` is nil
    /// when the build carries no project token, and then nothing is sent and
    /// the question is never asked.
    public static func configure(sink: AnalyticsSink?, defaults: UserDefaults,
                                 superProperties: [String: AnalyticsValue]) {
        shared = Analytics(sink: sink, defaults: defaults)
        shared.superProperties = superProperties
        if shared.consent == .granted { sink?.start(superProperties: superProperties) }
    }

    private let sink: AnalyticsSink?
    private let defaults: UserDefaults
    private var superProperties: [String: AnalyticsValue] = [:]
    /// The clock, for the tests of the repeat rule.
    var now: () -> Date = Date.init
    private var lastCommand: (id: String, at: Date)?

    /// A command given again within this time is a key held down or tapped in
    /// a run — ⌘G through the matches, ⌘Z through the history — and counts once.
    static let repeatInterval: TimeInterval = 2

    public init(sink: AnalyticsSink?, defaults: UserDefaults) {
        self.sink = sink
        self.defaults = defaults
    }

    /// Whether this build can send at all: it carries a project token.
    public var isAvailable: Bool { sink != nil }

    public var consent: AnalyticsConsent {
        defaults.string(forKey: Self.consentKey).flatMap(AnalyticsConsent.init(rawValue:)) ?? .undecided
    }

    /// Records the user's answer and starts or stops sending at once.
    public func setConsent(_ value: AnalyticsConsent) {
        let was = consent
        defaults.set(value.rawValue, forKey: Self.consentKey)
        guard was != value else { return }
        if value == .granted {
            sink?.start(superProperties: superProperties)
        } else if was == .granted {
            sink?.stop()
        }
    }

    public func record(_ event: AnalyticsEvent) {
        guard consent == .granted, let sink, event.isWellFormed else { return }
        if case .commandUsed(let id, _) = event {
            let time = now()
            defer { lastCommand = (id, time) }
            if let last = lastCommand, last.id == id, time.timeIntervalSince(last.at) < Self.repeatInterval {
                return
            }
        }
        sink.capture(event.name, properties: event.properties)
    }
}
