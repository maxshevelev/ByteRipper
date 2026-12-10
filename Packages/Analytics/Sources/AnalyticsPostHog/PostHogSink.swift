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
/// - a crash, as an `$exception` event on the next launch.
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
        // Forget the installation id first: `reset` also clears the SDK's own
        // opt-out flag, which `optOut` then sets again.
        sdk.reset()
        sdk.optOut()
    }

    public func capture(_ name: String, properties: [String: AnalyticsValue]) {
        PostHogSDK.shared.capture(name, properties: properties.mapValues(\.object))
    }
}
