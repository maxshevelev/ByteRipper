import AppKit
import XCTest
@testable import ToolModuleKit

/// `ToolOutlineMotion`: the one way every tool panel's tree changes — the
/// queue its changes wait in, the keys it holds, and where it scrolls to make
/// room for a row about to open.
@MainActor
final class ToolOutlineMotionTests: XCTestCase {
    /// A tree of `count` top rows, each with `children` rows under it.
    private final class Source: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        final class Item: NSObject {
            let children: [Item]
            init(children: [Item] = []) { self.children = children }
        }

        let roots: [Item]
        var childHeight: CGFloat?

        init(count: Int, children: Int) {
            roots = (0..<count).map { _ in Item(children: (0..<children).map { _ in Item() }) }
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            (item as? Item)?.children.count ?? roots.count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            (item as? Item)?.children[index] ?? roots[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            !((item as? Item)?.children.isEmpty ?? true)
        }

        func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
            guard let childHeight, (item as? Item)?.children.isEmpty == true else { return 20 }
            return childHeight
        }
    }

    private var source: Source!

    /// An outline of 20-point rows in a 100-point-tall scroll view, scrolled
    /// to the top.
    private func makeOutline(count: Int = 30, children: Int = 5) -> ToolPanelOutlineView {
        source = Source(count: count, children: children)
        let outline = ToolPanelOutlineView()
        let column = NSTableColumn(identifier: .init("c"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowHeight = 20
        outline.intercellSpacing = .zero
        outline.dataSource = source
        outline.delegate = source
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        scroll.documentView = outline
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        outline.reloadData()
        outline.tile()
        return outline
    }

    // MARK: - The queue

    /// A change that does not animate runs at once when nothing is moving:
    /// the caller reads the table it made.
    func testAnInstantChangeRunsAtOnceWhenIdle() {
        let motion = ToolOutlineMotion(outline: makeOutline())
        var ran = false
        motion.enqueue(animated: false) { ran = true }
        XCTAssertTrue(ran)
        XCTAssertFalse(motion.isChanging)
    }

    /// Where it is asked to, an instant change waits a turn as an animated
    /// one does — a show arriving mid-click does not reload under the click.
    func testAnInstantChangeWaitsATurnWhenAskedTo() {
        let motion = ToolOutlineMotion(outline: makeOutline())
        motion.instantChangesWaitATurn = true
        let done = expectation(description: "runs in its turn")
        var ran = false
        motion.enqueue(animated: false) { ran = true; done.fulfill() }
        XCTAssertTrue(ran, "the body itself runs inside the group, at once")
        XCTAssertTrue(motion.isChanging, "but the queue is held until the group is done")
        wait(for: [done], timeout: 1)
    }

    /// An instant change waits behind an animated one and runs after it.
    func testAnInstantChangeWaitsBehindAnAnimatedOne() {
        let motion = ToolOutlineMotion(outline: makeOutline())
        var order: [String] = []
        motion.enqueue(animated: true) { order.append("animated") }
        motion.enqueue(animated: false) { order.append("instant") }
        XCTAssertEqual(order, ["animated"], "the instant change waits for the animation")
        XCTAssertTrue(motion.isChanging)
        let done = expectation(description: "the queue drains")
        func check() {
            if motion.isChanging {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { check() }
            } else {
                done.fulfill()
            }
        }
        check()
        wait(for: [done], timeout: 2)
        XCTAssertEqual(order, ["animated", "instant"])
    }

    /// A change queued from inside another runs after it, in order.
    func testAChangeQueuedInsideAnotherRunsAfterIt() {
        let motion = ToolOutlineMotion(outline: makeOutline())
        var order: [Int] = []
        motion.enqueue(animated: false) {
            order.append(1)
            motion.enqueue(animated: false) { order.append(3) }
            order.append(2)
        }
        motion.enqueue(animated: false) { order.append(4) }
        XCTAssertEqual(order, [1, 2, 3, 4])
    }

    // MARK: - Keys

    /// A navigation key is held only while the table changes, and pressed
    /// again in its turn; any other key, and every key when idle, goes through.
    func testANavigationKeyIsHeldOnlyWhileChanging() throws {
        let outline = makeOutline()
        let motion = ToolOutlineMotion(outline: outline)
        let down = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
            keyCode: 125))
        let letter = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false,
            keyCode: 0))
        let holds = try XCTUnwrap(outline.holdsKey)
        XCTAssertFalse(holds(down), "idle: nothing to wait for")

        motion.enqueue(animated: true) {}
        XCTAssertTrue(holds(down), "an arrow waits behind the change")
        XCTAssertFalse(holds(letter), "a key that does not move through the tree is not held")
    }

    // MARK: - Room before opening

    /// A row whose rows would open past the bottom of the view asks for a
    /// scroll first; one whose rows fit does not.
    func testRoomIsMadeOnlyForRowsThatWouldOpenOffScreen() throws {
        let outline = makeOutline()
        let motion = ToolOutlineMotion(outline: outline)
        // Rows 0–4 fill the view; row 3's five rows would open past it.
        XCTAssertNotNil(motion.roomMove(for: source.roots[3], beforeOpening: true))
        let small = makeOutline(count: 2, children: 1)
        let smallMotion = ToolOutlineMotion(outline: small)
        XCTAssertNil(smallMotion.roomMove(for: source.roots[0], beforeOpening: true),
                     "two rows and one child fit in the view")
    }

    /// The rows about to open are measured by the delegate's own heights —
    /// unless the panel says how many there are, which counts rows.
    func testRoomCountsTheDelegatesHeightsUnlessTheCountIsGiven() throws {
        let outline = makeOutline(count: 3, children: 1)
        let motion = ToolOutlineMotion(outline: outline)
        let second = source.roots[1]
        XCTAssertNil(motion.roomMove(for: second, beforeOpening: true), "a 20-point child fits")

        source.childHeight = 200
        let move = try XCTUnwrap(motion.roomMove(for: second, beforeOpening: true),
                                 "a 200-point child does not")
        XCTAssertEqual(move.origin.y, outline.rect(ofRow: 1).minY,
                       "the row goes to the top, and no further")

        motion.childCount = { _ in 1 }
        XCTAssertNil(motion.roomMove(for: second, beforeOpening: true),
                     "a count given counts rows of a row's height")
    }
}
