import ByteRipperCore
import XCTest
@testable import ByteRipper

/// §10.6 — the history itself, without a document: what records, what walking
/// does to the two stacks, and what is stepped over.
final class NavigationHistoryModelTests: XCTestCase {
    private let everywhere: (Int) -> Bool = { _ in true }

    func testBackReturnsToWhereTheJumpLeftAndForwardComesBack() {
        var history = NavigationHistory<Int>()
        history.record(leaving: 1)
        history.record(leaving: 2)
        XCTAssertEqual(history.goBack(from: 3, isReachable: everywhere), 2)
        XCTAssertEqual(history.goBack(from: 2, isReachable: everywhere), 1)
        XCTAssertNil(history.goBack(from: 1, isReachable: everywhere))
        XCTAssertEqual(history.goForward(from: 1, isReachable: everywhere), 2)
        XCTAssertEqual(history.goForward(from: 2, isReachable: everywhere), 3)
        XCTAssertNil(history.goForward(from: 3, isReachable: everywhere))
    }

    func testANewJumpClearsTheForwardStack() {
        var history = NavigationHistory<Int>()
        history.record(leaving: 1)
        _ = history.goBack(from: 2, isReachable: everywhere)
        XCTAssertTrue(history.canGoForward(from: 1, isReachable: everywhere))
        history.record(leaving: 1)
        XCTAssertFalse(history.canGoForward(from: 5, isReachable: everywhere))
    }

    func testTwoJumpsFromOnePlaceAreOneWayBack() {
        var history = NavigationHistory<Int>()
        history.record(leaving: 1)
        history.record(leaving: 1)
        XCTAssertEqual(history.backStack, [1])
    }

    /// Two jumps from one place: how it was left is the later one's to say.
    func testThePlaceKeepsHowItWasLeftLast() {
        struct Place: Equatable {
            let at: Int, way: String
            static func == (lhs: Place, rhs: Place) -> Bool { lhs.at == rhs.at }
        }
        var history = NavigationHistory<Place>()
        history.record(leaving: Place(at: 1, way: "first"))
        history.record(leaving: Place(at: 1, way: "second"))
        XCTAssertEqual(history.backStack.map(\.way), ["second"])
    }

    func testThePlaceTheUserIsOnAndUnreachablePlacesAreSteppedOver() {
        var history = NavigationHistory<Int>()
        history.record(leaving: 1)
        history.record(leaving: 2)
        history.record(leaving: 3)
        // 3 is where the user already is, 2 is in a file since closed.
        XCTAssertEqual(history.goBack(from: 3, isReachable: { $0 != 2 }), 1)
        XCTAssertFalse(history.canGoBack(from: 1, isReachable: { $0 != 2 }))
    }

    func testTheHistoryKeepsItsLastFiftyPlaces() {
        var history = NavigationHistory<Int>()
        for place in 0..<70 { history.record(leaving: place) }
        XCTAssertEqual(history.backStack.count, 50)
        XCTAssertEqual(history.backStack.first, 20)
    }
}

/// §10.6 in a window: which acts record, and what Back and Forward put back.
@MainActor
final class NavigationHistoryFlowTests: XCTestCase {
    private var urls: [URL] = []
    private var controller: MainViewController?
    private var window: NSWindow?

    override func tearDown() {
        controller?.windowModel.pane1.close()
        controller?.windowModel.pane2.close()
        for url in urls { try? FileManager.default.removeItem(at: url) }
        urls = []
        window?.orderOut(nil)
        window = nil
        controller = nil
        super.tearDown()
    }

    private func settle(_ window: NSWindow) {
        for _ in 0..<4 {
            window.displayIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
            window.layoutIfNeeded()
        }
    }

    private func makeWindow() -> (MainViewController, NSWindow) {
        let controller = MainViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 900, height: 600))
        window.makeKeyAndOrderFront(nil)
        self.controller = controller
        self.window = window
        return (controller, window)
    }

    private func openSingle(_ bytes: [UInt8]) throws -> (MainViewController, NSWindow) {
        let (controller, window) = makeWindow()
        let url = try tempFile(bytes)
        urls.append(url)
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        settle(window)
        return (controller, window)
    }

    private func top(_ controller: MainViewController, _ pane: PaneViewModel) throws -> UInt64 {
        try XCTUnwrap(controller.filePaneView(for: pane)).firstVisibleOffset
    }

    /// Go To records the place it leaves — the caret and the rows on screen —
    /// and Back puts both back; Forward returns to the jump's end.
    func testBackUndoesAGoToAndForwardRedoesIt() throws {
        let (controller, _) = try openSingle([UInt8](repeating: 0x11, count: 0x10000))
        let pane = controller.windowModel.pane1
        pane.moveCaret(to: 0x40, center: false)
        let topBefore = try top(controller, pane)
        XCTAssertFalse(controller.frontSurface.commands.canNavigateBack, "nothing to go back to before a jump")

        controller.goToForTesting(offset: 0x8000)
        XCTAssertEqual(pane.caretOffset, 0x8000)
        let topAfter = try top(controller, pane)
        XCTAssertTrue(controller.frontSurface.commands.canNavigateBack)

        controller.frontSurface.commands.navigateBack()
        XCTAssertEqual(pane.caretOffset, 0x40)
        XCTAssertEqual(try top(controller, pane), topBefore, "the same rows on screen")
        XCTAssertTrue(controller.view.window?.firstResponder is HexView, "a jump in the dump: the dump has the keyboard")
        XCTAssertFalse(controller.frontSurface.commands.canNavigateBack)
        XCTAssertTrue(controller.frontSurface.commands.canNavigateForward)

        controller.frontSurface.commands.navigateForward()
        XCTAssertEqual(pane.caretOffset, 0x8000)
        XCTAssertEqual(try top(controller, pane), topAfter)
        XCTAssertFalse(controller.frontSurface.commands.canNavigateForward)
    }

    /// An arrow key is not a jump: the history is not filled a row at a time,
    /// and Back after walking goes to where the last jump started.
    func testTheCaretWalkingRecordsNothing() throws {
        let (controller, _) = try openSingle([UInt8](repeating: 0x11, count: 0x10000))
        let pane = controller.windowModel.pane1
        controller.goToForTesting(offset: 0x4000)
        for _ in 0..<5 { pane.moveCaret(by: 16, center: false) }
        XCTAssertEqual(controller.history.places.backStack.count, 1)
        controller.frontSurface.commands.navigateBack()
        XCTAssertEqual(pane.caretOffset, 0)
        // Forward goes back to where the walk ended, not to where the jump landed.
        controller.frontSurface.commands.navigateForward()
        XCTAssertEqual(pane.caretOffset, 0x4000 + 5 * 16)
    }

    /// A tool moving the caret is not a step by itself: a tree reveals on
    /// every row its arrow keys pass, and the tool says which moves are
    /// steps. A zone shown that takes the view off the caret is one, as any
    /// view leaving the caret is — once, however many zones follow.
    func testAToolsRevealIsNoStepAndItsZoneScrollIsOne() throws {
        let (controller, _) = try openSingle([UInt8](repeating: 0x11, count: 0x10000))
        let pane = controller.windowModel.pane1
        controller.revealForTool(0x1000..<0x1010, in: pane, select: false)
        XCTAssertTrue(controller.history.places.backStack.isEmpty)
        controller.showZoneStartForTool(0x8000, in: pane)
        controller.showZoneStartForTool(0xC000, in: pane)
        XCTAssertEqual(controller.history.places.backStack.count, 1)
        controller.frontSurface.commands.navigateBack()
        XCTAssertEqual(pane.caretOffset, 0x1000)
    }

    private func hexView(_ controller: MainViewController, _ pane: PaneViewModel) throws -> HexView {
        try XCTUnwrap(controller.filePaneView(for: pane)?.scrollView.documentView as? HexView)
    }

    /// Page Down until the caret is off screen is a step, and the pages after
    /// it are the same step: Back returns to the caret and the rows that were
    /// on screen with it.
    func testPagingTheCaretOffScreenIsOneStep() throws {
        let (controller, _) = try openSingle([UInt8](repeating: 0x11, count: 0x40000))
        let pane = controller.windowModel.pane1
        controller.goToForTesting(offset: 0x1000)
        controller.history.removeAll()
        let topBefore = try top(controller, pane)
        let hex = try hexView(controller, pane)

        for _ in 0..<6 { hex.scrollViewportByPage(down: true) }
        XCTAssertFalse(hex.visibleByteRange().contains(0x1000), "the premise: the caret is off screen")
        XCTAssertEqual(controller.history.places.backStack.count, 1)
        XCTAssertEqual(pane.caretOffset, 0x1000, "paging leaves the caret where it is")

        controller.frontSurface.commands.navigateBack()
        XCTAssertEqual(pane.caretOffset, 0x1000)
        XCTAssertTrue(hex.visibleByteRange().contains(0x1000), "the caret is on screen again")
        XCTAssertLessThanOrEqual(try top(controller, pane), 0x1000)
        _ = topBefore
    }

    /// A scroll that keeps the caret on screen is no step; one that takes it
    /// off is, and scrolling on is the same step. The caret seen again ends it.
    func testScrollingIsAStepOnlyWhenTheCaretGoesOffScreen() throws {
        let (controller, _) = try openSingle([UInt8](repeating: 0x11, count: 0x40000))
        let pane = controller.windowModel.pane1
        let hex = try hexView(controller, pane)
        let clip = try XCTUnwrap(hex.enclosingScrollView?.contentView)
        func scroll(by points: CGFloat) {
            clip.setBoundsOrigin(NSPoint(x: 0, y: max(0, clip.bounds.origin.y + points)))
            hex.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        let history = { controller.history.places.backStack.count }

        pane.moveCaret(to: 0x100, center: false)
        scroll(by: 5)
        XCTAssertEqual(history(), 0, "the caret is still on screen")
        scroll(by: 5000)
        XCTAssertEqual(history(), 1, "off screen: a step")
        scroll(by: 5000)
        XCTAssertEqual(history(), 1, "still off screen: the same step")
        scroll(by: -20000)
        XCTAssertEqual(history(), 1, "back on screen")
        pane.moveCaret(to: 0x200, center: false)
        scroll(by: 5000)
        XCTAssertEqual(history(), 2, "off again: a new step")
    }

    /// A place in a file that is no longer in its pane is not one to go to.
    func testAPlaceInAReplacedFileIsSkipped() throws {
        let (controller, window) = try openSingle([UInt8](repeating: 0x11, count: 0x10000))
        controller.goToForTesting(offset: 0x4000)
        XCTAssertTrue(controller.frontSurface.commands.canNavigateBack)
        let other = try tempFile([UInt8](repeating: 0x22, count: 0x10000))
        urls.append(other)
        try controller.windowModel.pane1.open(url: other)
        settle(window)
        XCTAssertFalse(controller.frontSurface.commands.canNavigateBack)
    }

    /// In a comparison a jump moves both panes, and Back puts both back.
    func testBackPutsBothPanesOfAComparisonBack() throws {
        var left = [UInt8](repeating: 0x11, count: 300 * 16)
        var right = left
        left[100 * 16] = 0xDE
        right[100 * 16] = 0x00
        let (controller, window) = makeWindow()
        let urlA = try tempFile(left), urlB = try tempFile(right)
        urls += [urlA, urlB]
        try controller.windowModel.pane1.open(url: urlA)
        try controller.windowModel.pane2.open(url: urlB)
        controller.apply(mode: .comparison)
        settle(window)
        let panes = descendants(of: window.contentView!, FilePaneView.self)
        XCTAssertTrue(pumpUntil(5) { panes.contains { $0.comparisonInfo.contains("differing") } })

        controller.nextDifference()
        XCTAssertTrue(pumpUntil(5) { controller.windowModel.pane1.caretOffset == 1600 })
        XCTAssertEqual(controller.windowModel.pane2.caretOffset, 1600)

        controller.frontSurface.commands.navigateBack()
        XCTAssertEqual(controller.windowModel.pane1.caretOffset, 0)
        XCTAssertEqual(controller.windowModel.pane2.caretOffset, 0)
    }

    /// The commands are in the View menu on ⌘[ and ⌘], and a ‹ › pair in the
    /// toolbar, both following whether there is anywhere to go.
    func testTheMenuItemsAndTheToolbarFollowTheHistory() throws {
        let menu = MainMenu.makeViewMenu()
        let back = try XCTUnwrap(menu.items.first { $0.action == #selector(SurfaceCommands.navigateBack) })
        let forward = try XCTUnwrap(menu.items.first { $0.action == #selector(SurfaceCommands.navigateForward) })
        XCTAssertEqual(back.keyEquivalent, "[")
        XCTAssertEqual(forward.keyEquivalent, "]")
        XCTAssertEqual(back.keyEquivalentModifierMask, [.command])

        let (controller, _) = try openSingle([UInt8](repeating: 0x11, count: 0x10000))
        XCTAssertFalse(controller.validateMenuItem(back))
        controller.goToForTesting(offset: 0x4000)
        XCTAssertTrue(controller.validateMenuItem(back))
        XCTAssertFalse(controller.validateMenuItem(forward))

        let item = NSToolbarItem(itemIdentifier: .navigateBack)
        item.action = #selector(SurfaceCommands.navigateBack)
        XCTAssertTrue(controller.validateToolbarItem(item))
    }
}
