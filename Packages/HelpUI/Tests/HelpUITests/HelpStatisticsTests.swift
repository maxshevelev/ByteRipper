import AppKit
import Analytics
import HelpBook
import XCTest
@testable import HelpUI

@MainActor
private final class RecordingSink: AnalyticsSink {
    var captured: [(String, [String: AnalyticsValue])] = []
    func start(superProperties: [String: AnalyticsValue]) {}
    func stop() {}
    func capture(_ name: String, properties: [String: AnalyticsValue]) { captured.append((name, properties)) }
}

/// What the help reports to the usage statistics (`Design/ANALYTICS.md`): the
/// pages the user opens and how, and nothing the window shows by itself.
@MainActor
final class HelpStatisticsTests: XCTestCase {
    private let suite = "HelpStatisticsTests"
    private var sink: RecordingSink!

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suite)
        sink = RecordingSink()
        Analytics.configure(sink: sink, defaults: UserDefaults(suiteName: suite)!, superProperties: [:])
    }

    override func tearDown() {
        HelpPresenter.reset()
        Analytics.configure(sink: nil, defaults: UserDefaults(suiteName: suite)!, superProperties: [:])
        UserDefaults().removePersistentDomain(forName: suite)
        sink = nil
        super.tearDown()
    }

    private var pages: [[String: AnalyticsValue]] {
        sink.captured.filter { $0.0 == "help_page_viewed" }.map(\.1)
    }

    func testAQuestionMarkCountsItsPageAsReachedByAButton() {
        HelpButton.inline(for: .topic(.colors)).performClick(nil)
        XCTAssertEqual(pages, [["page": .string("colors"), "via": .string("button")]])
    }

    func testTheOverviewTheWindowOpensOnIsNotCounted() {
        let controller = HelpWindowController()
        defer { controller.close() }
        XCTAssertEqual(controller.shownLink, .topic(.overview))
        XCTAssertTrue(sink.captured.isEmpty)
    }

    func testATermPageAndBackAreCountedWithTheirRoutes() {
        let controller = HelpWindowController()
        defer { controller.close() }
        controller.show(.term(HelpTermID("fpt")), via: .link)
        controller.goBack()
        XCTAssertEqual(pages, [["page": .string("term.fpt"), "via": .string("link")],
                               ["page": .string("overview"), "via": .string("history")]])
    }

    /// Showing a page selects its row in the contents; that selection is the
    /// window's, not the user's, and is not a second page view.
    func testAPageOpenedByAButtonCountsOnceThoughItsRowIsSelected() {
        let controller = HelpWindowController()
        defer { controller.close() }
        controller.reveal(.topic(.colors), via: .button)
        XCTAssertEqual(pages, [["page": .string("colors"), "via": .string("button")]])
    }

    func testARowChosenInTheContentsOrTheSearchSaysWhich() {
        let controller = HelpWindowController()
        defer { controller.close() }
        controller.chooseInContents(.topic(.colors))
        controller.search("checksum")
        let hit = HelpLink.topic(.recipeChecksums)
        XCTAssertTrue(controller.listedTitles.contains(Help.shared.topic(.recipeChecksums)!.title))
        controller.chooseInContents(hit)
        XCTAssertEqual(pages, [["page": .string("colors"), "via": .string("contents")],
                               ["page": .string("recipe-checksums"), "via": .string("search")]])
    }

    func testATermPopoverCountsItsTerm() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.close() }
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 20, y: 20, width: 20, height: 20))
        window.contentView?.addSubview(anchor)
        window.orderFront(nil)
        let popover = try XCTUnwrap(HelpTermPopover.show(HelpTermID("fpt"), from: anchor))
        defer { popover.close() }
        XCTAssertEqual(sink.captured.filter { $0.0 == "help_term_viewed" }.map(\.1), [["term": .string("fpt")]])
    }

    func testATermTheBookDoesNotHaveIsNotCounted() {
        let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        XCTAssertNil(HelpTermPopover.show(HelpTermID("no-such-term"), from: anchor))
        XCTAssertTrue(sink.captured.isEmpty)
    }
}
