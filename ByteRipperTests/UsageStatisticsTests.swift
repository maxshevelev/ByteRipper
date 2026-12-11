import Analytics
import AppKit
import KeyBindings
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

    func testAMenuCommandIsCountedByItsIdentifierOnly() throws {
        // A command counts only from the menu bar: the items go into a menu
        // hung in it for the test, and come out again.
        let bar = try XCTUnwrap(NSApp.mainMenu)
        let menu = NSMenu(title: "Test")
        let holder = bar.addItem(withTitle: "Test", action: nil, keyEquivalent: "")
        holder.submenu = menu
        defer { bar.removeItem(holder) }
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

    func testAToolsRowOfTheToolbarPullDownIsAToolNotACommand() throws {
        let bar = try XCTUnwrap(NSApp.mainMenu)
        let toolsInBar = try XCTUnwrap(bar.items.compactMap(\.submenu)
            .first { $0.items.contains { ($0.identifier?.rawValue ?? "").hasPrefix("menu.tools.") } })
        let barItem = try XCTUnwrap(toolsInBar.items.first { $0.identifier?.rawValue == MenuCommandID.noTool })
        XCTAssertTrue(UsageStatistics.isInMenuBar(barItem))
        XCTAssertEqual(UsageStatistics.toolRoute(of: barItem), .menu)

        // The toolbar's pull-down: the same rows, built by the same function,
        // in a menu of its own.
        let pullDown = MainMenu.makeToolsMenu(appliesShortcuts: false)
        let pulled = try XCTUnwrap(pullDown.items.first { $0.identifier?.rawValue == MenuCommandID.noTool })
        XCTAssertFalse(UsageStatistics.isInMenuBar(pulled))
        XCTAssertEqual(UsageStatistics.toolRoute(of: pulled), .toolbar)
        NotificationCenter.default.post(name: NSMenu.didSendActionNotification, object: pullDown,
                                        userInfo: ["MenuItem": pulled])
        XCTAssertTrue(sink.captured.isEmpty, "counted as tool_opened from the toolbar, not as a command")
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

    /// A toolbar button whose action is a menu bar command's counts as that
    /// command, from the toolbar — clicked here the way AppKit draws it.
    func testAToolbarButtonCountsAsItsCommandFromTheToolbar() throws {
        XCTAssertTrue(NSApp is ByteRipperApplication)
        let wc = MainWindowController()
        wc.showWindow(nil)
        let window = try XCTUnwrap(wc.window)
        defer {
            window.close()
            NotesWindowController.discardForTesting()
        }
        _ = pumpUntil(2) { (window.toolbar?.items.count ?? 0) >= 10 }
        window.layoutIfNeeded()
        window.toolbar?.validateVisibleItems()
        func find(_ view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.action == #selector(MainViewController.showNotesWindow(_:)) {
                return button
            }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        let frame = try XCTUnwrap(window.contentView?.superview)
        let button = try XCTUnwrap(find(frame), "the Annotations button is drawn")
        button.performClick(nil)
        let commands = sink.captured.filter { $0.0 == "command_used" }.map(\.1)
        XCTAssertEqual(commands, [["command": .string(MenuCommandID.notes), "via": .string("toolbar")]])
        XCTAssertTrue(sink.captured.contains { $0.0 == "note_action" && $0.1["action"] == .string("window_opened") })
    }

    func testAToolbarActionIsNamedByTheMenuBarsCommand() {
        XCTAssertEqual(UsageStatistics.commandID(for: #selector(MainViewController.navigateBack)), MenuCommandID.back)
        XCTAssertNil(UsageStatistics.commandID(for: #selector(NSObject.description)))
    }
}
