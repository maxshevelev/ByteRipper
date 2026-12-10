import Analytics
import AppKit
import XCTest
@testable import ByteRipper

/// The app's side of the usage statistics (`Design/ANALYTICS.md`): the
/// Settings switch and the menu commands. The gate itself is tested in
/// `Packages/Analytics`.
@MainActor
final class UsageStatisticsTests: XCTestCase {
    private final class RecordingSink: AnalyticsSink {
        var started = 0
        var stopped = 0
        var captured: [(String, [String: AnalyticsValue])] = []
        func start(superProperties: [String: AnalyticsValue]) { started += 1 }
        func stop() { stopped += 1 }
        func capture(_ name: String, properties: [String: AnalyticsValue]) { captured.append((name, properties)) }
    }

    private var sink: RecordingSink!

    override func setUp() {
        super.setUp()
        AppDefaults.store.removeObject(forKey: Analytics.enabledKey)
        sink = RecordingSink()
        Analytics.configure(sink: sink, defaults: AppDefaults.store, superProperties: [:])
    }

    override func tearDown() {
        AppDefaults.store.removeObject(forKey: Analytics.enabledKey)
        Analytics.configure(sink: nil, defaults: AppDefaults.store, superProperties: [:])
        sink = nil
        super.tearDown()
    }

    func testTheGeneralTabSwitchesStatisticsOnAndOff() {
        let general = GeneralSettingsViewController()
        _ = general.view
        let checkbox = general.statistics.checkboxForTesting
        XCTAssertEqual(checkbox.state, .on, "on until the user switches it off")
        XCTAssertEqual(sink.started, 1, "started at configure")

        checkbox.performClick(nil)
        XCTAssertFalse(Analytics.shared.isEnabled)
        XCTAssertEqual(sink.stopped, 1)

        checkbox.performClick(nil)
        XCTAssertTrue(Analytics.shared.isEnabled)
        XCTAssertEqual(sink.started, 2)
    }

    func testAMenuCommandIsCountedByItsIdentifierOnly() {
        let menu = NSMenu()
        let command = menu.addItem(withTitle: "Find…", action: nil, keyEquivalent: "")
        command.identifier = NSUserInterfaceItemIdentifier("menu.edit.find")
        let recentFile = menu.addItem(withTitle: "board-dump.bin", action: nil, keyEquivalent: "")

        for item in [command, recentFile] {
            NotificationCenter.default.post(name: NSMenu.didSendActionNotification, object: menu,
                                            userInfo: ["MenuItem": item])
        }

        XCTAssertEqual(sink.captured.map(\.0), ["command_used"])
        XCTAssertEqual(sink.captured.first?.1["command"], .string("menu.edit.find"))
    }

    func testNothingIsCountedWhenSwitchedOff() {
        Analytics.shared.setEnabled(false)
        let menu = NSMenu()
        let command = menu.addItem(withTitle: "Find…", action: nil, keyEquivalent: "")
        command.identifier = NSUserInterfaceItemIdentifier("menu.edit.find")
        NotificationCenter.default.post(name: NSMenu.didSendActionNotification, object: menu,
                                        userInfo: ["MenuItem": command])
        XCTAssertTrue(sink.captured.isEmpty)
    }
}
