import ByteRipperCore
import XCTest
@testable import ByteRipper

/// §3.5 closing: the pane's header (×) must work in single-file mode too, and
/// closing the last file must return the window to its launch state (empty
/// mode, find bar dismissed). Previously only the comparison-mode panes wired
/// `onClose`, so the single-file (×) was visible but ignored.
@MainActor
final class CloseFileTests: XCTestCase {
    /// A real controller in a real window with one file open (single-file mode).
    private func makeController(_ bytes: [UInt8]) throws -> (MainViewController, NSWindow, URL) {
        let url = try tempFile(bytes)
        let controller = MainViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        window.layoutIfNeeded()
        return (controller, window, url)
    }

    private func closeButton(in view: NSView) throws -> NSButton {
        try XCTUnwrap(descendants(of: view, NSButton.self).first { $0.toolTip == "Close pane" },
                      "the pane header's ✕ button")
    }

    private func emptyState(_ window: NSWindow) -> [EmptyStateView] {
        descendants(of: window.contentView!, EmptyStateView.self)
    }

    /// Close the pane and delete the temp file. Closing stops the file watcher:
    /// deleting the file first would fire the external-change prompt, and that
    /// `NSAlert.runModal()` would block the test's main thread forever.
    private func cleanup(_ controller: MainViewController, _ url: URL) {
        controller.windowModel.pane1.close()
        try? FileManager.default.removeItem(at: url)
    }

    /// The single-file pane must have a working ✕ that closes the file.
    func testCloseButtonClosesLastFile() throws {
        let (controller, window, url) = try makeController([0x41, 0x42, 0x43])
        defer { cleanup(controller, url) }

        XCTAssertEqual(controller.mode, .singleFile)
        XCTAssertTrue(emptyState(window).isEmpty, "precondition: single-file mode shows no empty state")

        let button = try closeButton(in: window.contentView!)
        button.performClick(nil)

        XCTAssertEqual(controller.mode, .empty, "closing the last file must return to empty mode")
        XCTAssertTrue(emptyState(window).contains { !$0.isHidden },
                      "the empty state must be on screen after closing the last file")
    }

    /// Returning to the launch state must also dismiss the find bar — nothing is
    /// left to search over the empty state.
    func testClosingLastFileDismissesFindBar() throws {
        let (controller, window, url) = try makeController([0x41, 0x42, 0x43])
        defer { cleanup(controller, url) }

        controller.frontSurface.commands.findPattern()
        XCTAssertTrue(descendants(of: window.contentView!, FindBarView.self).first?.isHidden == false,
                      "precondition: the find bar is visible")

        let button = try closeButton(in: window.contentView!)
        button.performClick(nil)

        XCTAssertEqual(controller.mode, .empty)
        XCTAssertTrue(descendants(of: window.contentView!, FindBarView.self).first?.isHidden == true,
                      "closing the last file must hide the find bar (launch state)")
    }

    /// File > Close (Cmd+W) with a pane open closes the pane and lands in the
    /// same empty state.
    func testCloseMenuItemReturnsToEmpty() throws {
        let (controller, window, url) = try makeController([0x41, 0x42, 0x43])
        defer { cleanup(controller, url) }

        let item = NSMenuItem(title: "Close", action: #selector(MainViewController.closeDocument),
                              keyEquivalent: "w")
        item.target = nil  // responder-chain, exactly as the app builds it
        let dispatched = window.contentView?.tryToPerform(item.action!, with: item) ?? false
        XCTAssertTrue(dispatched, "Close must resolve to a responder")

        XCTAssertEqual(controller.mode, .empty)
        XCTAssertTrue(emptyState(window).contains { !$0.isHidden })
    }

    /// File > Close (Cmd+W) with no panes open falls back to closing the
    /// window. The close is asserted through a spy delegate rather than letting
    /// the window really close: tearing down a closed window trips XCTest's
    /// memory checker and crashes the runner.
    func testCloseMenuItemClosesWindowWhenNoPanes() throws {
        let controller = MainViewController()
        // `.closable` matters: `performClose` (the empty-mode fallback) is a
        // no-op on a window without a close button.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let spy = CloseRoutingSpy()
        window.delegate = spy
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.apply(mode: .empty)
        window.layoutIfNeeded()

        let item = NSMenuItem(title: "Close", action: #selector(MainViewController.closeDocument),
                              keyEquivalent: "w")
        item.target = nil  // responder-chain, exactly as the app builds it
        let dispatched = window.contentView?.tryToPerform(item.action!, with: item) ?? false
        XCTAssertTrue(dispatched, "Close must resolve to a responder")
        XCTAssertTrue(spy.windowShouldCloseCalled,
                      "with no panes open, Cmd+W must route to closing the window")
    }

    // MARK: - What the closed pane takes with it

    /// The status bar's "differing N%" belongs to the comparison (§14.4), so
    /// closing one of the two panes has to take it away: the pane left behind
    /// has nothing to differ from. Its view is the very one the comparison
    /// wrote the share into and is reused as the mode changes (§3.3), so the
    /// readout has to be cleared rather than merely left unwritten.
    func testClosingOnePaneTakesTheDifferingShareWithIt() throws {
        var other = [UInt8](repeating: 0x11, count: 64)
        other[8] = 0x22
        let urlA = try tempFile([UInt8](repeating: 0x11, count: 64))
        let urlB = try tempFile(other)
        let controller = MainViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 900, height: 600))
        window.makeKeyAndOrderFront(nil)
        try controller.windowModel.pane1.open(url: urlA)
        try controller.windowModel.pane2.open(url: urlB)
        controller.apply(mode: .comparison)
        window.layoutIfNeeded()
        defer {
            controller.windowModel.pane1.close()
            controller.windowModel.pane2.close()
            try? FileManager.default.removeItem(at: urlA)
            try? FileManager.default.removeItem(at: urlB)
        }

        let compared = descendants(of: window.contentView!, FilePaneView.self)
        XCTAssertTrue(pumpUntil(5) { compared.contains { $0.comparisonInfo.contains("differing") } },
                      "precondition: the comparison reports a share of differing bytes")

        controller.closePane(at: 1)
        window.layoutIfNeeded()

        XCTAssertEqual(controller.mode, .singleFile)
        XCTAssertEqual(descendants(of: window.contentView!, FilePaneView.self).map(\.comparisonInfo), [""],
                       "the pane left on its own must report no share of differences")
        XCTAssertFalse(descendants(of: window.contentView!, StatusLabel.self)
            .contains { $0.stringValue.contains("differing") },
                       "and its status bar must not still read one")
    }

    // MARK: - The caret of the pane left behind

    /// Two files in a comparison.
    private func makeComparison() throws -> (MainViewController, NSWindow, [URL]) {
        let urls = [try tempFile([UInt8](repeating: 0x11, count: 64)),
                    try tempFile([UInt8](repeating: 0x22, count: 64))]
        let controller = MainViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        try controller.windowModel.pane1.open(url: urls[0])
        try controller.windowModel.pane2.open(url: urls[1])
        controller.apply(mode: .comparison)
        window.layoutIfNeeded()
        return (controller, window, urls)
    }

    private func hexViews(_ window: NSWindow) -> [HexView] {
        descendants(of: window.contentView!, HexView.self)
    }

    /// The pane that stays when the *active* one is closed was the inactive
    /// pane of the comparison, and its view is reused in single-file mode. It
    /// must draw its caret there: nothing else in that mode would ever turn
    /// it back on, not even closing the file and opening another.
    func testThePaneLeftAfterClosingTheActiveOneDrawsItsCaret() throws {
        for (active, closing) in [(1, 1), (0, 0)] {
            let (controller, window, urls) = try makeComparison()
            defer {
                controller.windowModel.pane1.close()
                controller.windowModel.pane2.close()
                urls.forEach { try? FileManager.default.removeItem(at: $0) }
            }
            controller.activatePaneForTesting(active)
            XCTAssertEqual(hexViews(window).filter(\.isActive).count, 1,
                           "precondition: one of the two panes is inactive")

            controller.closePane(at: closing)
            window.layoutIfNeeded()

            XCTAssertEqual(controller.mode, .singleFile)
            XCTAssertEqual(hexViews(window).map(\.isActive), [true],
                           "closing pane \(closing + 1) while it was active must leave a caret")

            controller.closePane(at: 0)
            try controller.windowModel.pane1.open(url: urls[closing == 0 ? 0 : 1])
            controller.apply(mode: .singleFile)
            window.layoutIfNeeded()
            XCTAssertEqual(hexViews(window).map(\.isActive), [true],
                           "and so must the next file opened into the same view")
        }
    }

    // MARK: - Answering for the whole tab (what Quit asks)

    /// Quitting asks each window what closing it would ask, and waits for the
    /// answer — so a window must always give one. A clean tab agrees on the
    /// spot.
    func testACleanTabAgreesToClose() throws {
        let (controller, _, url) = try makeController([0x41, 0x42, 0x43])
        defer { cleanup(controller, url) }

        var answers: [Bool] = []
        controller.confirmClose { answers.append($0) }

        XCTAssertEqual(answers, [true])
    }

    /// And a tab whose question is cancelled says no — rather than saying
    /// nothing, which is what would leave a quit waiting for ever.
    func testACancelledQuestionIsAnAnswer() throws {
        let (controller, _, url) = try makeController([0x41, 0x42, 0x43])
        defer { cleanup(controller, url) }
        try controller.windowModel.pane1.applyToolWrites([(offset: 0, bytes: [0xFF])],
                                                         named: "Patch")
        MainViewController.modalResponder = { _ in .alertThirdButtonReturn }  // Cancel
        defer { MainViewController.modalResponder = nil }

        var answers: [Bool] = []
        controller.confirmClose { answers.append($0) }

        XCTAssertEqual(answers, [false])
    }

    // MARK: - A tab left empty

    /// A tab whose last file closes, beside other tabs, closes with it.
    private func closableTab(otherTabs: Bool) throws -> (MainViewController, NSWindow, URL) {
        let url = try tempFile([1, 2, 3, 4], "empty-tab")
        let controller = MainViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        controller.hasOtherTabs = { otherTabs }
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        addTeardownBlock { window.orderOut(nil) }
        return (controller, window, url)
    }

    func testClosingTheLastFileClosesTheTabWhenOthersAreOpen() throws {
        let (controller, window, _) = try closableTab(otherTabs: true)
        controller.closePane(at: 0)
        XCTAssertTrue(pumpUntil(1) { !window.isVisible }, "an empty tab among others goes with its file")
    }

    func testATabKeepsItsBookmarksOpen() throws {
        let (controller, window, _) = try closableTab(otherTabs: true)
        _ = controller.windowModel.bookmarkStore.add(rowContaining: 0)
        controller.closePane(at: 0)
        _ = pumpUntil(0.3) { !window.isVisible }
        XCTAssertTrue(window.isVisible, "bookmarks outlast the file, so the tab stays to hold them")
        XCTAssertEqual(controller.mode, .empty)
    }

    func testTheLastTabStays() throws {
        let (controller, window, _) = try closableTab(otherTabs: false)
        controller.closePane(at: 0)
        _ = pumpUntil(0.3) { !window.isVisible }
        XCTAssertTrue(window.isVisible, "the last tab is where the next file opens")
    }
}

/// A window delegate that records being asked to close but declines (returns
/// false), so the test can assert Cmd+W reached the window-close path without
/// actually closing — and tearing down — a real window.
private final class CloseRoutingSpy: NSObject, NSWindowDelegate {
    private(set) var windowShouldCloseCalled = false
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        windowShouldCloseCalled = true
        return false
    }

}
