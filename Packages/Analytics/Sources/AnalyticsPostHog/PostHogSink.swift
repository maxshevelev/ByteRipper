import Foundation
import Analytics
import PostHog

/// Sends events to PostHog through its SDK.
///
/// Set up at launch unless the user switched statistics off; switched off, the
/// SDK is never started, so it neither writes an identifier to disk nor
/// touches the network. What it sends:
/// - no person profile (`personProfiles = .never`): events carry an anonymous
///   installation id and nothing that could be joined to a person;
/// - the country, from the address the request came from (GeoIP); the
///   address itself is dropped if the PostHog project discards client IPs;
/// - the SDK's own app events (installed, updated, opened, backgrounded), with
///   the app's and the system's version;
/// - a crash, as an `$exception` event on the next launch, with no path and
///   no quoted name in it (`redactingPaths`).
/// What it asks: the project's configuration (`/config`) once a launch, which
/// says whether crashes are wanted. Never feature flags (`/flags`): the app has
/// none, and that request would carry the installation id.
///
/// No screen views, no autocapture, no swizzling: the app reports what it
/// does through `AnalyticsEvent`, and only that.
@MainActor
public final class PostHogSink: AnalyticsSink {
    private let projectToken: String
    private let host: String
    private var isSetUp = false

    /// `host` is the project's ingestion host: `https://eu.i.posthog.com` or
    /// `https://us.i.posthog.com`.
    public init(projectToken: String, host: String) {
        self.projectToken = projectToken
        self.host = host
    }

    public func start(superProperties: [String: AnalyticsValue]) {
        let sdk = PostHogSDK.shared
        if !isSetUp {
            let config = PostHogConfig(projectToken: projectToken, host: host)
            config.personProfiles = .never
            config.captureScreenViews = false
            config.enableSwizzling = false
            config.capturePushNotificationOpened = false
            config.captureApplicationLifecycleEvents = true
            config.setDefaultPersonProperties = false
            config.disableGeoIp = false
            config.errorTrackingConfig.autoCapture = true
            config.preloadFeatureFlags = false
            config.setBeforeSend { event in
                if event.event == "$exception" {
                    event.properties = Self.redactingPaths(event.properties)
                } else {
                    event.properties = Self.launchProperties(event.properties, of: event.event,
                                                             with: superProperties)
                }
                return event
            }
            sdk.setup(config)
            isSetUp = true
        }
        // A switch-off at an earlier launch is persisted by the SDK too, and
        // would win over switching back on since.
        sdk.optIn()
        sdk.register(superProperties.mapValues(\.object))
    }

    public func stop() {
        guard isSetUp else { return }
        let sdk = PostHogSDK.shared
        // Not `reset`: it asks for feature flags under a fresh id at once —
        // a request, and an identifier, at the moment the user said no.
        // Opted out, nothing more is queued; the SDK's folder — the
        // installation id, the events not sent yet — goes before `close`
        // would send them; `close` then drops the id it holds in memory.
        sdk.optOut()
        if let folder = Self.storageFolder(projectToken: projectToken) {
            try? FileManager.default.removeItem(at: folder)
        }
        sdk.close()
        isSetUp = false
    }

    /// The properties of an event the SDK sends from inside `setup`, before
    /// anything can be registered: a first launch would report its install
    /// with no language and no edition, and an update with those the launch
    /// before left on disk. Both get this launch's. Any other event keeps its
    /// own — a crash above all, which belongs to an earlier launch.
    nonisolated static func launchProperties(_ properties: [String: Any], of event: String,
                                             with superProperties: [String: AnalyticsValue]) -> [String: Any] {
        guard event == "Application Installed" || event == "Application Updated" else { return properties }
        return properties.merging(superProperties.mapValues(\.object)) { $1 }
    }

    /// Where the SDK keeps its state for this project: Application Support,
    /// the bundle identifier, the project token (`PostHogStorage`).
    private static func storageFolder(projectToken: String) -> URL? {
        guard let bundle = Bundle.main.bundleIdentifier,
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return support.appendingPathComponent(bundle).appendingPathComponent(projectToken)
    }

    /// A crash report's text — an exception's reason, a `fatalError` message,
    /// a binary image's path — may name a dump or the user's home folder.
    /// A binary image keeps only its file's name (`ByteRipper`,
    /// `libswiftCore.dylib`); anywhere else a path, and anything in quotes,
    /// curly or straight, as errors quote a file, is replaced. A name with no
    /// quotes and no path cannot be told from any other word and stays. The stack, the type and the
    /// images' ids stay, so the crash can still be grouped and symbolicated.
    nonisolated static func redactingPaths(_ value: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, item) in value {
            if key == "code_file", let path = item as? String {
                result[key] = (path as NSString).lastPathComponent
            } else {
                result[key] = redactingPaths(in: item)
            }
        }
        return result
    }

    private nonisolated static func redactingPaths(in value: Any) -> Any {
        switch value {
        case let text as String:
            return redactingPaths(text)
        case let dictionary as [String: Any]:
            return redactingPaths(dictionary)
        case let array as [Any]:
            return array.map(redactingPaths(in:))
        default:
            return value
        }
    }

    /// One path segment's character: no slash, no space, no colon, no quote.
    private static let segment = #"[^/\s:'"`“”‘’]"#
    /// A path: `/a/b/c`, `~/a`, `file:///a/b` — one that starts a word, so
    /// `Swift/Array.swift:600`, a source file the runtime names in a
    /// `fatalError`, stays. A folder may have spaces in its name (`USB DISK`,
    /// `Mobile Documents`) since a slash follows it; the last segment may
    /// not, or the sentence after a path would go with it.
    private static let pathPattern =
        #"(?<![\w.~/])(?:file://)?~?(?:/"# + segment + #"+(?:\s"# + segment + #"+)*(?=/))*/"#
        + segment + #"+/?"#

    nonisolated static func redactingPaths(_ text: String) -> String {
        text
            .replacingOccurrences(of: pathPattern, with: "<path>", options: .regularExpression)
            // “bios.bin”, ‘bios.bin’, "bios.bin", 'bios.bin': what is quoted.
            .replacingOccurrences(of: #"“[^”]*”|‘[^’]*’|"[^"]*"|(?<!\w)'[^']*'(?!\w)"#,
                                  with: "“…”", options: .regularExpression)
    }

    public func capture(_ name: String, properties: [String: AnalyticsValue]) {
        PostHogSDK.shared.capture(name, properties: properties.mapValues(\.object))
    }
}
