import XCTest
import Analytics
@testable import AnalyticsPostHog

/// The events the SDK sends while it is being set up carry this launch's
/// language and edition; every other event keeps its own properties.
final class LaunchEventTests: XCTestCase {
    private let current: [String: AnalyticsValue] = ["app_language": .string("de"), "edition": .string("macos")]

    func testAnInstallGetsTheLanguageAndTheEdition() {
        let sent = PostHogSink.launchProperties(["version": "1.0"], of: "Application Installed", with: current)
        XCTAssertEqual(sent as? [String: String], ["version": "1.0", "app_language": "de", "edition": "macos"])
    }

    func testAnUpdateGetsThisLaunchsLanguageNotTheLastOnes() {
        let sent = PostHogSink.launchProperties(["app_language": "en"], of: "Application Updated", with: current)
        XCTAssertEqual(sent as? [String: String], ["app_language": "de", "edition": "macos"])
    }

    func testAnyOtherEventKeepsItsOwn() {
        for event in ["$exception", "Application Opened", "tool_action"] {
            let sent = PostHogSink.launchProperties(["app_language": "en"], of: event, with: current)
            XCTAssertEqual(sent as? [String: String], ["app_language": "en"], event)
        }
    }
}
