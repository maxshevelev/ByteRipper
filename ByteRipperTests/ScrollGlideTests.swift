import XCTest
@testable import ByteRipper

/// A step through search matches or differences glides to its place instead
/// of jumping: the whole way when it is near, the last stretch — from the
/// side the place lies on — when it is far. Ease-out either way.
@MainActor
final class ScrollGlideTests: XCTestCase {
    // MARK: - The plan

    func testANearPlaceIsScrolledToTheWholeWay() throws {
        let glide = try XCTUnwrap(ScrollGlide.plan(from: 1000, to: 2500, viewport: 600))
        XCTAssertEqual(glide.start, 1000, "every row between passes by")
        XCTAssertEqual(glide.target, 2500)
        XCTAssertGreaterThanOrEqual(glide.duration, ScrollGlide.shortestDuration)
        XCTAssertLessThanOrEqual(glide.duration, ScrollGlide.longestDuration)
    }

    func testAFarPlaceShowsOnlyTheLastStretchFromItsSide() throws {
        let down = try XCTUnwrap(ScrollGlide.plan(from: 0, to: 600_000, viewport: 600))
        XCTAssertEqual(down.start, 600_000 - 900, "coming down: starts above the place")
        let up = try XCTUnwrap(ScrollGlide.plan(from: 600_000, to: 1200, viewport: 600))
        XCTAssertEqual(up.start, 1200 + 900, "coming up: starts below it")
    }

    func testNothingToGlideWhenAlreadyThere() {
        XCTAssertNil(ScrollGlide.plan(from: 500, to: 500.2, viewport: 600))
        XCTAssertNil(ScrollGlide.plan(from: 0, to: 500, viewport: 0))
    }

    func testTheMotionEasesOut() throws {
        let glide = try XCTUnwrap(ScrollGlide.plan(from: 0, to: 1000, viewport: 600))
        XCTAssertEqual(glide.position(after: 0), 0)
        let firstQuarter = glide.position(after: glide.duration / 4)
        let lastQuarter = 1000 - glide.position(after: glide.duration * 3 / 4)
        XCTAssertGreaterThan(firstQuarter, 400, "fast at first")
        XCTAssertLessThan(lastQuarter, 30, "slow on arrival")
        XCTAssertEqual(glide.position(after: glide.duration), 1000)
        XCTAssertEqual(glide.position(after: glide.duration * 2), 1000)
        XCTAssertTrue(glide.isFinished(after: glide.duration))
    }

    // MARK: - In a pane

    override func setUp() {
        super.setUp()
        HexView.animatesScrollGlides = true
    }

    override func tearDown() {
        HexView.animatesScrollGlides = false
        super.tearDown()
    }

    private func makePanes(comparing: Bool, second: [UInt8]? = nil) throws -> (MainViewController, [FilePaneView]) {
        let bytes = [UInt8](repeating: 0xAB, count: 1 << 20)
        let controller = MainViewController()
        let window = makeTestWindow(width: 900, height: 600)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 900, height: 600))
        window.makeKeyAndOrderFront(nil)
        try controller.windowModel.pane1.open(url: try tempFile(bytes))
        if comparing {
            try controller.windowModel.pane2.open(url: try tempFile(second ?? bytes))
            controller.apply(mode: .comparison)
        } else {
            controller.apply(mode: .singleFile)
        }
        window.layoutIfNeeded()
        addTeardownBlock { [weak controller] in
            controller?.windowModel.pane1.close()
            controller?.windowModel.pane2.close()
        }
        return (controller, descendants(of: try XCTUnwrap(window.contentView), FilePaneView.self))
    }

    private func originY(_ pane: FilePaneView) -> CGFloat { pane.scrollView.contentView.bounds.origin.y }

    private func waitForGlides(_ seconds: TimeInterval = 0.6) {
        let done = expectation(description: "glide over")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { done.fulfill() }
        wait(for: [done], timeout: seconds + 2)
    }

    func testAFarRevealJumpsCloseAndGlidesTheRest() throws {
        let (_, panes) = try makePanes(comparing: false)
        let pane = try XCTUnwrap(panes.first)
        let hexView = try XCTUnwrap(pane.scrollView.documentView as? HexView)
        HexView.gliding { pane.revealOffsetCentered(800_000) }
        XCTAssertTrue(hexView.isGlidingForTests)
        let viewport = pane.scrollView.contentView.bounds.height
        let started = originY(pane)
        XCTAssertGreaterThan(started, 0, "the way down is not shown")
        waitForGlides()
        XCTAssertFalse(hexView.isGlidingForTests)
        let landed = originY(pane)
        XCTAssertEqual(landed - started, ScrollGlide.approach * viewport, accuracy: 1,
                       "the last stretch was glided, from above")
        XCTAssertTrue(hexView.visibleByteRange().contains(800_000))
    }

    func testARevealOutsideAGlideStillJumps() throws {
        let (_, panes) = try makePanes(comparing: false)
        let pane = try XCTUnwrap(panes.first)
        let hexView = try XCTUnwrap(pane.scrollView.documentView as? HexView)
        pane.revealOffsetCentered(800_000)
        XCTAssertFalse(hexView.isGlidingForTests)
        XCTAssertTrue(hexView.visibleByteRange().contains(800_000))
    }

    func testTheReadersScrollStopsAGlide() throws {
        let (_, panes) = try makePanes(comparing: false)
        let pane = try XCTUnwrap(panes.first)
        let hexView = try XCTUnwrap(pane.scrollView.documentView as? HexView)
        HexView.gliding { pane.revealOffsetCentered(4000) }
        XCTAssertTrue(hexView.isGlidingForTests)
        pane.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 50))
        pane.scrollView.reflectScrolledClipView(pane.scrollView.contentView)
        waitForGlides()
        XCTAssertFalse(hexView.isGlidingForTests)
        XCTAssertEqual(originY(pane), 50, accuracy: 0.5, "the reader's place is kept")
    }

    /// Next Difference glides only the reader's pane; the other follows. With
    /// the second file shorter and the step landing on its end, the reader's
    /// pane still ends with the place centred, not at the shorter file's
    /// clamped end.
    func testNextDifferenceCentresTheReadersPaneWhenTheOtherFileIsShorter() throws {
        let shorter = [UInt8](repeating: 0xAB, count: 600_000)
        let (controller, panes) = try makePanes(comparing: true, second: shorter)
        XCTAssertEqual(panes.count, 2)
        XCTAssertTrue(pumpUntil(5) { panes.contains { $0.comparisonInfo.contains("differing") } },
                      "the index must finish building before navigation")
        controller.windowModel.setActivePane(0)
        controller.nextDifference()
        XCTAssertTrue(pumpUntil(5) { controller.windowModel.pane1.caretOffset == 600_000 })
        waitForGlides()
        let reader = panes[0]
        let hexView = try XCTUnwrap(reader.scrollView.documentView as? HexView)
        XCTAssertFalse(hexView.isGlidingForTests)
        let clip = reader.scrollView.contentView
        let row = hexView.hexLayout.rowFrame(row: 600_000 / 16)
        XCTAssertEqual(clip.bounds.midY, row.midY, accuracy: hexView.hexLayout.rowHeight,
                       "the place is centred in the reader's pane")
    }

    func testTheMatchHopsOnlyOnceTheRowsStand() throws {
        let (_, panes) = try makePanes(comparing: false)
        let pane = try XCTUnwrap(panes.first)
        let hexView = try XCTUnwrap(pane.scrollView.documentView as? HexView)
        HexView.gliding { pane.revealOffsetCentered(800_000) }
        hexView.bounceFindIndicator()
        XCTAssertTrue(hexView.isBounceWaitingForGlideForTests)
        XCTAssertFalse(hexView.isBouncingFindIndicatorForTests, "no hop on moving rows")
        XCTAssertTrue(pumpUntil(2) { !hexView.isGlidingForTests })
        XCTAssertFalse(hexView.isBounceWaitingForGlideForTests)
        XCTAssertTrue(hexView.isBouncingFindIndicatorForTests, "the hop starts as the rows stop")
    }

    func testAPlaceKeptMidGlideIsWhereTheGlideGoes() throws {
        let (_, panes) = try makePanes(comparing: false)
        let pane = try XCTUnwrap(panes.first)
        HexView.gliding { pane.revealOffsetCentered(800_000) }
        let settled = pane.firstVisibleOffset
        waitForGlides()
        XCTAssertEqual(settled, pane.firstVisibleOffset,
                       "the history keeps where the view stands, not a frame on the way")
    }
}
