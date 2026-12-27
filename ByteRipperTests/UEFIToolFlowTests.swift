import XCTest
import ALSplitView
import AppPalette
import FITToolUI
import MEAToolUI
@testable import ToolModuleKit
import UEFIImage
import UEFITool
@testable import UEFIToolUI
import LenovoDMI
import MEFirmware
import PartCodec
@testable import ByteRipper

/// The UEFI Structure tool-module end to end in the app: a real FFSv2 volume in
/// a real image, the tree it parses, the one zone a selection publishes, and the
/// trip back from a zone to its row (`Design/UEFI_STRUCTURE_TOOL.md`).
///
/// It drives the module's own controls rather than its session, so what is
/// tested is what a user can reach.
@MainActor
final class UEFIToolFlowTests: XCTestCase {
    private var files: [URL] = []
    private var controller: MainViewController?
    private var window: NSWindow?
    private var defaultsName: String?
    private var offlineSource: CountingOfflineSource?

    /// A data source whose fetches fail the way an offline one does, and which
    /// counts them. Installed for the whole class so no test here can reach the
    /// network: the ME analyses these tests drive are handed a cached analysis
    /// (`setCachedMEAnalysis`) except where the reading is the thing under test.
    ///
    /// The count is what says whether a reading that could not reach the
    /// database asked once or asked again behind the reader's back. The lock is
    /// because the fetch runs off the main actor and the count is read on it.
    private final class CountingOfflineSource: MEADataSource, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var fetches: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }

        private func counted() -> MEADataError {
            lock.lock()
            count += 1
            lock.unlock()
            return .offline(underlying: "test offline")
        }

        func database() async throws -> MEADatabase { throw counted() }
        func fileTable() async throws -> FileTable { throw counted() }
        func databaseChanges() async -> AsyncStream<Void> { AsyncStream { _ in } }
    }

    override func setUp() {
        super.setUp()
        let isolated = isolatedDefaults(for: self)
        defaultsName = isolated.name
        ToolController.defaults = isolated.store
        ToolController.changeDelay = 0
        let source = CountingOfflineSource()
        offlineSource = source
        UEFIToolSession.dataSource = source
        // The test volume's rows include the erased padding that aligns its
        // free space, and these tests count and index rows with it there: the
        // tree lists it here, as a reader who turned it on would see it. The
        // default is tested on its own.
        ToolPanelFont.defaults.set(true, forKey: Self.showsEmptyPaddingKey)
        // The panel as a first launch shows it: no search bar left open, on
        // no query, by a class that ran before.
        for key in Self.searchKeys { ToolPanelFont.defaults.removeObject(forKey: key) }
    }

    private static let showsEmptyPaddingKey = "UEFIStructure.ShowsEmptyPadding"
    private static let searchKeys = [UEFISearchSettings.isOpenKey, UEFISearchSettings.modeKey,
                                     UEFISearchSettings.textKey, UEFISearchSettings.typeKey,
                                     UEFISearchSettings.subtypeKey, UEFISearchSettings.contentTextKey,
                                     UEFISearchSettings.contentFromSelectionKey]

    override func tearDown() {
        ToolPanelFont.defaults.removeObject(forKey: Self.showsEmptyPaddingKey)
        UEFIToolSession.dataSource = MEAGitHubDataRepository()
        offlineSource = nil
        controller?.windowModel.pane1.close()
        for file in files { try? FileManager.default.removeItem(at: file) }
        if let defaultsName { discardIsolatedDefaults(defaultsName, ToolController.defaults) }
        ToolController.defaults = .standard
        ToolController.changeDelay = 0.15
        controller = nil
        window = nil
        files = []
        super.tearDown()
    }

    /// Opens an image and switches the UEFI tool on, waiting for the first parse
    /// — which happens off the main actor — to land.
    private func open(_ bytes: [UInt8]) throws -> MainViewController {
        let url = try tempFile(bytes)
        files.append(url)
        let controller = MainViewController()
        self.controller = controller
        let window = makeTestWindow(width: 1200, height: 700)
        self.window = window
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1200, height: 700))
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        window.layoutIfNeeded()
        controller.tools.activate(UEFIToolModule.identifier, animated: false)
        window.layoutIfNeeded()
        try waitForParse()
        return controller
    }

    /// Waits on the session's own seam rather than on the clock.
    private func waitForParse() throws {
        let session = try XCTUnwrap(controller?.tools.session as? UEFIToolSession)
        let parsed = expectation(description: "the UEFI parse lands")
        session.onDisplay = { _ in parsed.fulfill() }
        wait(for: [parsed], timeout: 5)
        session.onDisplay = nil
        window?.layoutIfNeeded()
    }

    private func session() throws -> UEFIToolSession {
        try XCTUnwrap(controller?.tools.session as? UEFIToolSession)
    }

    /// What a row stands for. The outline holds `UEFITreeRow` items — a place
    /// in the tree, not a node — so reading a row means asking the tree what
    /// is there, the way the panel does.
    private func node(atRow row: Int) throws -> UEFINode {
        let outline = try outline()
        let id = try XCTUnwrap((outline.item(atRow: row) as? UEFITreeRow)?.id,
                               "row \(row) stands for a node")
        let tree = try XCTUnwrap(controller?.windowModel.pane1.uefiState.tree)
        return try XCTUnwrap(tree.node(id), "the tree still has \(id)")
    }

    private func kinds(of outline: NSOutlineView) -> [UEFINodeKind] {
        (0..<outline.numberOfRows).compactMap { try? node(atRow: $0).kind }
    }

    /// Opens a row's branch. The tree materializes it off the main actor, so
    /// this waits on the tree's own callback rather than on the clock, then
    /// lets the outline show what arrived.
    @discardableResult
    private func expandRow(_ row: Int) throws -> NSOutlineView {
        let outline = try outline()
        let id = try node(atRow: row).id
        let tree = try XCTUnwrap(controller?.windowModel.pane1.uefiState.tree)
        let opened = expectation(description: "the branch is materialized")
        tree.expand(id) { _ in opened.fulfill() }
        wait(for: [opened], timeout: 5)
        outline.expandItem(outline.item(atRow: row))
        window?.layoutIfNeeded()
        return outline
    }

    private func outline() throws -> NSOutlineView {
        let panel = try XCTUnwrap(controller?.tools.panel)
        return try XCTUnwrap(descendants(of: panel, NSOutlineView.self).first)
    }

    /// The title row's filter icon, whose menu says what the tree lists.
    private func filterButton(in panel: NSView) throws -> NSButton {
        try XCTUnwrap(descendants(of: panel, NSButton.self).first { $0.toolTip == "Choose what the tree lists" },
                      "the filter icon in the title row")
    }

    /// The panel's title: the summary line leading with `prefix` — the clickable
    /// handle to the root the tree folded into it.
    private func summary(_ panel: NSView, prefix: String) throws -> NSTextField {
        try XCTUnwrap(descendants(of: panel, NSTextField.self).first {
            $0.stringValue.hasPrefix(prefix)
        })
    }

    /// Opening a row is not a reason to move the table. A show that finds the
    /// focus where it already was — which is what a branch opening and the
    /// checksum pass behind it produce — used to scroll the tree back to the
    /// selected row, taking the reader away from whatever they had scrolled to
    /// look at.
    /// A reveal the reader asked for that finds nowhere to land does not leave
    /// its "scroll there anyway" behind for a later show. Left over, it made
    /// the next show that only redrew — a checksum pass, an edit's re-read —
    /// bring the table back to the selection the reader had scrolled away
    /// from.
    func testAnUnansweredRevealLeavesNoScrollBehind() throws {
        _ = try open(UEFITestImage.make())
        let tree = try expandRow(0)
        guard tree.numberOfRows >= 4 else {
            return XCTFail("the premise: rows to scroll past — \(tree.numberOfRows) rows")
        }
        let panel = try XCTUnwrap(controller?.tools.panel)
        let splitter = try XCTUnwrap(descendants(of: panel, ALSplitView.self).first)
        // Selected first: the details under the tree open only for a row.
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        splitter.setDividerPosition(56, at: 0)
        window?.layoutIfNeeded()
        let selected = try node(atRow: 0).id
        // The shows the selection started have had their turn.
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))

        let clip = try XCTUnwrap(tree.enclosingScrollView)
        clip.contentView.scroll(to: NSPoint(x: 0, y: 40))
        clip.reflectScrolledClipView(clip.contentView)
        let away = clip.contentView.bounds.origin.y
        XCTAssertGreaterThan(away, 0, "the premise: scrolled away from the row")

        // Asked to show a row, and nowhere to land: the test image has no ME
        // region, so opening a node onto its ME sub-tree settles on nothing.
        let vc = try XCTUnwrap(session().viewController as? UEFIToolViewController)
        vc.scrollToFocusOnNextShow()
        vc.openMERegion(selected)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))

        // A show that only redraws, with the focus where it was and its
        // details: empty ones would fold the details away and give the tree
        // their height.
        let lazyTree = try XCTUnwrap(controller?.windowModel.pane1.uefiState.tree)
        let shown = UEFINodeDetail(title: "Node", fields: [UEFIDetailField("Size", "0x100")])
        vc.show(image: nil, tree: lazyTree, focus: selected, detail: shown, catalogue: .empty,
                badChecksums: [:], canWrite: false, isBuilding: false, rowsChanged: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        XCTAssertEqual(clip.contentView.bounds.origin.y, away, accuracy: 0.5,
                       "the table stays where the reader scrolled it")
        XCTAssertEqual(tree.selectedRow, 0, "and the selection is where it was")
    }

    func testOpeningARowDoesNotScrollBackToTheSelection() throws {
        _ = try open(UEFITestImage.make())
        let tree = try expandRow(0)
        guard tree.numberOfRows >= 4 else {
            return XCTFail("the premise: rows to scroll past — \(tree.numberOfRows) rows")
        }

        // A short tree pane, so four rows are more than fit. Without that the
        // scroll below is a no-op and nothing could be observed either way.
        // Selected first: the details under the tree open only for a row.
        let panel = try XCTUnwrap(controller?.tools.panel)
        let splitter = try XCTUnwrap(descendants(of: panel, ALSplitView.self).first)
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        splitter.setDividerPosition(56, at: 0)
        window?.layoutIfNeeded()
        let clip = try XCTUnwrap(tree.enclosingScrollView)
        clip.contentView.scroll(to: NSPoint(x: 0, y: 40))
        clip.reflectScrolledClipView(clip.contentView)
        let away = clip.contentView.bounds.origin.y
        XCTAssertGreaterThan(away, 0, "the premise: the tree is scrolled away from the row")

        // The reader's own gesture: open another row, and let the reading it
        // starts land — which is the show that used to bring the table back.
        let session = try session()
        let checked = expectation(description: "the branch's checksums are read")
        checked.assertForOverFulfill = false
        session.onChecksums = { checked.fulfill() }
        try expandRow(1)
        wait(for: [checked], timeout: 5)
        session.onChecksums = nil

        clip.layoutSubtreeIfNeeded()
        // Opening a row shows it and what it holds
        // (`testOpeningARowBringsItsRowsIntoView`): the table moves to the
        // row, not back to the selection at the top.
        // The row opened is whole and below the column header, which lies
        // over the clip's top — so the selected row above it is not what the
        // table came back to. The table moves first and the row opens after,
        // both animated, so the test waits for the row to be open.
        let header = try XCTUnwrap(tree.headerView)
        let headerBottom = header.convert(header.bounds, to: nil).minY
        XCTAssertTrue(pumpUntil(2) { tree.isItemExpanded(tree.item(atRow: 1)) }, "the row opens")
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        let opened = tree.convert(tree.rect(ofRow: 1), to: nil)
        XCTAssertLessThanOrEqual(opened.maxY, headerBottom + 0.5, "the row opened is below the header")
        XCTAssertGreaterThan(tree.convert(tree.rect(ofRow: 0), to: nil).minY, headerBottom - 0.5,
                             "the selection above it is not brought back into view")
        XCTAssertEqual(tree.selectedRow, 0, "and the selection is where it was")
    }

    /// Each click on a row is a step of the window's navigation history:
    /// Back chooses the rows clicked before in reverse order, their zones
    /// drawn again, and Forward walks them the other way. The arrow keys are
    /// not steps.
    func testBackWalksTheRowsClickedInTheTree() throws {
        let controller = try open(UEFITestImage.withTwoVolumes())
        let tree = try outline()
        let pane = controller.windowModel.pane1
        // A test host's window is never key, so a synthetic click selects
        // nothing: the row is chosen as the click would choose it.
        func click(_ row: Int) {
            let clickable = tree as? ToolPanelOutlineView
            XCTAssertNotNil(clickable)
            // A click puts the keyboard in the table before the row is chosen.
            tree.window?.makeFirstResponder(tree)
            clickable?.handlingClick {
                tree.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            followUEFISelection(controller)
        }
        // Read without `node(atRow:)`: the selection is empty for a moment
        // while the table is refreshed, and an unwrap failing inside a poll
        // fails the test even when the poll goes on.
        func chosen() -> String? { (tree.item(atRow: tree.selectedRow) as? UEFITreeRow)?.id.description }
        func zoned() -> String? { pane.zones.focus.flatMap(UEFIPresenter.nodeID(ofZone:))?.description }

        click(0)
        click(1)
        click(0)
        XCTAssertEqual(controller.history.places.backStack.count, 3)

        // The keyboard is somewhere else when Back is pressed: it comes back
        // to the table the steps were made in.
        let hexView = try XCTUnwrap(descendants(of: try XCTUnwrap(window?.contentView), HexView.self).first)
        window?.makeFirstResponder(hexView)
        controller.frontSurface.commands.navigateBack()
        XCTAssertTrue(pumpUntil(2) { chosen() == "0.1" }, "back to the second click's row")
        XCTAssertEqual(zoned(), "0.1", "its zones drawn again")
        XCTAssertTrue(window?.firstResponder === tree, "the table has the keyboard")
        controller.frontSurface.commands.navigateBack()
        XCTAssertTrue(pumpUntil(2) { chosen() == "0.0" })
        XCTAssertEqual(zoned(), "0.0")
        controller.frontSurface.commands.navigateForward()
        XCTAssertTrue(pumpUntil(2) { chosen() == "0.1" })
        XCTAssertEqual(zoned(), "0.1")

        // A selection that moves with no click — an arrow key — is no step.
        let steps = controller.history.places.backStack.count
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        followUEFISelection(controller)
        XCTAssertEqual(chosen(), "0.0")
        XCTAssertEqual(controller.history.places.backStack.count, steps)
    }

    /// The tool closed and opened again on the same file: the places clicked
    /// before still choose their rows and draw their zones.
    func testBackChoosesTheRowAfterTheToolWasClosedAndOpenedAgain() throws {
        try checkTheRowsAfterTheToolWasClosed(walkingWhileClosed: true)
    }

    /// The same with no walk while the tool is closed: Back comes straight to
    /// the rows clicked in the session that was closed.
    func testBackChoosesTheRowClickedBeforeTheToolWasClosed() throws {
        try checkTheRowsAfterTheToolWasClosed(walkingWhileClosed: false)
    }

    /// Three rows clicked, the tool closed and opened again: Back and Forward
    /// still choose the rows, draw their zones and hand the keyboard to the
    /// tree the clicks were made in.
    private func checkTheRowsAfterTheToolWasClosed(walkingWhileClosed: Bool) throws {
        let controller = try open(UEFITestImage.withTwoVolumes())
        let pane = controller.windowModel.pane1
        func click(_ row: Int) throws {
            let tree = try outline()
            tree.window?.makeFirstResponder(tree)
            (tree as? ToolPanelOutlineView)?.handlingClick {
                tree.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            followUEFISelection(controller)
        }
        try click(0)
        try click(1)
        try click(0)

        controller.tools.activate(nil, animated: false)
        if walkingWhileClosed {
            // The places left on the way keep the row they had, and where
            // the keyboard was.
            controller.frontSurface.commands.navigateBack()
            controller.frontSurface.commands.navigateBack()
        }
        controller.tools.activate(UEFIToolModule.identifier, animated: false)
        window?.layoutIfNeeded()
        try waitForParse()

        let tree = try outline()
        let hexView = try XCTUnwrap(descendants(of: try XCTUnwrap(window?.contentView), HexView.self).first)
        func chosen() -> String? { (tree.item(atRow: tree.selectedRow) as? UEFITreeRow)?.id.description }
        func zoned() -> String? { pane.zones.focus.flatMap(UEFIPresenter.nodeID(ofZone:))?.description }
        func step(_ forward: Bool, to row: String, line: UInt = #line) {
            window?.makeFirstResponder(hexView)
            if forward { controller.frontSurface.commands.navigateForward() } else { controller.frontSurface.commands.navigateBack() }
            XCTAssertTrue(pumpUntil(2) { chosen() == row }, "row \(String(describing: chosen()))", line: line)
            XCTAssertEqual(zoned(), row, line: line)
            XCTAssertTrue(window?.firstResponder === tree, "the tree has the keyboard", line: line)
        }
        if walkingWhileClosed {
            step(true, to: "0.1")
            step(true, to: "0.0")
            step(false, to: "0.1")
        } else {
            step(false, to: "0.1")
            step(false, to: "0.0")
            step(true, to: "0.1")
        }
    }

    /// A row the reader opens brings its rows into view — as many as fit, and
    /// never the row itself off the top — including a branch read only now.
    func testOpeningARowBringsItsRowsIntoView() throws {
        _ = try open(UEFITestImage.withTwoVolumes())
        let tree = try outline()
        let panel = try XCTUnwrap(controller?.tools.panel)
        let splitter = try XCTUnwrap(descendants(of: panel, ALSplitView.self).first)
        // A row selected, so the details under the tree are open and the
        // divider set below stays where it is put.
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        // Room under the column header — which lies over the clip's top —
        // for three rows: the two volumes fit, the second one's three rows do
        // not.
        let rowHeight = tree.rect(ofRow: 0).height
        let header = try XCTUnwrap(tree.headerView).frame.height
        let clip = try XCTUnwrap(tree.enclosingScrollView)
        splitter.setDividerPosition(splitter.dividerPosition(at: 0)
                                    - clip.contentView.bounds.height + header + 3 * rowHeight + 2, at: 0)
        window?.layoutIfNeeded()
        func seen() -> NSRange {
            var rect = clip.documentVisibleRect
            rect.origin.y += header
            rect.size.height -= header
            return tree.rows(in: rect)
        }
        XCTAssertEqual(seen().location, 0, "the premise: the top is in view")

        // The second volume, not read yet: opened as a click opens it.
        tree.expandItem(tree.item(atRow: 1))
        XCTAssertTrue(pumpUntil(5) { tree.numberOfRows == 5 }, "\(tree.numberOfRows) rows")
        XCTAssertTrue(pumpUntil(2) { seen().location == 1 && seen().length >= 3 },
                      "the volume at the top, its rows below it: \(seen())")

        // Opened again, read already: the table moves first, and the row
        // opens only once it stands where the rows will be in view — a scroll
        // during the opening's animation tore the rows sliding in.
        tree.collapseItem(tree.item(atRow: 1))
        XCTAssertTrue(pumpUntil(2) { !tree.isItemExpanded(tree.item(atRow: 1)) }, "folded")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        clip.contentView.scroll(to: NSPoint(x: 0, y: -header))
        clip.reflectScrolledClipView(clip.contentView)
        XCTAssertEqual(seen().location, 0, "the premise: back at the top")
        tree.expandItem(tree.item(atRow: 1))
        XCTAssertFalse(tree.isItemExpanded(tree.item(atRow: 1)), "held shut while the table moves")
        XCTAssertTrue(pumpUntil(2) { tree.isItemExpanded(tree.item(atRow: 1)) }, "then opened")
        XCTAssertEqual(seen().location, 1, "the table had moved before the row opened")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        // Down pressed while a row is still opening waits for the row's rows:
        // it lands on the first of them, not on the row past them.
        tree.collapseItem(tree.item(atRow: 1))
        XCTAssertTrue(pumpUntil(2) { !tree.isItemExpanded(tree.item(atRow: 1)) }, "folded")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        clip.contentView.scroll(to: NSPoint(x: 0, y: -header))
        clip.reflectScrolledClipView(clip.contentView)
        tree.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        tree.expandItem(tree.item(atRow: 1))
        XCTAssertFalse(tree.isItemExpanded(tree.item(atRow: 1)), "the premise: still opening")
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        tree.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: down,
            charactersIgnoringModifiers: down, isARepeat: false, keyCode: 125)))
        XCTAssertEqual(tree.selectedRow, 1, "held while the row opens")
        XCTAssertTrue(pumpUntil(2) { tree.selectedRow == 2 }, "then the first of its rows: \(tree.selectedRow)")
        XCTAssertTrue(tree.isItemExpanded(tree.item(atRow: 1)))
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        // Folded again with its rows filling the view: the table would come
        // up short of it. The row folds first, with the table still where it
        // was, and only then does the table scroll up to its new end.
        let before = clip.contentView.bounds.minY
        tree.collapseItem(tree.item(atRow: 1))
        XCTAssertFalse(tree.isItemExpanded(tree.item(atRow: 1)), "folded")
        XCTAssertEqual(clip.contentView.bounds.minY, before, accuracy: 0.5, "the table stays put while it folds")
        XCTAssertTrue(pumpUntil(2) { clip.contentView.bounds.minY < before - 0.5 },
                      "then it scrolls to its new end")
    }

    /// The row the arrows moved to while the large view was out is on screen
    /// when it closes and the table gives the pane its room back.
    func testClosingTheLargeViewKeepsTheSelectedRowInView() throws {
        _ = try open(UEFITestImage.make())
        let tree = try expandRow(0)
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        followUEFISelection(controller)
        let panel = try XCTUnwrap(controller?.tools.panel)
        let splitter = try XCTUnwrap(descendants(of: panel, ALSplitView.self).first)
        let rowHeight = tree.rect(ofRow: 0).height
        let clip = try XCTUnwrap(tree.enclosingScrollView)
        // Room for two of the four rows.
        splitter.setDividerPosition(splitter.dividerPosition(at: 0)
                                    - clip.contentView.bounds.height + 2 * rowHeight + 2, at: 0)
        window?.layoutIfNeeded()
        let pane = try XCTUnwrap(descendants(of: panel, ToolDetailPane.self).first)
        XCTAssertTrue(pumpUntil(2) { pane.detail.hasRows })

        XCTAssertTrue(pane.toggleQuickLook())
        pane.finishTransitionForTesting()
        window?.layoutIfNeeded()
        tree.selectRowIndexes(IndexSet(integer: 3), byExtendingSelection: false)
        followUEFISelection(controller)
        pane.closeQuickLook()
        pane.finishTransitionForTesting()
        window?.layoutIfNeeded()

        XCTAssertTrue(tree.rows(in: clip.documentVisibleRect).contains(3),
                      "the selected row is on screen: \(tree.rows(in: clip.documentVisibleRect))")
    }

    /// Show Descriptor after Unlock FD: the ME Analyzer gives way to the UEFI
    /// Structure on the same file — not on the pane that is active — with the
    /// descriptor chosen and its details large.
    func testShowInStructureOpensTheItemsDetailsLarge() throws {
        let controller = try open(UEFITestImage.make())
        let url = try tempFile(UEFITestImage.intelImage())
        files.append(url)
        let other = controller.windowModel.pane2
        try other.open(url: url)
        controller.apply(mode: .comparison)
        window?.layoutIfNeeded()
        let tools = controller.tools
        tools.activate(MEAToolModule.identifier, animated: false)
        XCTAssertFalse(tools.boundPane === other)

        PaneToolHost(pane: other, owner: controller, tools: tools).showInStructure(at: 0)
        XCTAssertEqual(tools.activeIdentifier, UEFIToolModule.identifier)
        XCTAssertTrue(tools.boundPane === other)
        let pane = try XCTUnwrap(descendants(of: tools.panel, ToolDetailPane.self).first)
        XCTAssertTrue(pumpUntil(5) { pane.isQuickLookShown })
        pane.finishTransitionForTesting()
        window?.layoutIfNeeded()
        let card = try XCTUnwrap(pane.quickLookCardForTesting)
        XCTAssertTrue(shownTexts(card).contains("BIOS access table"), "the descriptor's details")
        pane.closeQuickLook()
        pane.finishTransitionForTesting()
    }

    /// Picking a panel from Tools, the toolbar or its shortcut gives it the
    /// keyboard, so the arrow keys walk its rows at once; None gives it back
    /// to the dump.
    func testThePickedPanelTakesTheKeyboardAndNoneGivesItBack() throws {
        let controller = try open(UEFITestImage.intelImage())
        let window = try XCTUnwrap(controller.view.window)
        controller.tools.activate(nil, animated: false)
        controller.filePaneView(for: controller.windowModel.pane1)?.focusHexView()
        XCTAssertTrue(window.firstResponder is HexView)
        let item = NSMenuItem()
        item.representedObject = UEFIToolModule.identifier
        controller.frontSurface.commands.activateTool(item)
        XCTAssertTrue(pumpUntil(5) {
            (window.firstResponder as? NSTableView)?.isDescendant(of: controller.tools.panel) == true
        }, "the panel's table has the keyboard")

        controller.frontSurface.commands.activateTool(NSMenuItem())
        XCTAssertTrue(window.firstResponder is HexView, "None hands it back to the dump")
    }

    /// Back over Show Descriptor opens the ME Analyzer again, with the large
    /// view still up, and Forward the UEFI Structure. Only over that step: a
    /// tool the user has changed or closed since is left as it is.
    func testBackAfterShowInStructureOpensThePanelItLeft() throws {
        let controller = try open(UEFITestImage.intelImage())
        let tools = controller.tools
        let pane = controller.windowModel.pane1
        let history = controller.history
        let me = MEAToolModule.identifier, uefi = UEFIToolModule.identifier, fit = "dev.maxik.tool.fit"
        func showInStructure() throws {
            tools.activate(me, animated: false)
            PaneToolHost(pane: pane, owner: controller, tools: tools).showInStructure(at: 0)
            XCTAssertEqual(tools.activeIdentifier, uefi)
            let detail = try XCTUnwrap(descendants(of: tools.panel, ToolDetailPane.self).first)
            XCTAssertTrue(pumpUntil(5) { detail.isQuickLookShown })
        }
        func jump(to offset: UInt64) {
            controller.recordJump(in: pane)
            pane.select(range: offset..<(offset + 1))
        }
        func back() -> String? { history.goBack(from: pane); return tools.activeIdentifier }

        try showInStructure()
        let detail = try XCTUnwrap(descendants(of: tools.panel, ToolDetailPane.self).first)
        let card = try XCTUnwrap(detail.quickLookCardForTesting)
        XCTAssertEqual(back(), me)
        XCTAssertTrue(tools.boundPane === pane)
        XCTAssertNil(card.window, "the large view goes with its panel")
        history.goForward(from: pane)
        XCTAssertEqual(tools.activeIdentifier, uefi)
        XCTAssertEqual(back(), me)

        // An ordinary jump between two such steps opens nothing.
        history.removeAll()
        try showInStructure()
        jump(to: 0x40)
        try showInStructure()
        XCTAssertEqual(back(), me, "the second step")
        XCTAssertEqual(back(), me, "the jump: the tool was changed by hand")

        // The same step made twice is one way back.
        history.removeAll()
        try showInStructure()
        try showInStructure()
        XCTAssertEqual(history.places.backStack.count, 1)
        XCTAssertEqual(back(), me)

        // Through the Annotations window, which comes back to the marked place.
        history.removeAll()
        try showInStructure()
        history.arriveFromNotes(at: history.leftPlace(of: pane), back: true)
        XCTAssertEqual(back(), me)

        history.removeAll()
        try showInStructure()
        tools.activate(nil, animated: false)
        XCTAssertNil(back(), "a panel closed by hand stays closed")

        history.removeAll()
        try showInStructure()
        tools.activate(fit, animated: false)
        XCTAssertEqual(back(), fit, "a tool changed from the menu stays")
    }

    /// The large view stands clear of the tool panel — header, table, search
    /// and legend — and what is done in the panel leaves it open: a click on a
    /// row, on a row's triangle, on the filter button.
    func testTheLargeViewStaysClearOfTheToolPanelAndSurvivesWorkInIt() throws {
        _ = try open(UEFITestImage.make())
        let tree = try expandRow(0)
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        followUEFISelection(controller)
        let panel = try XCTUnwrap(controller?.tools.panel)
        let pane = try XCTUnwrap(descendants(of: panel, ToolDetailPane.self).first)
        let window = try XCTUnwrap(self.window)
        XCTAssertTrue(pumpUntil(2) { pane.detail.hasRows })

        XCTAssertTrue(pane.showQuickLook())
        pane.finishTransitionForTesting()
        window.layoutIfNeeded()
        let card = try XCTUnwrap(pane.quickLookCardForTesting)
        let panelFrame = panel.convert(panel.bounds, to: nil)
        XCTAssertGreaterThanOrEqual(card.convert(card.bounds, to: nil).minX, panelFrame.maxX,
                                    "the card does not cover the panel")

        // A click on a row, on its triangle, and on the filter button.
        let row = tree.rect(ofRow: 1)
        let rowPoint = tree.convert(NSPoint(x: row.minX + 60, y: row.midY), to: nil)
        pane.handleClickWhileShown(mouse(.leftMouseDown, at: rowPoint, window: window))
        XCTAssertTrue(pane.isQuickLookShown, "a click on a row")

        let triangle = tree.frameOfOutlineCell(atRow: 0)
        let trianglePoint = tree.convert(NSPoint(x: triangle.midX, y: triangle.midY), to: nil)
        pane.handleClickWhileShown(mouse(.leftMouseDown, at: trianglePoint, window: window))
        XCTAssertTrue(pane.isQuickLookShown, "a click on a triangle")

        let filter = try filterButton(in: panel)
        let filterPoint = filter.convert(NSPoint(x: filter.bounds.midX, y: filter.bounds.midY), to: nil)
        pane.handleClickWhileShown(mouse(.leftMouseDown, at: filterPoint, window: window))
        XCTAssertTrue(pane.isQuickLookShown, "a click on the filter button")

        // Beside the panel and the card, in the gap between them — past the
        // divider's grab, whose press moves it — it still closes.
        let outside = NSPoint(x: panelFrame.maxX + 9, y: panelFrame.midY)
        pane.handleClickWhileShown(mouse(.leftMouseDown, at: outside, window: window))
        XCTAssertFalse(pane.isQuickLookShown, "a click beside both closes it")
        pane.finishTransitionForTesting()
    }

    private func commandC(in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "c",
            charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
    }

    /// ⌘C on text selected in the details copies that text — in the pane and
    /// in the large view — not the dump's bytes.
    /// The detail's name column is sized the way the FIT's and ME's are
    /// (`ToolDetailScroll.showRows`): one column for every row, as wide as
    /// the longest name, never narrower than the shared default and never
    /// wider than half the list. It used to keep the default, so a long name
    /// wrapped here that the other panels showed whole.
    func testTheDetailsNameColumnFitsItsNames() throws {
        _ = try open(UEFITestImage.make())
        let tree = try expandRow(0)
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        followUEFISelection(controller)
        let panel = try XCTUnwrap(controller?.tools.panel)
        let pane = try XCTUnwrap(descendants(of: panel, ToolDetailPane.self).first)
        XCTAssertTrue(pumpUntil(2) { pane.detail.hasRows })
        window?.layoutIfNeeded()

        let list = try XCTUnwrap(descendants(of: pane.detail, ToolFieldList.self).first)
        let rows = descendants(of: list, ToolFieldRow.self)
        XCTAssertFalse(rows.isEmpty, "the node has named rows")
        let widths = Set(rows.map { $0.nameColumnWidth.rounded() })
        XCTAssertEqual(widths.count, 1, "one column for every row: \(widths)")

        let half = (list.frame.width - ToolFieldRow.columnSpacing) / 2
        let expected = min(ToolFieldList.nameWidth(for: rows.map(\.label)), half)
        XCTAssertEqual(try XCTUnwrap(rows.first).nameColumnWidth, expected, accuracy: 1,
                       "as wide as the longest name, up to half the list")
    }

    func testCommandCCopiesTheTextSelectedInTheDetails() throws {
        _ = try open(UEFITestImage.make())
        let tree = try expandRow(0)
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        followUEFISelection(controller)
        let panel = try XCTUnwrap(controller?.tools.panel)
        let pane = try XCTUnwrap(descendants(of: panel, ToolDetailPane.self).first)
        let window = try XCTUnwrap(self.window)
        XCTAssertTrue(pumpUntil(2) { pane.detail.hasRows })
        let saved = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let saved { NSPasteboard.general.setString(saved, forType: .string) }
        }

        for large in [false, true] {
            if large {
                XCTAssertTrue(pane.showQuickLook())
                pane.finishTransitionForTesting()
                window.layoutIfNeeded()
            }
            let rows = try XCTUnwrap(descendants(of: pane.detail, ToolSelectableRows.self).first, "rows, large \(large)")
            window.makeFirstResponder(rows)
            rows.selectAll(nil)
            let expected = try XCTUnwrap(rows.selectedText)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("untouched", forType: .string)

            XCTAssertTrue(window.performKeyEquivalent(with: try commandC(in: window)), "⌘C is answered, large \(large)")
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), expected, "the selected text is copied, large \(large)")

            // The same through the Edit menu's Copy, the standard `copy:`: the
            // rows hold the focus, so they answer it ahead of the dump, and it
            // copies their text.
            let copy = #selector(NSText.copy(_:))
            XCTAssertTrue(window.firstResponder === rows)
            XCTAssertTrue(rows.responds(to: copy), "the rows answer Copy, large \(large)")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("untouched", forType: .string)
            XCTAssertTrue(try XCTUnwrap(window.firstResponder).tryToPerform(copy, with: nil))
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), expected, "the menu copies the text, large \(large)")
        }
        pane.closeQuickLook()
        pane.finishTransitionForTesting()
    }

    /// Moving or resizing the window does not fold the large view: a press on
    /// the title bar or on the window's edge is no click on anything.
    func testMovingOrResizingTheWindowLeavesTheLargeViewOpen() throws {
        _ = try open(UEFITestImage.make())
        let tree = try expandRow(0)
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let panel = try XCTUnwrap(controller?.tools.panel)
        let pane = try XCTUnwrap(descendants(of: panel, ToolDetailPane.self).first)
        let window = try XCTUnwrap(self.window)
        followUEFISelection(controller)
        XCTAssertTrue(pumpUntil(2) { pane.detail.hasRows })
        XCTAssertTrue(pane.showQuickLook())
        pane.finishTransitionForTesting()
        window.layoutIfNeeded()
        let content = try XCTUnwrap(window.contentView)
        let top = content.convert(content.bounds, to: nil).maxY

        pane.handleClickWhileShown(mouse(.leftMouseDown, at: NSPoint(x: 400, y: top + 10), window: window))
        XCTAssertTrue(pane.isQuickLookShown, "a press on the title bar drags the window")
        pane.handleClickWhileShown(mouse(.leftMouseDown, at: NSPoint(x: 2, y: top / 2), window: window))
        XCTAssertTrue(pane.isQuickLookShown, "a press on the left edge resizes it")
        pane.handleClickWhileShown(mouse(.leftMouseDown, at: NSPoint(x: window.frame.width - 2, y: 2), window: window))
        XCTAssertTrue(pane.isQuickLookShown, "and on the corner")
        if let zoom = window.standardWindowButton(.zoomButton) {
            let spot = zoom.convert(NSPoint(x: zoom.bounds.midX, y: zoom.bounds.midY), to: nil)
            pane.handleClickWhileShown(mouse(.leftMouseDown, at: spot, window: window))
            XCTAssertTrue(pane.isQuickLookShown, "the window's own buttons act on the window")
        }

        let outside = NSPoint(x: panel.convert(panel.bounds, to: nil).maxX + 9, y: top / 2)
        pane.handleClickWhileShown(mouse(.leftMouseDown, at: outside, window: window))
        XCTAssertFalse(pane.isQuickLookShown, "a click in the dump still folds it")
        pane.finishTransitionForTesting()
    }

    /// The window resized with the large view out: the card's background and
    /// frame line follow, not only the list inside it — and the card opened
    /// again after the window grew is as big as the window.
    func testTheLargeViewsBackgroundFollowsTheWindow() throws {
        _ = try open(UEFITestImage.make())
        let tree = try expandRow(0)
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let panel = try XCTUnwrap(controller?.tools.panel)
        let pane = try XCTUnwrap(descendants(of: panel, ToolDetailPane.self).first)
        let window = try XCTUnwrap(self.window)
        followUEFISelection(controller)
        XCTAssertTrue(pumpUntil(2) { pane.detail.hasRows })
        XCTAssertTrue(pane.showQuickLook())
        pane.finishTransitionForTesting()
        let card = try XCTUnwrap(pane.quickLookCardForTesting)
        let body = try XCTUnwrap(card.subviews.first)

        for size in [NSSize(width: 1500, height: 900), NSSize(width: 900, height: 550)] {
            window.setContentSize(size)
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertEqual(body.frame.size, card.bounds.size, "the body is as big as the card at \(size)")
            XCTAssertEqual(body.layer?.bounds.size, card.bounds.size, "and so is its layer at \(size)")
            XCTAssertEqual(pane.detail.frame.size, card.bounds.size, "and the list at \(size)")
        }
        // Resized the way the user does it: animated.
        for frame in [NSRect(x: 40, y: 40, width: 1300, height: 800), NSRect(x: 40, y: 40, width: 800, height: 520)] {
            window.setFrame(frame, display: true, animate: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            XCTAssertEqual(pane.detail.frame.size, card.bounds.size, "the list at the animated size \(frame.size)")
            XCTAssertEqual(body.frame.size, card.bounds.size, "the body at the animated size \(frame.size)")
        }
        // The way the user meets it: open, the window grows and the card
        // folds, open again — the list fills the bigger card.
        pane.closeQuickLook()
        pane.finishTransitionForTesting()
        window.setFrame(NSRect(x: 40, y: 40, width: 1500, height: 900), display: true)
        window.layoutIfNeeded()
        XCTAssertTrue(pane.showQuickLook())
        pane.finishTransitionForTesting()
        window.layoutIfNeeded()
        let again = try XCTUnwrap(pane.quickLookCardForTesting)
        XCTAssertEqual(pane.detail.frame.size, again.bounds.size,
                       "the list after the window grew between two openings: \(pane.detail.frame) vs \(again.bounds)")
        pane.closeQuickLook()
        pane.finishTransitionForTesting()
    }

    /// A fragment panel opening folds the large view: the card would stand
    /// over it.
    func testOpeningAFragmentPanelFoldsTheLargeView() throws {
        let controller = try open(UEFITestImage.make())
        let tree = try outline()
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        followUEFISelection(controller)
        let panel = try XCTUnwrap(controller.tools.panel)
        let pane = try XCTUnwrap(descendants(of: panel, ToolDetailPane.self).first)
        XCTAssertTrue(pumpUntil(2) { pane.detail.hasRows })
        XCTAssertTrue(pane.showQuickLook())
        pane.finishTransitionForTesting()

        try session().openNodeInPanel(for: try node(atRow: 0).id, body: true)
        XCTAssertTrue(pumpUntil(2) { controller.fragments.expanded != nil }, "the panel is raised")
        XCTAssertFalse(pane.isQuickLookShown, "and the large view is folded")
        pane.finishTransitionForTesting()
        if let id = controller.fragments.expanded { controller.fragments.close(id, animated: false) }
    }

    /// Opening a row does not widen the tree past its scroll view: the
    /// indentation comes out of the Name column, so the inset style's margins
    /// and rounded selection stay on screen.
    func testOpeningARowKeepsTheTreeInsideItsScrollView() throws {
        _ = try open(UEFITestImage.make())
        let tree = try expandRow(0)
        XCTAssertGreaterThan(tree.numberOfRows, 1, "the premise: a row is open")
        let clip = try XCTUnwrap(tree.enclosingScrollView?.contentView.bounds.width)
        XCTAssertLessThanOrEqual(tree.frame.width, clip + 0.5, "tree \(tree.frame.width), clip \(clip)")
    }

    /// Empty padding is left out of the tree until the reader asks for it, in
    /// the filter menu under the icon in the panel's title row — left of the
    /// reveal button — and the choice is remembered.
    func testEmptyPaddingIsListedOnlyWhenAskedFor() throws {
        ToolPanelFont.defaults.removeObject(forKey: Self.showsEmptyPaddingKey)
        _ = try open(UEFITestImage.withTrailingPadding())
        let tree = try outline()
        XCTAssertEqual(kinds(of: tree), [.volume], "the trailing erased padding is not listed")

        let panel = try XCTUnwrap(controller?.tools.panel)
        let filter = try filterButton(in: panel)
        let reveal = try XCTUnwrap(descendants(of: panel, NSButton.self).first {
            $0.toolTip == "Show the node under the caret in the tree"
        })
        let inPanel = { (view: NSView) in view.convert(view.bounds, to: panel) }
        XCTAssertLessThan(inPanel(filter).maxX, inPanel(reveal).minX, "left of the reveal button")
        XCTAssertEqual(inPanel(filter).midY, inPanel(reveal).midY, accuracy: 3, "on the title row")
        XCTAssertFalse(descendants(of: panel, NSButton.self).contains { $0.title == "Show Empty Padding" },
                       "a menu item, not a checkbox taking the title row's width")
        let menu = try XCTUnwrap(filter.menu)
        let item = try XCTUnwrap(menu.items.firstIndex { $0.title == "Show Empty Padding" })
        XCTAssertEqual(menu.items[item].state, .off)
        XCTAssertEqual(filter.contentTintColor, .secondaryLabelColor, "the tree lists what it lists by default")

        menu.performActionForItem(at: item)
        window?.layoutIfNeeded()

        XCTAssertEqual(kinds(of: tree), [.volume, .padding])
        XCTAssertEqual(menu.items[item].state, .on)
        XCTAssertEqual(filter.contentTintColor, .controlAccentColor, "the icon says the tree lists more")
        XCTAssertEqual(ToolPanelFont.defaults.bool(forKey: Self.showsEmptyPaddingKey), true, "remembered")
    }

    /// A caret in padding the tree hides used to reveal nothing, without a
    /// word. It asks whether to show the padding; yes shows it and selects it,
    /// no leaves the tree as it was.
    func testRevealingHiddenEmptyPaddingOffersToShowIt() throws {
        ToolPanelFont.defaults.removeObject(forKey: Self.showsEmptyPaddingKey)
        let controller = try open(UEFITestImage.withTrailingPadding())
        let tree = try outline()
        let pane = controller.windowModel.pane1
        let end = UEFITestImage.make().count
        var asked = 0
        var reply: ((Bool) -> Void)?
        try session().emptyPaddingQuestionForTesting = { answer in asked += 1; reply = answer }

        pane.moveCaret(to: UInt64(end + 0x10))
        try session().revealNodeAtCaret()
        XCTAssertTrue(pumpUntil(5) { asked == 1 }, "the reader is asked")
        reply?(false)
        XCTAssertEqual(kinds(of: tree), [.volume], "declined: nothing changes")

        try session().revealNodeAtCaret()
        XCTAssertTrue(pumpUntil(5) { asked == 2 })
        reply?(true)
        XCTAssertTrue(pumpUntil(5) { tree.selectedRow >= 0 }, "the padding row is selected")
        XCTAssertEqual(kinds(of: tree), [.volume, .padding])
        XCTAssertEqual(try node(atRow: tree.selectedRow).kind, .padding)
    }

    /// **Show DMI Area** is in the title row only on an image whose identity
    /// store the tree reads, and a click selects the store's row — opening
    /// the branches on the way — and moves the dump to its bytes.
    func testTheDMIButtonGoesToTheStore() throws {
        let controller = try open(LenovoTestImage.make())
        let vc = try XCTUnwrap(session().viewController as? UEFIToolViewController)
        XCTAssertTrue(pumpUntil(5) { vc.isDMIButtonShownForTesting }, "the image has a store")
        XCTAssertEqual(vc.dmiButtonTitleForTesting, "Lenovo DMI", "the button says whose store it is")

        vc.clickDMIButtonForTesting()
        let tree = try outline()
        XCTAssertTrue(pumpUntil(5) {
            tree.selectedRow >= 0 && (try? self.node(atRow: tree.selectedRow))?.kind == .lenovoDMIStore
        }, "the store's row is selected")
        let zones = controller.windowModel.pane1.zones
        XCTAssertEqual(zones.zones.first { $0.id == zones.focus }?.range,
                       UInt64(LenovoTestImage.area)..<UInt64(LenovoTestImage.area + 0x4000),
                       "the dump is given the store to show")
    }

    /// A link in the details goes where a click in the tree would: the
    /// linked row is opened and selected in the tree, and the dump's zone is
    /// that row's — not the row the link was clicked from.
    func testALinkInTheDetailsSelectsItsRowInTheTree() throws {
        let controller = try open(LenovoTestImage.make())
        let vc = try XCTUnwrap(session().viewController as? UEFIToolViewController)
        let panel = try XCTUnwrap(controller.tools.panel)
        XCTAssertTrue(pumpUntil(5) { vc.isDMIButtonShownForTesting }, "the image has a store")
        vc.clickDMIButtonForTesting()
        let tree = try outline()
        XCTAssertTrue(pumpUntil(5) {
            tree.selectedRow >= 0 && (try? self.node(atRow: tree.selectedRow))?.kind == .lenovoDMIStore
        }, "the store's row is selected")
        window?.layoutIfNeeded()

        let link = try XCTUnwrap(descendants(of: panel, DetailTableRow.self).first { $0.target != nil },
                                 "Entries in use links its entries")
        // By its words: the row holds the panel's own target, and the app's
        // copy of UEFITool is not this bundle's, so a cast to
        // `UEFIDetailTarget` always fails here — do not put one back.
        let target = String(describing: try XCTUnwrap(link.target))
        XCTAssertTrue(target.hasPrefix("node("), target)
        let zone = try XCTUnwrap(link.linkZone)
        XCTAssertTrue(link.follow(at: NSPoint(x: zone.midX, y: zone.midY)))
        XCTAssertTrue(pumpUntil(5) {
            tree.selectedRow >= 0
                && (try? self.node(atRow: tree.selectedRow)).map { "node(\($0.id))" } == target
        }, "the linked entry's row is selected in the tree")
        let entry = try node(atRow: tree.selectedRow)
        XCTAssertEqual(entry.kind, .lenvEntry)
        let zones = controller.windowModel.pane1.zones
        let focused = try XCTUnwrap(zones.zones.first { $0.id == zones.focus }?.range)
        XCTAssertTrue(focused.lowerBound >= entry.range.lowerBound && focused.upperBound <= entry.range.upperBound
                      || focused == entry.header.lowerBound..<entry.range.upperBound,
                      "the dump outlines the entry the tree selects: \(focused) for \(entry.range)")
    }

    /// Every UEFI row's menu offers Copy Name, which puts the name the row
    /// reads on the pasteboard; and the panel wears the app's server sign
    /// after the image's name.
    func testCopyNameCopiesTheRowsNameAndTheTitleWearsTheServerSign() throws {
        let controller = try open(LenovoTestImage.make())
        let vc = try XCTUnwrap(session().viewController as? UEFIToolViewController)
        let tree = try XCTUnwrap(controller.windowModel.pane1.uefiState.tree)
        var chain: [UEFINode] = []
        let reached = expectation(description: "the way to block 2's serial is opened")
        tree.materialize(containing: UInt64(LenovoTestImage.serialInBlock2)) { chain = $0; reached.fulfill() }
        wait(for: [reached], timeout: 5)
        let store = try XCTUnwrap(chain.first { $0.kind == .lenovoDMIStore })

        let menu = vc.treeMenuForTesting(store.id)
        let copy = try XCTUnwrap(menu.first { $0.title == "Copy Name" }, "\(menu.map(\.title))")
        let name = try XCTUnwrap(vc.rowNameForTesting(store.id))
        XCTAssertFalse(name.isEmpty)
        let pasteboard = NSPasteboard.general
        let kept = pasteboard.string(forType: .string)
        defer {
            pasteboard.clearContents()
            if let kept { pasteboard.setString(kept, forType: .string) }
        }
        pasteboard.clearContents()
        let action = try XCTUnwrap(copy.action)
        XCTAssertTrue(NSApp.sendAction(action, to: copy.target, from: copy))
        XCTAssertEqual(pasteboard.string(forType: .string), name)
    }

    /// The tree's menu starts with what a double click on the row opens, and
    /// on a block stored encoded tells the bytes as stored from the block
    /// decoded.
    func testTheMenuStartsWithWhatADoubleClickOpens() throws {
        let controller = try open(LenovoTestImage.make())
        let vc = try XCTUnwrap(session().viewController as? UEFIToolViewController)
        let tree = try XCTUnwrap(controller.windowModel.pane1.uefiState.tree)
        var chain: [UEFINode] = []
        let reached = expectation(description: "the way to block 2's serial is opened")
        tree.materialize(containing: UInt64(LenovoTestImage.serialInBlock2)) { chain = $0; reached.fulfill() }
        wait(for: [reached], timeout: 5)
        let block = try XCTUnwrap(chain.last { $0.kind == .lenvBlock })
        let entry = try XCTUnwrap(chain.last { $0.kind == .lenvEntry })

        let blockMenu = vc.nodeMenuTitlesForTesting(block.id)
        XCTAssertEqual(blockMenu.first, "Open Decoded “\(block.name)”", "\(blockMenu)")
        XCTAssertTrue(blockMenu.contains("Open Encoded “\(block.name)”"), "\(blockMenu)")
        XCTAssertFalse(blockMenu.contains("Open “\(block.name)”"), "no item that only says Open: \(blockMenu)")
        let entryMenu = vc.nodeMenuTitlesForTesting(entry.id)
        XCTAssertEqual(entryMenu.first, "Open Decoded “\(entry.name)”", "\(entryMenu)")

        let store = try XCTUnwrap(chain.first { $0.kind == .lenovoDMIStore })
        XCTAssertEqual(vc.nodeMenuTitlesForTesting(store.id).first, "Open “\(store.name)”",
                       "a node with rows opens whole, and that comes first")

        // In the block opened decoded there is nothing to decode: an entry's
        // menu opens the entry, and that is what comes first.
        try session().openDecodedBlock(for: entry.id)
        let id = try XCTUnwrap(controller.fragments.expanded)
        let part = try XCTUnwrap(controller.fragments.pane(id))
        let partSession = try XCTUnwrap(controller.fragments.surface(id)?.tools.session as? UEFIToolSession)
        let partVC = try XCTUnwrap(partSession.viewController as? UEFIToolViewController)
        var partEntry: UEFINode?
        XCTAssertTrue(pumpUntil(5) {
            partEntry = part.uefiState.tree?.image().allNodes.first { $0.kind == .lenvEntry && $0.name == entry.name }
            return partEntry != nil
        })
        let partMenu = partVC.nodeMenuTitlesForTesting(try XCTUnwrap(partEntry).id)
        XCTAssertEqual(partMenu.first, "Open Body of “\(entry.name)”", "\(partMenu)")
        XCTAssertFalse(partMenu.contains { $0.contains("Decoded") || $0.contains(" in “") }, "\(partMenu)")
    }

    /// An entry of a LENV block opens the block decoded on that entry: the
    /// panel's tree opens to the entry's row and selects it, and the panel's
    /// dump outlines the entry.
    func testAnEntryOpensItsBlockOnTheEntry() throws {
        let controller = try open(LenovoTestImage.make())
        let tree = try XCTUnwrap(controller.windowModel.pane1.uefiState.tree)
        var entry: UEFINode?
        let reached = expectation(description: "the way to block 2's serial is opened")
        tree.materialize(containing: UInt64(LenovoTestImage.serialInBlock2)) { chain in
            entry = chain.last { $0.kind == .lenvEntry }
            reached.fulfill()
        }
        wait(for: [reached], timeout: 5)
        let opened = try XCTUnwrap(entry)
        let blockStart = UInt64(LenovoTestImage.area + 0x3000)
        try session().openNodeContent(for: opened.id)

        let id = try XCTUnwrap(controller.fragments.expanded, "the block opens in a panel")
        let part = try XCTUnwrap(controller.fragments.pane(id))
        let surface = try XCTUnwrap(controller.fragments.surface(id))
        let outline = try XCTUnwrap(descendants(of: surface.tools.panel, NSOutlineView.self).first)
        func selected() -> UEFINode? {
            guard outline.selectedRow >= 0, let row = outline.item(atRow: outline.selectedRow) as? UEFITreeRow
            else { return nil }
            return part.uefiState.tree?.node(row.id)
        }
        XCTAssertTrue(pumpUntil(5) {
            selected()?.kind == .lenvEntry && selected()?.header.lowerBound == opened.header.lowerBound - blockStart
        }, "the panel's tree is open to the entry and selects it: \(String(describing: selected()))")
        let shown = try XCTUnwrap(selected())
        let zones = part.zones
        let focused = try XCTUnwrap(zones.zones.first { $0.id == zones.focus }?.range, "a zone is in focus")
        XCTAssertTrue(focused.lowerBound >= shown.header.lowerBound && focused.upperBound <= shown.range.upperBound,
                      "the panel's dump outlines the entry: \(focused) for \(shown.header)..\(shown.range)")
    }

    /// A LENV block opens in the clear in a fragment panel; a value typed
    /// there goes back into the dump encoded, with a checksum that adds up.
    func testADecodedBlockGoesBackEncoded() throws {
        let controller = try open(LenovoTestImage.make())
        let tree = try XCTUnwrap(controller.windowModel.pane1.uefiState.tree)
        let block2 = UInt64(LenovoTestImage.area + 0x3000)
        var row: UEFINode?
        let reached = expectation(description: "the way to block 2 is opened")
        tree.materialize(containing: block2) { chain in
            row = chain.last { $0.kind == .lenvBlock }
            reached.fulfill()
        }
        wait(for: [reached], timeout: 5)
        try session().openDecodedBlock(for: try XCTUnwrap(row?.id))
        let id = try XCTUnwrap(controller.fragments.expanded, "the block opens in a panel")
        let part = try XCTUnwrap(controller.fragments.pane(id))
        let value = 0x10 + 0x18
        XCTAssertEqual(try part.document?.read(at: UInt64(value), length: 8), Array("PF0TEST1".utf8),
                       "the panel holds the block in the clear")

        // `P` → `Q`, typed in the clear.
        part.moveCaret(to: UInt64(value))
        part.typeHexNibble(0x5)
        part.typeHexNibble(0x1)
        controller.performUpdateInParent(of: part)

        let dump = try XCTUnwrap(controller.windowModel.pane1.document)
        let stored = try dump.read(at: UInt64(LenovoTestImage.serialInBlock2), length: 1)
        XCTAssertEqual(stored, [UInt8(ascii: "Q") ^ LenovoTestImage.key], "the dump holds it encoded")
        let block = LENVBlock(offset: block2, stored: try dump.read(at: block2, length: 0x1000))
        XCTAssertTrue(block.checksumIsValid, "encoded again, with its checksum recomputed")
    }

    /// A double click on an entry of a LENV block opens the block decoded,
    /// not the entry's encoded bytes.
    func testADoubleClickOnALENVEntryOpensItsBlockDecoded() throws {
        let controller = try open(LenovoTestImage.make())
        let tree = try XCTUnwrap(controller.windowModel.pane1.uefiState.tree)
        var entry: UEFINode?
        let reached = expectation(description: "the way to the entry is opened")
        tree.materialize(containing: UInt64(LenovoTestImage.serialInBlock2)) { chain in
            entry = chain.last { $0.kind == .lenvEntry }
            reached.fulfill()
        }
        wait(for: [reached], timeout: 5)
        try session().openNodeContent(for: try XCTUnwrap(entry?.id))
        let id = try XCTUnwrap(controller.fragments.expanded, "the block opens in a panel")
        let part = try XCTUnwrap(controller.fragments.pane(id))
        XCTAssertEqual(part.document?.size, 0x1000, "the whole block")
        XCTAssertEqual(try part.document?.read(at: 0x10 + 0x18, length: 8), Array("PF0TEST1".utf8),
                       "decoded")
    }

    /// An image with no store has no button: one that could only say "none
    /// here" would be on every dump of every other board.
    func testWithoutAStoreThereIsNoDMIButton() throws {
        _ = try open(UEFITestImage.make())
        let vc = try XCTUnwrap(session().viewController as? UEFIToolViewController)
        let tree = try XCTUnwrap(controller?.windowModel.pane1.uefiState.tree)
        XCTAssertTrue(pumpUntil(5) { tree.dmiStores != nil }, "the image has been searched")
        XCTAssertFalse(vc.isDMIButtonShownForTesting)
    }

    /// Another file opened into the pane is another tree to read: until it is
    /// there the panel shows none — not the last file's rows, nor the detail
    /// of the row that was selected in it — and the selection does not carry
    /// over to whatever node the new file has at the same place.
    func testAnotherFileShowsNothingOfTheLastOne() throws {
        let controller = try open(UEFITestImage.make())
        let tree = try outline()
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        let panel = try XCTUnwrap(controller.tools.panel)
        let texts = { self.shownTexts(panel) }
        XCTAssertTrue(texts().contains("Volume"), "the premise: the first file's volume is selected")

        // No volume in it: whatever the panel shows of a volume is the last file's.
        let other = try tempFile([UInt8](repeating: 0xAA, count: 0x2000))
        files.append(other)
        let parsed = expectation(description: "the other file's tree lands")
        try session().onDisplay = { _ in parsed.fulfill() }
        try controller.windowModel.pane1.open(url: other)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        window?.layoutIfNeeded()
        XCTAssertFalse(texts().contains("Volume"), "no row or detail of the last file: \(texts())")

        wait(for: [parsed], timeout: 5)
        try session().onDisplay = nil
        window?.layoutIfNeeded()
        XCTAssertFalse(texts().contains("Volume"), "\(texts())")
        XCTAssertEqual(tree.selectedRow, -1, "nothing selected, as on a first open")
    }

    /// It is in the shipping app, not only in the tests.
    func testTheAppShipsIt() {
        XCTAssertTrue(
            ToolRegistry.builtIn.contains { $0.identifier == UEFIToolModule.identifier },
            "the registry ships the UEFI Structure tool"
        )
    }

    /// A parse that has landed but a node nobody has chosen yet draws nothing:
    /// the map is empty, and that is the honest state.
    func testNothingSelectedDrawsNoZone() throws {
        _ = try open(UEFITestImage.make())
        XCTAssertTrue(controller?.windowModel.pane1.zones.zones.isEmpty ?? false,
                      "no selection means no zone")
    }

    /// The tree the parser built is the tree the outline shows, and picking a
    /// node publishes that node and what is inside it — the node's whole range
    /// and its body — with the body in focus. Nothing else: not its header as
    /// a zone of its own, not its children, not its neighbours.
    func testSelectingANodePublishesItsBody() throws {
        let controller = try open(UEFITestImage.make())
        let outline = try outline()

        // The volume is the one root of the whole file and keeps its row; its
        // files are not read until something opens it.
        XCTAssertEqual(outline.numberOfRows, 1, "only the top level is read")
        XCTAssertEqual(outline.selectedRow, -1, "nothing chosen yet")

        // Opened, it shows the file, the padding that aligns it and the free
        // space — and the file is the first of them.
        try expandRow(0)
        XCTAssertEqual(outline.numberOfRows, 4, "the volume and its three children")
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        followUEFISelection(controller)

        // The file is 0x48..<0x8C: a 0x18-byte FFS header, then its sections.
        let zones = controller.windowModel.pane1.zones
        XCTAssertEqual(zones.zones.map(\.id), ["0.0", "0.0#body"])
        XCTAssertEqual(zones.zones.map(\.range), [0x48..<0x8C, 0x60..<0x8C])
        XCTAssertEqual(zones.focus, "0.0#body",
                       "the body is what the node holds — that is the one drawn "
                       + "as the focus")
    }

    /// A selection is the table's alone: what it drives — the detail, the
    /// dump — follows when the run loop comes round, to the row the table is
    /// on then, so a key held down never waits on them.
    func testWhatASelectionDrivesFollowsAfterTheTableMoves() throws {
        let controller = try open(UEFITestImage.make())
        let outline = try expandRow(0)
        let before = controller.windowModel.pane1.zones.focus
        let cell = outline.view(atColumn: 0, row: 0, makeIfNecessary: false)
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        XCTAssertEqual(controller.windowModel.pane1.zones.focus, before, "not inside the selection")
        XCTAssertTrue(pumpUntil(1) { controller.windowModel.pane1.zones.focus == "0.0#body" },
                      "a click is followed on the next turn")
        XCTAssertTrue(outline.view(atColumn: 0, row: 0, makeIfNecessary: false) === cell,
                      "a new focus alone reloads no row of the table")
        // The table settled after the follow-up's refresh: a key pressed
        // while it is still changing waits for it.
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let window = try XCTUnwrap(self.window)
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let key = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: down,
            charactersIgnoringModifiers: down, isARepeat: false, keyCode: 125))
        outline.keyDown(with: key)
        XCTAssertEqual(outline.selectedRow, 2, "the table moves at once")
        XCTAssertEqual(controller.windowModel.pane1.zones.focus, "0.0#body", "the dump not inside the key")
        // A second step before the run loop came round: the follow-up that
        // runs draws the row the table is on, not the one it passed.
        outline.keyDown(with: key)
        XCTAssertEqual(outline.selectedRow, 3)
        let last = try node(atRow: 3).id.description
        XCTAssertTrue(pumpUntil(1) { controller.windowModel.pane1.zones.focus?.hasPrefix(last) == true },
                      "the dump follows on the next turn, to the latest row: "
                      + "\(String(describing: controller.windowModel.pane1.zones.focus))")
    }

    /// The trip back: picking a zone in the dump brings its row to the front
    /// of the tree. The bytes are selected by the host; the row is the half
    /// only the tool-module can do.
    ///
    /// A byte now sits in two of the node's zones — the node and the part it
    /// fell in — so the menu offers both, innermost first, and either of them
    /// leads to the same row.
    func testPickingAZoneInTheDumpSelectsItsRow() throws {
        let controller = try open(UEFITestImage.make())
        let outline = try outline()
        let pane = controller.windowModel.pane1

        // Publish the file's zones by selecting it — the file is the volume's
        // first child, so the volume is opened first — then pick one back in
        // the dump the way the right-click menu does.
        try expandRow(0)
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        followUEFISelection(controller)

        // 0x60 is the first byte of the file's body (the file is 0x48..<0x8C).
        let menu = controller.menus.makeOffsetMenu(for: pane, offset: 0x60)
        let parent = try XCTUnwrap(menu.items.first { $0.title == "Select Zone" })
        let submenu = try XCTUnwrap(parent.submenu, "two zones cover the byte")
        XCTAssertEqual(submenu.items.map(\.title), ["MyDriver body", "MyDriver"],
                       "the innermost zone is offered first")

        controller.menus.selectZone(submenu.items[0])
        XCTAssertEqual(pane.zones.focus, "0.0#body")
        XCTAssertEqual(outline.selectedRow, 1)
        var selection = pane.hexSelection()
        XCTAssertEqual(selection.start..<selection.end, 0x60..<0x8C,
                       "the body's bytes, not the whole file's")

        // The node's own zone from the same menu: the same row, the whole of it.
        controller.menus.selectZone(submenu.items[1])
        XCTAssertEqual(outline.selectedRow, 1)
        selection = pane.hexSelection()
        XCTAssertEqual(selection.start..<selection.end, 0x48..<0x8C)
    }

    /// The title-row button's half of the trip the zone menu makes the other
    /// way: a caret deep in the dump brings the node that owns that byte to the
    /// front of the tree. No zone needs to have been published first — the
    /// caret can sit in a node the panel is not showing at all.
    func testRevealingTheNodeUnderTheCaretSelectsItsRow() throws {
        let controller = try open(UEFITestImage.make())
        let outline = try outline()
        let pane = controller.windowModel.pane1

        XCTAssertEqual(outline.selectedRow, -1, "nothing chosen before the reveal")

        // 0x4A is inside the file's own header (0x48..<0x60): no child of the
        // file begins before its body at 0x60, so the innermost node over it is
        // the file itself.
        pane.moveCaret(to: 0x4A)
        try session().revealNodeAtCaret()

        // The branch the caret sits in may not have been read yet, and the row
        // it opens into is animated in behind whatever the table is doing — so
        // this waits for the panel to settle rather than for the call to
        // return.
        XCTAssertTrue(pumpUntil(5) { outline.selectedRow >= 0 },
                      "the reveal selected a row")
        XCTAssertEqual(try node(atRow: outline.selectedRow).id.description, "0.0",
                       "the file under the caret is the row shown")
    }

    /// A reveal of the row that is the selection already still brings it on
    /// screen: the reader scrolled the table away from it and pressed the
    /// button to be shown it. Only the panel's own shows of its focus — after
    /// a branch opens, a checksum pass — leave the table where it is.
    func testRevealingTheSelectedRowScrollsItBackIntoView() throws {
        let controller = try open(UEFITestImage.make())
        let tree = try outline()
        controller.windowModel.pane1.moveCaret(to: 0x4A)
        try session().revealNodeAtCaret()
        XCTAssertTrue(pumpUntil(5) { tree.selectedRow >= 0 }, "the reveal selected a row")
        let selected = tree.selectedRow
        XCTAssertGreaterThan(tree.numberOfRows, 2, "the premise: rows to scroll past")

        let panel = try XCTUnwrap(controller.tools.panel)
        let splitter = try XCTUnwrap(descendants(of: panel, ALSplitView.self).first)
        let clip = try XCTUnwrap(tree.enclosingScrollView)
        let rowHeight = tree.rect(ofRow: 0).height
        let header = try XCTUnwrap(tree.headerView).frame.height
        // Room for one row under the column header.
        splitter.setDividerPosition(splitter.dividerPosition(at: 0)
                                    - clip.contentView.bounds.height + header + rowHeight + 2, at: 0)
        window?.layoutIfNeeded()
        func seen() -> NSRange {
            var rect = clip.documentVisibleRect
            rect.origin.y += header
            rect.size.height -= header
            return tree.rows(in: rect)
        }
        let away = selected == 0 ? tree.numberOfRows - 1 : 0
        tree.scrollRowToVisible(away)
        XCTAssertFalse(NSLocationInRange(selected, seen()), "the premise: scrolled away: \(seen())")

        try session().revealNodeAtCaret()
        XCTAssertTrue(pumpUntil(5) { NSLocationInRange(selected, seen()) },
                      "the selected row is on screen again: \(seen())")
        XCTAssertEqual(tree.selectedRow, selected)
    }

    /// The same reveal into a branch that has already been read.
    ///
    /// Nothing is left to read there, so nothing else will redraw the table
    /// afterwards — which makes this the case that says whether the reveal
    /// selects the row *itself*. It opens the row and then selects it, and a
    /// selection made before the opening has had its turn selects nothing.
    /// The item the open tool-module adds to the dump's menu: one item named
    /// after it, with its commands in a submenu.
    private func toolItem(in menu: NSMenu) throws -> NSMenuItem {
        try XCTUnwrap(menu.items.first { $0.title == "UEFI Structure" }, "the panel's item in the dump's menu")
    }

    /// Right-click a byte, UEFI Structure ▸ Show in Tree: the row shown is the
    /// node holding the byte that was clicked, wherever the caret is.
    func testTheDumpsMenuShowsTheClickedBytesNodeInTheTree() throws {
        let controller = try open(UEFITestImage.make())
        let outline = try outline()
        let pane = controller.windowModel.pane1
        pane.moveCaret(to: 0x800)

        let menu = controller.menus.makeOffsetMenu(for: pane, offset: 0x4A)
        let show = try XCTUnwrap(try toolItem(in: menu).submenu?.items.first)
        XCTAssertEqual(show.title, "Show in Tree")
        XCTAssertTrue(controller.validateMenuItem(show))
        controller.menus.performToolDumpAction(show)

        XCTAssertTrue(pumpUntil(5) { outline.selectedRow >= 0 }, "the command selected a row")
        XCTAssertEqual(try node(atRow: outline.selectedRow).id.description, "0.0",
                       "the file holding the clicked byte, not the caret's")
    }

    /// With no tool-module open the dump's menu has nothing of one in it.
    func testWithoutAToolTheDumpsMenuOffersNoToolItem() throws {
        let controller = try open(UEFITestImage.make())
        controller.tools.activate(nil, animated: false)
        let menu = controller.menus.makeOffsetMenu(for: controller.windowModel.pane1, offset: 0x4A)
        XCTAssertFalse(menu.items.contains { $0.title == "UEFI Structure" })
    }

    func testRevealingIntoAnAlreadyReadBranchStillSelectsItsRow() throws {
        let controller = try open(UEFITestImage.make())
        let outline = try outline()
        let pane = controller.windowModel.pane1

        // Read the branch *and* let the checksum pass it starts land, so
        // there is nothing left in flight that would redraw the table after
        // the reveal and select the row on its behalf.
        let panel = try session()
        let checked = expectation(description: "the branch's checksums are read")
        checked.assertForOverFulfill = false
        panel.onChecksums = { checked.fulfill() }
        try expandRow(0)
        wait(for: [checked], timeout: 5)
        panel.onChecksums = nil

        outline.collapseItem(outline.item(atRow: 0))
        window?.layoutIfNeeded()
        XCTAssertEqual(outline.numberOfRows, 1, "the volume alone again")

        pane.moveCaret(to: 0x4A)
        try session().revealNodeAtCaret()

        // As soon as the rows it opened are there, the row is selected: the
        // selection happens inside the same change to the table, not in some
        // later redraw that happens to come along.
        XCTAssertTrue(pumpUntil(5) { outline.numberOfRows == 4 },
                      "the reveal opened the tree to the file")
        XCTAssertEqual(try node(atRow: outline.selectedRow).id.description, "0.0",
                       "and selected it in the same breath")
    }

    /// Revealing answers with the tree and nothing else: the dump is where the
    /// user is standing, so a selection's start picks the node but the
    /// published zones and the selection itself are left exactly as they were —
    /// no republish scrolls the caret away from the byte it asked about.
    func testRevealingUnderASelectionLeavesTheDumpAlone() throws {
        let controller = try open(UEFITestImage.make())
        let outline = try outline()
        let pane = controller.windowModel.pane1

        XCTAssertTrue(pane.zones.zones.isEmpty, "the parse publishes nothing yet")
        pane.select(range: 0x4A..<0x4C)
        try session().revealNodeAtCaret()

        XCTAssertTrue(pumpUntil(5) { outline.selectedRow >= 0 },
                      "the reveal selected a row")
        XCTAssertEqual(try node(atRow: outline.selectedRow).id.description, "0.0",
                       "the node under the selection's start is shown")
        // The dump has not moved: the map is still empty and the bytes the
        // reveal read from are still the ones selected.
        XCTAssertTrue(pane.zones.zones.isEmpty, "no zone was published")
        XCTAssertEqual(pane.zones.focus, nil)
        let selection = pane.hexSelection()
        XCTAssertEqual(selection.start..<selection.end, 0x4A..<0x4C,
                       "the selection the reveal answered is untouched")
    }

    /// After a reveal the row it chose is selected but its zone is not
    /// published — that is the reveal's point. A normal click on that row is
    /// how the user then asks for the zone, and it has to work exactly like a
    /// click that moved the selection would: publishing the row's zone. AppKit
    /// reports only selection *changes*, and this click changes none, so the
    /// outline itself notices it.
    func testAClickOnTheRowARevealChosePublishesItsZone() throws {
        let controller = try open(UEFITestImage.make())
        let outline = try outline()
        let pane = controller.windowModel.pane1
        let window = try XCTUnwrap(self.window)

        pane.moveCaret(to: 0x4A)
        try session().revealNodeAtCaret()
        XCTAssertTrue(pumpUntil(5) { outline.selectedRow >= 0 },
                      "the reveal selected a row")
        XCTAssertEqual(try node(atRow: outline.selectedRow).id.description, "0.0",
                       "the reveal chose the file's row")
        XCTAssertTrue(pane.zones.zones.isEmpty, "a reveal publishes nothing")

        // A real click on the selected row — inside the name column, past the
        // disclosure triangle, so the mouse down is not the fold/unfold click.
        let rect = outline.rect(ofRow: outline.selectedRow)
        let point = outline.convert(NSPoint(x: rect.minX + 40, y: rect.midY), to: nil)
        outline.mouseDown(with: mouse(.leftMouseDown, at: point, window: window))

        let zones = pane.zones
        XCTAssertEqual(zones.zones.map(\.id), ["0.0", "0.0#body"],
                       "the click committed the row's zone")
        XCTAssertEqual(zones.focus, "0.0#body")
    }

    /// The file is a lone FFSv2 volume off a chip — the parser invents no image
    /// root around a single top, the volume *is* the root — and a real root
    /// keeps its row. Opening the panel reads the top level and nothing else;
    /// the volume's files arrive when somebody opens it, and the row they came
    /// from stays where it was.
    func testALoneVolumeKeepsItsRowAndOpensOnDemand() throws {
        let controller = try open(UEFITestImage.make())
        let outline = try outline()
        let panel = try XCTUnwrap(controller.tools.panel)

        XCTAssertEqual(outline.numberOfRows, 1, "the top level is the volume alone")
        let root = try node(atRow: 0)
        XCTAssertEqual(root.kind, .volume)
        XCTAssertTrue(root.isExpandable, "its files have not been read yet")
        XCTAssertTrue(outline.isExpandable(try XCTUnwrap(outline.item(atRow: 0))),
                      "and the tree offers to read them")

        // The title says what the image is and stands for no row of its own,
        // so it is not a handle to anything.
        let title = try summary(panel, prefix: "Volume · FFSv2")
        XCTAssertNil(title.toolTip)

        try expandRow(0)

        XCTAssertEqual(kinds(of: outline), [.volume, .file, .padding, .freeSpace],
                       "the volume kept its row and its children came in under it")
    }

    /// A wrapper root — the "UEFI image" the parser groups several tops under —
    /// does no work as a row, so it folds into the title: clicking the title
    /// behaves exactly like a click on that root's row would, its zones and its
    /// detail. It has no row, so nothing in the tree is selected, and the title
    /// itself reads as selected.
    func testClickingTheTitleSelectsTheFoldedRoot() throws {
        let controller = try open(UEFITestImage.withTrailingPadding())
        let pane = controller.windowModel.pane1
        let outline = try outline()
        let panel = try XCTUnwrap(controller.tools.panel)

        // The title is the summary label, and it is the one thing in the panel
        // that is clickable.
        let title = try summary(panel, prefix: "UEFI image")
        XCTAssertTrue(
            title.gestureRecognizers.contains(where: { $0 is NSClickGestureRecognizer }),
            "the title must be clickable"
        )

        // A click on a label cannot be simulated the way a button's can, so
        // this drives what the click calls.
        try session().showTopNode()

        // The folded root spans the whole file, and its body is the whole of it
        // too — an invented wrapper has no header of its own, so there is one
        // zone rather than two.
        XCTAssertEqual(pane.zones.zones.map(\.id), ["0"])
        XCTAssertEqual(pane.zones.zones.map(\.range), [0..<0x2000])
        XCTAssertEqual(pane.zones.focus, "0")
        XCTAssertEqual(outline.selectedRow, -1, "the folded root has no row to select")
        XCTAssertEqual(kinds(of: outline), [.volume, .padding],
                       "the wrapper's children are the top of the tree")

        // The detail says the node in focus spans the whole file.
        let text = shownTexts(panel)
        XCTAssertTrue(text.contains("0x0 · 0x2000 (8192) bytes"), "\(text)")
        XCTAssertEqual(title.textColor, .controlAccentColor,
                       "the folded-away root reads as selected in the title")
    }

    /// A row opens once, when its branch is there — not first onto a
    /// "Loading…" row and again a few milliseconds later.
    ///
    /// Two structural changes over the same rows is two animations over them,
    /// the second landing inside the first, and what that looks like is the
    /// whole table rippling. So a click on a branch nobody has read starts the
    /// reading and leaves the row shut; the row opens when there is something
    /// in it, and stays open.
    func testARowOpensOnceWhenItsBranchIsThere() throws {
        _ = try open(UEFITestImage.make())
        let outline = try outline()

        // A click on the disclosure triangle. The branch has not been read, so
        // nothing opens yet — and nothing stands in for it either.
        outline.expandItem(outline.item(atRow: 0))
        window?.layoutIfNeeded()
        XCTAssertEqual(outline.numberOfRows, 1, "the row waits rather than opening onto nothing")

        // The branch lands — the same reading the click started, coalesced.
        // The panel's own callback was registered first, so by the time this
        // one runs the row is open.
        // The panel opens the row itself, animated and behind whatever the
        // table is already moving, so this waits for it to settle rather than
        // for the branch alone.
        XCTAssertTrue(pumpUntil(5) { outline.numberOfRows == 4 },
                      "the row opened with its children in it: "
                      + "\(outline.numberOfRows) rows")
        XCTAssertEqual(kinds(of: outline), [.volume, .file, .padding, .freeSpace])
    }

    /// The click and nothing else: no second caller waiting on the branch, the
    /// way the app has it.
    func testAClickAloneOpensTheRow() throws {
        _ = try open(UEFITestImage.make())
        let outline = try outline()

        outline.expandItem(outline.item(atRow: 0))
        XCTAssertTrue(pumpUntil(5) { outline.numberOfRows == 4 },
                      "the row opened on its own: \(outline.numberOfRows) rows")
    }

    /// The same click down the *slow* path — the one that puts a "Loading…"
    /// row up first. The row still ends up open.
    ///
    /// The panel opens that row itself, which means asking its own
    /// `shouldExpandItem` again; a guard that refuses a branch not yet read
    /// refuses this too, and then the branch never opens at all — the reader
    /// clicks, nothing happens, and only a second click works.
    func testASlowBranchOpensThroughItsLoadingRow() throws {
        UEFIToolModule.loadingRowDelay = 0
        defer { UEFIToolModule.loadingRowDelay = 0.2 }

        _ = try open(UEFITestImage.make())
        let outline = try outline()

        outline.expandItem(outline.item(atRow: 0))
        XCTAssertTrue(pumpUntil(5) { outline.numberOfRows == 4 },
                      "the row opened: \(outline.numberOfRows) rows")
        XCTAssertEqual(kinds(of: outline), [.volume, .file, .padding, .freeSpace])
    }

    /// Two branches opened at once both come out right.
    ///
    /// An outline recognises its items by object and holds a map from each one
    /// to its parent, so anything shared between two branches — a placeholder,
    /// a row — is one object in two places at once, which is a tree it cannot
    /// lay out. What that looks like on screen is rows shuffling through each
    /// other.
    func testTwoBranchesOpenedAtOnceBothComeOutRight() throws {
        let controller = try open(UEFITestImage.withTwoVolumes())
        let outline = try outline()

        XCTAssertEqual(outline.numberOfRows, 2, "two volumes at the top")
        outline.expandItem(outline.item(atRow: 0))
        outline.expandItem(outline.item(atRow: 1))
        window?.layoutIfNeeded()

        XCTAssertTrue(pumpUntil(5) { outline.numberOfRows == 8 },
                      "both rows opened: \(outline.numberOfRows) rows")

        XCTAssertEqual(kinds(of: outline),
                       [.volume, .file, .padding, .freeSpace,
                        .volume, .file, .padding, .freeSpace],
                       "each volume kept its own children under itself")
        // And every row is its own object, standing for its own place.
        let ids = (0..<outline.numberOfRows).compactMap {
            (outline.item(atRow: $0) as? UEFITreeRow)?.id
        }
        XCTAssertEqual(ids.count, outline.numberOfRows)
        XCTAssertEqual(Set(ids).count, ids.count, "no path is drawn twice: \(ids)")
        _ = controller
    }

    /// Coming back to the panel finds the tree as it was left.
    ///
    /// The panel is built again on every activation, so its own memory of what
    /// was open goes with the old one — but what was open is about the *file*,
    /// and the branches are still read. A reader who opens a volume, goes to
    /// another panel and comes back should not have to open it again.
    func testTheRowsLeftOpenAreOpenAgainOnComingBack() throws {
        let controller = try open(UEFITestImage.make())
        try expandRow(0)
        XCTAssertEqual(try outline().numberOfRows, 4, "the volume is open")

        // Away to the FIT panel and back — a new session, a new outline.
        controller.tools.activate(FITToolModule.identifier, animated: false)
        window?.layoutIfNeeded()
        controller.tools.activate(UEFIToolModule.identifier, animated: false)
        window?.layoutIfNeeded()
        try waitForParse()

        let outline = try outline()
        XCTAssertTrue(pumpUntil(5) { outline.numberOfRows == 4 },
                      "the row is open again: \(outline.numberOfRows) rows")
        XCTAssertEqual(kinds(of: outline), [.volume, .file, .padding, .freeSpace])
    }

    /// And a row the reader *shut* stays shut.
    func testARowShutBeforeLeavingIsShutOnComingBack() throws {
        let controller = try open(UEFITestImage.make())
        let first = try outline()
        try expandRow(0)
        first.collapseItem(first.item(atRow: 0))
        window?.layoutIfNeeded()
        XCTAssertEqual(first.numberOfRows, 1, "the volume is shut")

        controller.tools.activate(FITToolModule.identifier, animated: false)
        window?.layoutIfNeeded()
        controller.tools.activate(UEFIToolModule.identifier, animated: false)
        window?.layoutIfNeeded()
        try waitForParse()

        let outline = try outline()
        XCTAssertEqual(outline.numberOfRows, 1,
                       "nothing was put back that the reader had closed")
    }

    /// The point of a tree shared per file: what one tool-module opened, the
    /// next one finds open. Switching panels re-reads nothing.
    func testABranchOpenedStaysOpenAcrossAPanelSwitch() throws {
        let controller = try open(UEFITestImage.make())
        try expandRow(0)
        XCTAssertEqual(try outline().numberOfRows, 4, "the volume is open")

        // Away to the FIT panel — which reads the same tree — and back.
        controller.tools.activate(FITToolModule.identifier, animated: false)
        window?.layoutIfNeeded()
        controller.tools.activate(UEFIToolModule.identifier, animated: false)
        window?.layoutIfNeeded()
        try waitForParse()

        let tree = try XCTUnwrap(controller.windowModel.pane1.uefiState.tree)
        let root = try XCTUnwrap(tree.rootNodes.first)
        XCTAssertFalse(root.children.isEmpty,
                       "the branch the first session opened is still open")
        XCTAssertFalse(root.isExpandable,
                       "so the second session has nothing left to read there")
    }

    /// A zoom step changes how the rows look, not which rows there are: the
    /// rows the reader opened stay open, and the cells come back at the new
    /// size. It used to reload the whole outline, which shut every open row;
    /// the reveal of the selection then opened its way back one animated
    /// level at a time — more than a second on a real dump — and every other
    /// open branch stayed shut.
    func testAZoomStepKeepsTheOpenRowsAndRedrawsThemAtTheNewSize() throws {
        _ = try open(UEFITestImage.make())
        let outline = try expandRow(0)
        let rows = outline.numberOfRows
        XCTAssertGreaterThan(rows, 1, "the premise: an open row")
        let volume = try XCTUnwrap(outline.item(atRow: 0))
        XCTAssertTrue(outline.isItemExpanded(volume))

        defer {
            ToolPanelFont.defaults.removeObject(forKey: ToolPanelFont.zoomSizeKey)
            NotificationCenter.default.post(name: ToolPanelFont.zoomDidChangeNotification, object: nil)
        }
        ToolPanelFont.defaults.set(ToolPanelFont.size + 3, forKey: ToolPanelFont.zoomSizeKey)
        NotificationCenter.default.post(name: ToolPanelFont.zoomDidChangeNotification, object: nil)
        window?.layoutIfNeeded()

        XCTAssertEqual(outline.numberOfRows, rows, "no row shut")
        XCTAssertTrue(outline.isItemExpanded(volume), "the opened row is still open")
        XCTAssertEqual(outline.rowHeight, ToolPanelFont.rowHeight)
        let name = outline.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        for row in 0..<rows {
            let cell = outline.view(atColumn: max(name, 0), row: row, makeIfNecessary: false) as? NSTableCellView
            if let font = cell?.textField?.font {
                XCTAssertEqual(font.pointSize, ToolPanelFont.size, "row \(row) is drawn at the new size")
            }
        }
    }

    /// A file with no root to fold — one that is a single leaf, padding the
    /// whole file — shows that leaf as its one row and hides nothing. The title
    /// has nothing to select, so clicking it does nothing rather than clear a
    /// focus the user set.
    func testTheTitleDoesNothingWhenThereIsNothingToFold() throws {
        let controller = try open([UInt8](repeating: 0xFF, count: 0x1000))
        let outline = try outline()
        let pane = controller.windowModel.pane1

        // Select the one padding row, so there is a focus to keep.
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        followUEFISelection(controller)
        XCTAssertEqual(pane.zones.focus, "0")

        try session().showTopNode()

        XCTAssertEqual(pane.zones.focus, "0",
                       "nothing is hidden in the title, so the click leaves the "
                       + "selection alone")
    }

    /// The bottom of the panel says what the node in focus is, by its type: a
    /// volume by its file system and length, a file by its type and state.
    /// A row's text sits down the middle of the row. The tree is view-based
    /// for that reason: `objectValueFor` is the cell-based path, and an
    /// `NSTextFieldCell` draws its text against the top of the row, which
    /// reads as every row in the tree sitting too high.
    ///
    /// This also guards the focus ring, which is why there is no test of its
    /// own for that. A cell-based table draws a ring around the whole of
    /// itself when it takes focus — `NSCell`-era behaviour — while a
    /// view-based one leaves focus to the selection highlight. That ring was
    /// this tree's, and no other table in the project has ever shown one
    /// because no other table was ever cell-based. Asserting
    /// `focusRingType == .none` instead would only have restated a line of
    /// setup; asserting the cell view is the thing that decides.
    /// Name is the column the reader is after — a GUID or a catalogue name —
    /// so it starts wider than Type and Subtype put together, and those two
    /// start no wider than the short words they hold.
    func testNameStartsWiderThanTheTwoTypeColumns() throws {
        _ = try open(UEFITestImage.make())
        let outline = try outline()

        func width(_ identifier: String) throws -> CGFloat {
            try XCTUnwrap(outline.tableColumn(withIdentifier: .init(identifier))).width
        }
        let name = try width("name")
        let type = try width("type")
        let subtype = try width("subtype")

        XCTAssertGreaterThan(name, type + subtype,
                             "the tree spends its width on the two columns that "
                             + "say one short word each")
        // Wide enough for the longest word each column shows on a normal row
        // ("Free space", "Empty (FFh)"), and not much wider.
        let font = ToolPanelFont.body()
        func rendered(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }
        XCTAssertGreaterThan(type, rendered("Free space"))
        XCTAssertLessThan(type, rendered("Free space") * 1.5)
        XCTAssertGreaterThan(subtype, rendered("Empty (FFh)"))
        XCTAssertLessThan(subtype, rendered("Empty (FFh)") * 1.5)
    }

    func testATreeRowsTextIsCentredInTheRow() throws {
        _ = try open(UEFITestImage.make())
        let outline = try outline()

        let cell = try XCTUnwrap(
            outline.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTableCellView,
            "the tree is view-based — cell-based rows have no view here at all"
        )
        let field = try XCTUnwrap(cell.textField, "the cell shows its text in a field")
        // In the cell's own coordinates: the name shares a row with the
        // wrong-checksum warning, so its field is not a direct subview of the
        // cell and its frame is not measured against the cell's bounds.
        let text = field.convert(field.bounds, to: cell)
        let above = text.minY
        let below = cell.bounds.height - text.maxY

        XCTAssertEqual(above, below, accuracy: 1,
                       "\(above) above the text and \(below) below it — the row's "
                       + "text is not centred")
    }

    /// A value too long for the detail's column wraps inside it: a GUID is 36
    /// characters and there is no sideways scroller to reach the rest of one
    /// with.
    func testALongDetailValueWrapsInsideItsColumn() throws {
        _ = try open(UEFITestImage.make())
        let outline = try outline()
        // The top row is the FFS file, whose detail names it by its GUID.
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()

        let panel = try XCTUnwrap(controller?.tools.panel)
        // Inside the detail pane, not the tree above it: a tree cell shows the
        // same GUID and truncates it, as a table cell must.
        let splitter = try XCTUnwrap(descendants(of: panel, ALSplitView.self).first)
        let detail = try XCTUnwrap(splitter.panes.last)
        let rows = descendants(of: detail, ToolFieldRow.self)
        let guid = try XCTUnwrap(
            rows.first { $0.valueText.hasPrefix("8C8CE578-8A3D-4F1C") },
            "the detail names the volume by its file system GUID: "
                + "\(rows.map(\.texts))"
        )
        let inPanel = guid.convert(guid.bounds, to: panel)
        XCTAssertLessThanOrEqual(inPanel.maxX, panel.bounds.maxX,
                                 "the value runs off the side of the panel")
    }

    /// The detail is the lower pane of the splitter, at the panel's full
    /// width and with height of its own. Position, not only height: while the
    /// split was side by side the detail was a zero-width column down the
    /// right-hand edge, which is a panel with no detail at all.
    func testTheDetailPanelIsTheLowerPaneAtFullWidth() throws {
        _ = try open(UEFITestImage.make())
        try outline().selectRowIndexes([0], byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()

        let panel = try XCTUnwrap(controller?.tools.panel)
        let splitter = try XCTUnwrap(descendants(of: panel, ALSplitView.self).first,
                                     "the panel has a splitter")
        XCTAssertFalse(splitter.isVertical,
                       "the panes are stacked — the tree above, the detail below")
        let outline = try XCTUnwrap(splitter.panes.first, "the upper pane is the tree")
        let detail = try XCTUnwrap(splitter.panes.last as? ToolDetailPane,
                                   "the lower pane is the detail")

        XCTAssertGreaterThan(detail.frame.height, 60,
                             "the detail has room to show a node's fields")
        XCTAssertEqual(detail.frame.width, splitter.bounds.width, accuracy: 1,
                       "the detail spans the panel rather than a column beside the tree")
        XCTAssertGreaterThanOrEqual(detail.frame.minY, outline.frame.maxY,
                                    "the detail sits below the tree, not beside it")
    }

    /// A first open selects nothing, so there are no details: the tree takes
    /// the panel's whole height, and the details open with the first row
    /// selected.
    func testTheDetailIsFoldedUntilARowIsSelected() throws {
        _ = try open(UEFITestImage.make())
        window?.layoutIfNeeded()
        let panel = try XCTUnwrap(controller?.tools.panel)
        let splitter = try XCTUnwrap(descendants(of: panel, ALSplitView.self).first)
        let detail = try XCTUnwrap(splitter.panes.last as? ToolDetailPane)
        XCTAssertTrue(detail.isFoldedWhileEmpty)
        XCTAssertEqual(detail.frame.height, 0, accuracy: 0.5)
        try outline().selectRowIndexes([0], byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        XCTAssertFalse(detail.isFoldedWhileEmpty)
        XCTAssertGreaterThan(detail.frame.height, 60)
        XCTAssertFalse(anyAmbiguousLayout(under: panel),
                       "no view in the panel is left without a size the engine can solve: "
                       + "\(ambiguousViews(under: panel))")
    }

    /// A descriptor says more about itself than a header's worth of rows, and
    /// four of the things it says are grids: where each region lies, each
    /// master's masks, what the BIOS master may do to each region, and the
    /// flash chips this firmware was built to drive. All are drawn as tables
    /// under the rows, with a permission read by its colour.
    func testTheDescriptorsDetailDrawsItsTwoTables() throws {
        let controller = try open(UEFITestImage.intelImage())
        let outline = try outline()
        let panel = try XCTUnwrap(controller.tools.panel)

        // The descriptor is the first row under the image root.
        _ = try expandRow(0)
        let row = try XCTUnwrap(
            (0..<outline.numberOfRows).first { (try? node(atRow: $0).kind) == .flashDescriptor },
            "the dump opens with a descriptor region")
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()

        let text = shownTexts(panel)
        XCTAssertTrue(text.contains("11 00 00 9C 90 02 00 D6 00 00 00 05 FF FF FF FF"),
                      "the reserved vector, as a dump prints it: \(text)")
        XCTAssertTrue(text.contains("Region table"), "\(text)")
        XCTAssertTrue(text.contains("Region access settings"), "\(text)")
        XCTAssertTrue(text.contains("BIOS access table"), "\(text)")
        XCTAssertTrue(text.contains("Flash chips in VSCC table"), "\(text)")

        // A table per heading, one view per row, and the permissions in the
        // BIOS access one are coloured: the BIOS master reads its own region
        // and the ME one, and writes neither.
        let tables = descendants(of: panel, DetailTableView.self)
        XCTAssertEqual(tables.count, 4, "one table per heading")
        let chips = try XCTUnwrap(tables.last)
        let chipTexts = chips.rows.flatMap(\.texts)
        XCTAssertTrue(chipTexts.contains("Winbond W25Q256"), "a chip the catalogue names: \(chipTexts)")
        XCTAssertTrue(chipTexts.contains("Unknown"), "and one it does not: \(chipTexts)")
        XCTAssertEqual(chips.subviews.count, chips.rows.count, "nothing but a view per row")
        // A table is as wide as what is in it, not as wide as the panel: the
        // chips' two columns belong side by side, not one at either edge.
        XCTAssertLessThan(chips.frame.width, panel.bounds.width - 60,
                          "the chips table is not stretched across the list")
        let cells = try XCTUnwrap(tables.dropFirst(2).first).rows.dropFirst().flatMap(\.cells)
        let yes = cells.filter { $0.text == "Yes" }
        let no = cells.filter { $0.text == "No" }
        XCTAssertEqual(yes.count, 3, "Desc: no, BIOS: read+write, ME: read")
        XCTAssertFalse(no.isEmpty)
        XCTAssertTrue(yes.allSatisfy { $0.color == SemanticColors.good },
                      "a permission is the app's green, the one \"Configured\" is drawn in")
        XCTAssertTrue(no.allSatisfy { $0.color == SemanticColors.bad }, "a refusal is red")

        // And the chips table is led by an icon, as its heading says it is.
        XCTAssertTrue(
            descendants(of: panel, NSImageView.self).contains {
                $0.image?.accessibilityDescription == "Flash chips in VSCC table"
            },
            "the chip symbol before the heading")
    }


    /// A table's text is selected as a text view's is: a drag runs across
    /// cells and into the next row, ⌘A takes the table, ⌘C copies it with a
    /// tab between cells and a line per row, and the selection goes when the
    /// focus does.
    func testTheTextOfADetailTableIsSelected() throws {
        let controller = try open(UEFITestImage.intelImage())
        let outline = try outline()
        let panel = try XCTUnwrap(controller.tools.panel)
        _ = try expandRow(0)
        let row = try XCTUnwrap(
            (0..<outline.numberOfRows).first { (try? node(atRow: $0).kind) == .flashDescriptor })
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()

        let table = try XCTUnwrap(descendants(of: panel, DetailTableView.self).last, "the chips table")
        let lines = table.rows.map { $0.texts.joined(separator: "\t") }
        XCTAssertGreaterThanOrEqual(lines.count, 3, "a header and two chips")
        XCTAssertTrue(window?.makeFirstResponder(table) ?? false, "the table takes the focus")

        // From the start of the first chip to past the end of the second: both
        // rows whole, a tab between their cells.
        let first = table.rows[1].frame, second = table.rows[2].frame
        let start = table.spot(at: NSPoint(x: 0, y: first.midY))
        table.extend(start..<start, to: NSPoint(x: table.bounds.maxX + 50, y: second.midY))
        XCTAssertEqual(table.selectedText, lines[1] + "\n" + lines[2])
        XCTAssertNotNil(table.rows[1].selectedRange, "the rows draw the band")
        XCTAssertNil(table.rows[0].selectedRange, "the header is outside it")

        // Into the middle of a cell: the characters up to the pointer.
        let cell = table.rows[1].texts[0] as NSString
        table.extend(start..<start, to: NSPoint(x: 1, y: first.midY))
        XCTAssertNil(table.selectedText, "a pixel in is still before the first character")
        let halfway = table.spot(at: NSPoint(x: table.rows[1].naturalWidth(of: 0) / 2, y: first.midY))
        XCTAssertEqual(halfway.mark.part, 0)
        XCTAssertTrue((1..<cell.length).contains(halfway.mark.index), "halfway is inside the word: \(halfway)")
        table.extend(start..<start, to: NSPoint(x: table.rows[1].naturalWidth(of: 0) / 2, y: first.midY))
        XCTAssertEqual(table.selectedText, cell.substring(to: halfway.mark.index))

        // ⌘A, then ⌘C: the whole table on the clipboard, before the Edit
        // menu's Copy can copy bytes of the dump instead.
        func command(_ key: String) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                           timestamp: 0, windowNumber: window?.windowNumber ?? 0,
                                           context: nil, characters: key, charactersIgnoringModifiers: key,
                                           isARepeat: false, keyCode: 0))
        }
        XCTAssertTrue(table.performKeyEquivalent(with: try command("a")))
        XCTAssertEqual(table.selectedText, lines.joined(separator: "\n"))
        NSPasteboard.general.clearContents()
        XCTAssertTrue(table.performKeyEquivalent(with: try command("c")))
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), lines.joined(separator: "\n"))

        // The focus back on the tree takes the selection with it.
        window?.makeFirstResponder(outline)
        XCTAssertNil(table.selection)
        XCTAssertTrue(table.rows.allSatisfy { $0.selectedRange == nil })
        XCTAssertFalse(table.performKeyEquivalent(with: try command("c")), "⌘C is the dump's again")
    }

    /// The strap words are folded under their heading until asked for: the
    /// triangle opens them, and they stay open on the next node and back.
    func testTheStrapTableStartsFolded() throws {
        var image = UEFITestImage.intelImage()
        image[0x1A] = 0x20                  // FPSBA: the eighteen strap words at 0x200
        let controller = try open(image)
        let outline = try outline()
        let panel = try XCTUnwrap(controller.tools.panel)
        _ = try expandRow(0)
        let row = try XCTUnwrap(
            (0..<outline.numberOfRows).first { (try? node(atRow: $0).kind) == .flashDescriptor })
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()

        func strapsShown() -> Bool {
            descendants(of: panel, DetailTableRow.self)
                .contains { $0.texts.first == "PCHSTRP0" && !$0.isHiddenOrHasHiddenAncestor }
        }
        func disclosure() throws -> NSButton {
            try XCTUnwrap(descendants(of: panel, NSButton.self)
                .first { $0.bezelStyle == .disclosure && $0.accessibilityLabel() == "PCH straps" },
                "the straps' heading carries a triangle")
        }
        XCTAssertTrue(descendants(of: panel, NSTextField.self).contains { $0.stringValue == "PCH straps" })
        XCTAssertEqual(try disclosure().state, .off)
        XCTAssertFalse(strapsShown(), "folded at first")

        try disclosure().performClick(nil)
        window?.layoutIfNeeded()
        XCTAssertTrue(strapsShown(), "the triangle opens them")

        outline.selectRowIndexes(IndexSet(integer: row + 1), byExtendingSelection: false)
        followUEFISelection(controller)
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        XCTAssertEqual(try disclosure().state, .on)
        XCTAssertTrue(strapsShown(), "and they stay open on the way back")
    }

    /// Where the chipset's layout of the section is known, its fields fall
    /// into a folded section per strap word, under a line that names the word
    /// and what its fields share; a click opens one, and it stays open on the
    /// next node and back.
    func testTheStrapFieldsFoldUnderTheirWord() throws {
        var image = UEFITestImage.intelImage()
        image[0x1A] = 0x20                  // FPSBA: the strap words at 0x200
        image[0x1B] = 70                    // seventy of them: a layout the tool has
        let controller = try open(image)
        let outline = try outline()
        let panel = try XCTUnwrap(controller.tools.panel)
        _ = try expandRow(0)
        let row = try XCTUnwrap(
            (0..<outline.numberOfRows).first { (try? node(atRow: $0).kind) == .flashDescriptor })
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        try XCTUnwrap(descendants(of: panel, NSButton.self)
            .first { $0.bezelStyle == .disclosure && $0.accessibilityLabel() == "PCH straps" })
            .performClick(nil)
        window?.layoutIfNeeded()

        func shown(_ first: String) -> DetailTableRow? {
            descendants(of: panel, DetailTableRow.self)
                .first { $0.texts.first == first && !$0.isHiddenOrHasHiddenAncestor }
        }
        let line = try XCTUnwrap(shown("PCHSTRP22"), "a line per word")
        XCTAssertEqual(line.texts.prefix(3), ["PCHSTRP22", "SPI", "0x258"])
        XCTAssertEqual(line.disclosure, false)
        XCTAssertNil(shown("SPI_ec_max_freq"), "its fields folded under it")
        let table = try XCTUnwrap(descendants(of: panel, DetailTableView.self)
            .first { $0.rows.contains { $0 === line } })
        let columns = ["Field", "Bits", "Value", "Default"]
        XCTAssertEqual(table.rows[0].texts.first, "PCHSTRP0",
                       "no header line over the sections: each carries its own")
        XCTAssertFalse(table.rows.contains { $0.texts == columns && !$0.isHidden },
                       "and a folded section's is folded with it")

        XCTAssertTrue(line.accessibilityPerformPress())
        window?.layoutIfNeeded()
        XCTAssertEqual(line.disclosure, true)
        let lineAt = try XCTUnwrap(table.rows.firstIndex { $0 === line })
        XCTAssertEqual(table.rows[lineAt + 1].texts, columns, "the column names open with the section")
        XCTAssertFalse(table.rows[lineAt + 1].isHidden)
        XCTAssertFalse(table.rows[lineAt + 1].texts.contains("PCHSTRP22"),
                       "the word is the section's, not a column")
        XCTAssertEqual(shown("SPI_ec_max_freq")?.texts.prefix(2), ["SPI_ec_max_freq", "3–5"])
        XCTAssertNil(shown("SPI_DMI_REQID"), "another word stays folded")
        // The open section ends with a gap before the next word's line.
        let next = try XCTUnwrap(shown("PCHSTRP23"))
        let lastOfOpen = try XCTUnwrap(table.rows.filter { !$0.isHidden }
            .last { $0.frame.maxY <= next.frame.minY + 0.5 })
        let middle = try XCTUnwrap(shown("SPI_ec_max_freq"))
        XCTAssertFalse(lastOfOpen === middle)
        XCTAssertGreaterThan(lastOfOpen.frame.height, middle.frame.height + 2,
                             "the open section's last row keeps a gap under it")

        // The first column is held to what nineteen names in twenty need; a longer
        // name wraps under itself, and is still one name to select and copy.
        // The width is a constant chosen from the tables' names, so this also
        // says it still fits them.
        let csme = try XCTUnwrap(table.rows.first { $0.disclosure != nil && $0.texts[1] == "CSME_CSE" })
        XCTAssertTrue(csme.accessibilityPerformPress())
        window?.layoutIfNeeded()
        let long = "CSME_CSE_SSS_EMUL_HVM_OVR_SOC_DEV_REUSE_PROHIBITED"
        let wrapped = try XCTUnwrap(shown(long))
        let plain = try XCTUnwrap(shown("CSME_CSE_SSS_EMUL_EN"))
        XCTAssertGreaterThan(wrapped.frame.height, plain.frame.height * 1.5, "the long name takes two lines")
        XCTAssertEqual(wrapped.text(in: wrapped.startMark..<ToolTextMark(part: 0, index: long.utf16.count)), long,
                       "and copies as the name it is")
        let fields = table.rows.filter { $0.disclosure == nil && $0.texts.count == 4 && $0.texts[0] != "Field" }
        let fitting = fields.filter { $0.naturalWidth(of: 0) <= DetailTableView.firstColumnLimit }
        XCTAssertGreaterThanOrEqual(Double(fitting.count) / Double(fields.count), 0.95)

        outline.selectRowIndexes(IndexSet(integer: row + 1), byExtendingSelection: false)
        followUEFISelection(controller)
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        XCTAssertNotNil(shown("SPI_ec_max_freq"), "and it stays open on the way back")
    }

    /// A store lists one row per variable: the copy that stands. The others
    /// are in its history, a click there shows one, and the tree keeps the
    /// standing copy's row selected; the toggle lists them all.
    func testSupersededCopiesAreInTheHistoryNotTheTree() throws {
        let controller = try open(UEFITestImage.dvarImage())
        let outline = try outline()
        let panel = try XCTUnwrap(controller.tools.panel)
        let storeRow = try XCTUnwrap((0..<outline.numberOfRows).first { (try? node(atRow: $0).kind) == .dvarStore })
        _ = try expandRow(storeRow)
        func entryRows() -> [UEFINode] {
            (0..<outline.numberOfRows).compactMap { try? node(atRow: $0) }.filter { $0.kind == .dvarEntry }
        }
        // The standing copy of 0x40, and 0x50 as the copy it was deleted as.
        XCTAssertEqual(entryRows().map(\.header.lowerBound), [0x129, 0x131])

        let standing = try XCTUnwrap((0..<outline.numberOfRows).first { (try? node(atRow: $0).header.lowerBound) == 0x131 })
        outline.selectRowIndexes(IndexSet(integer: standing), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        let links = descendants(of: panel, DetailTableRow.self).filter { $0.target != nil }
        XCTAssertEqual(links.compactMap { row in row.linkColumn.map { row.texts[$0] } },
                       ["0x109", "0x121", "0x131"], "the history's copies, oldest first")

        // A click beside the link is a click on text; one on the link, in the
        // first copy's row, shows its detail, and the standing row stays.
        let first = try XCTUnwrap(links.first)
        let zone = try XCTUnwrap(first.linkZone)
        XCTAssertFalse(first.follow(at: NSPoint(x: first.bounds.maxX - 1, y: zone.midY)),
                       "only the link's own zone leads anywhere")
        XCTAssertTrue(first.follow(at: NSPoint(x: zone.midX, y: zone.midY)))
        window?.layoutIfNeeded()
        let shown = descendants(of: panel, DetailTableRow.self).flatMap(\.texts)
        XCTAssertTrue(shown.contains("▸ 1"), "the clicked copy is the one in focus: \(shown)")
        XCTAssertEqual(outline.selectedRow, standing)

        // The same link in the large view closes it, and goes where it points.
        let pane = try XCTUnwrap(descendants(of: panel, ToolDetailPane.self).first)
        XCTAssertTrue(pane.showQuickLook())
        let card = try XCTUnwrap(pane.quickLookCardForTesting)
        let cardLink = try XCTUnwrap(descendants(of: card, DetailTableRow.self)
            .first { row in row.target != nil && row.linkColumn.map { row.texts[$0] } == "0x121" })
        let cardZone = try XCTUnwrap(cardLink.linkZone)
        XCTAssertTrue(cardLink.follow(at: NSPoint(x: cardZone.midX, y: cardZone.midY)))
        XCTAssertFalse(pane.isQuickLookShown, "a followed link closes the large view")
        pane.finishTransitionForTesting()
        window?.layoutIfNeeded()
        let followed = descendants(of: panel, DetailTableRow.self).flatMap(\.texts)
        XCTAssertTrue(followed.contains("▸ 2"), "and the link was followed: \(followed)")
        XCTAssertEqual(outline.selectedRow, standing)

        let menu = try XCTUnwrap(filterButton(in: panel).menu)
        let item = try XCTUnwrap(menu.items.firstIndex { $0.title == "Show Superseded Entries" })
        menu.performActionForItem(at: item)
        window?.layoutIfNeeded()
        XCTAssertEqual(entryRows().count, 4, "every copy, asked for")
        menu.performActionForItem(at: item)
    }

    func testTheDetailSaysWhatTheNodeIs() throws {
        let controller = try open(UEFITestImage.make())
        let outline = try outline()
        let panel = try XCTUnwrap(controller.tools.panel)

        // The volume is the one top-level row.
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        followUEFISelection(controller)
        var text = shownTexts(panel)
        XCTAssertTrue(text.contains("0x0 · 0x1000 (4096) bytes"), "\(text)")
        XCTAssertTrue(text.contains("Revision"), "\(text)")

        // The file is under it, once the volume is opened: named by its
        // user-interface section, typed by the code in its header.
        try expandRow(0)
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        followUEFISelection(controller)
        text = shownTexts(panel)
        XCTAssertTrue(text.contains("MyDriver"), "\(text)")
        XCTAssertTrue(text.contains("Driver"), "\(text)")
    }

    // MARK: - A picture's preview

    /// A real JPEG, `width`×`height`, as ImageIO writes one: what the scan
    /// takes for a picture and AppKit decodes.
    private func jpeg(width: Int, height: Int) throws -> [UInt8] {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<width { for y in 0..<height {
            rep.setColor(NSColor(deviceRed: CGFloat(x % 255) / 255, green: 0.4, blue: 0.6, alpha: 1), atX: x, y: y)
        } }
        let data = try XCTUnwrap(rep.representation(using: .jpeg, properties: [:]))
        return [UInt8](data)
    }

    /// Selects the picture row of a 64 KiB raw image holding `picture` at
    /// `0x1000`, and returns the preview the detail draws.
    private func preview(of picture: [UInt8]) throws -> NSImageView {
        var bytes = [UInt8](repeating: 0xFF, count: 0x1_0000)
        bytes.replaceSubrange(0x1000..<(0x1000 + picture.count), with: picture)
        let controller = try open(bytes)
        let outline = try outline()
        // The first display can land before the scan's rows do: the outline
        // is given them by a later one. Wait for the row, not for a display.
        let deadline = Date().addingTimeInterval(5)
        func pictureRow() -> Int? { (0..<outline.numberOfRows).first { (try? node(atRow: $0).kind) == .picture } }
        while pictureRow() == nil, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        let row = try XCTUnwrap(pictureRow(), "the scan names the picture: \(kinds(of: outline))")
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        let panel = try XCTUnwrap(controller.tools.panel)
        return try XCTUnwrap(
            descendants(of: panel, NSImageView.self).first { $0.accessibilityLabel() == "Picture preview" },
            "the detail draws the picture")
    }

    /// A picture smaller than the list is drawn at its own size.
    func testASmallPictureIsPreviewedAtItsOwnSize() throws {
        let view = try preview(of: try jpeg(width: 40, height: 20))
        XCTAssertNotNil(view.image)
        XCTAssertEqual(view.frame.width, 40, accuracy: 0.5)
        XCTAssertEqual(view.frame.height, 20, accuracy: 0.5)
    }

    /// One wider than the list fits it, in its own proportions.
    func testAWidePictureFitsTheListInItsProportions() throws {
        let view = try preview(of: try jpeg(width: 3000, height: 150))
        let list = try XCTUnwrap(view.enclosingScrollView)
        XCTAssertGreaterThan(view.frame.width, 50, "the picture is drawn, not squeezed to nothing")
        XCTAssertLessThanOrEqual(view.frame.width, list.contentView.bounds.width)
        XCTAssertEqual(view.frame.height, view.frame.width / 20, accuracy: 1)
    }

    /// A PNG with an alpha channel: what a transparent logo is.
    private func png(width: Int, height: Int) throws -> [UInt8] {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<width { for y in 0..<height {
            rep.setColor(NSColor(deviceWhite: 1, alpha: CGFloat(x % 2)), atX: x, y: y)
        } }
        return [UInt8](try XCTUnwrap(rep.representation(using: .png, properties: [:])))
    }

    /// A picture with no transparency starts on the panel's own background,
    /// and a click goes round the three.
    func testAClickChangesThePicturesBackground() throws {
        let view = try XCTUnwrap(try preview(of: try jpeg(width: 40, height: 20)) as? PicturePreviewView)
        XCTAssertEqual(view.background, .panel)
        XCTAssertEqual(view.toolTip, "Click to change the background")

        view.cycleBackground()
        XCTAssertEqual(view.background, .checkerboard)
        view.cycleBackground()
        XCTAssertEqual(view.background, .contrast)
        view.cycleBackground()
        XCTAssertEqual(view.background, .panel)
    }

    /// One with transparency starts on the checkerboard, which is what shows it.
    func testATransparentPictureStartsOnTheCheckerboard() throws {
        let view = try XCTUnwrap(try preview(of: try png(width: 40, height: 20)) as? PicturePreviewView)
        XCTAssertEqual(view.background, .checkerboard)
    }

    /// Space on a row opens its detail — the picture with it — in the large
    /// view over the window: the panel's own list, moved into the card, not a
    /// copy. Space again puts it back in its pane.
    func testSpaceShowsTheDetailInTheLargeView() throws {
        let picture = try preview(of: try jpeg(width: 40, height: 20))
        let panel = try XCTUnwrap(controller?.tools.panel)
        let controller = try XCTUnwrap(sequence(first: panel as NSResponder, next: { $0.nextResponder })
            .compactMap { $0 as? UEFIToolViewController }.first ?? descendants(of: panel, NSView.self)
            .lazy.compactMap { $0.nextResponder as? UEFIToolViewController }.first)
        let pane = controller.detailPane

        XCTAssertTrue(pane.toggleQuickLook(), "the key is taken")
        let card = try XCTUnwrap(pane.quickLookCardForTesting)
        XCTAssertTrue(card.window === panel.window, "over the panel's own window")
        XCTAssertTrue(picture.isDescendant(of: card), "the picture is in the card")

        XCTAssertTrue(pane.toggleQuickLook())
        pane.finishTransitionForTesting()
        XCTAssertNil(pane.quickLookCardForTesting)
        XCTAssertTrue(picture.isDescendant(of: pane), "and back in its pane")
    }

    // MARK: - A node opened as a panel (Design/FRAGMENT_PANELS_PLAN.md)

    /// Any node of the tree can be taken out into a panel over the dump: its
    /// own bytes, linked back to where they are in the file, so Update in
    /// Parent knows the way home.
    func testANodeOpensAsAPanelLinkedToItsOwnBytes() throws {
        let controller = try open(UEFITestImage.make())
        let node = try node(atRow: 0)

        try session().openNodeInPanel(for: node.id, body: false)
        XCTAssertTrue(pumpUntil(2) { controller.fragments.expanded != nil },
                      "the panel is raised")

        let id = try XCTUnwrap(controller.fragments.expanded)
        let part = try XCTUnwrap(controller.fragments.pane(id))
        XCTAssertEqual(part.fileSize, UInt64(node.range.count), "the node's bytes, and only those")
        let origin = try XCTUnwrap(part.origin, "linked back to where it came from")
        XCTAssertEqual(origin.sourceRange, node.range)
        XCTAssertTrue(origin.parent === controller.windowModel.pane1)
        XCTAssertEqual(origin.state, .intact)
        controller.fragments.close(id, animated: false)
    }

    /// A bzip2 variable of an Apple system-flags store opens its text in a
    /// panel, linked to the variable's bytes in the file.
    func testABZip2VariableOpensItsUnpackedText() throws {
        let bytes = UEFITestImage.sysfOverridesImage()
        let controller = try open(bytes)
        // The volume, then its store, then the variable is the third row.
        try expandRow(0)
        try expandRow(1)
        let node = try node(atRow: 2)
        XCTAssertTrue(UEFIPresenter.isBZip2Variable(node), "row 2 is the overrides variable")

        try session().openUnpackedInNewTab(for: node.id)
        XCTAssertTrue(pumpUntil(2) { controller.fragments.expanded != nil }, "the panel is raised")

        let id = try XCTUnwrap(controller.fragments.expanded)
        let part = try XCTUnwrap(controller.fragments.pane(id))
        XCTAssertEqual(part.fileSize, 119, "the text the stream unpacks to")
        XCTAssertEqual(try XCTUnwrap(part.origin).sourceRange, node.range)
        controller.fragments.close(id, animated: false)
    }

    /// And its body alone, without the header, linked to the body's own bytes.
    func testANodesBodyOpensAsAPanelOfItsOwn() throws {
        let controller = try open(UEFITestImage.make())
        let node = try node(atRow: 0)
        try XCTSkipIf(node.header.isEmpty, "this node has no header to leave behind")

        try session().openNodeInPanel(for: node.id, body: true)
        XCTAssertTrue(pumpUntil(2) { controller.fragments.expanded != nil })

        let id = try XCTUnwrap(controller.fragments.expanded)
        let part = try XCTUnwrap(controller.fragments.pane(id))
        XCTAssertEqual(part.fileSize, UInt64(node.body.count))
        XCTAssertEqual(try XCTUnwrap(part.origin).sourceRange, node.body,
                       "the body's own bytes, not the node's")
        XCTAssertEqual(part.status.fileName, UEFIPresenter.partName(of: node, body: true), "the node's name, then body")
        XCTAssertTrue(part.status.fileName.hasSuffix(" body"), part.status.fileName)
        controller.fragments.close(id, animated: false)
    }

    /// A double click on a row with rows under it opens the whole node, header
    /// and all, as a panel linked to those bytes — so the panel's tree shows
    /// it as the structure it is, not its rows with nothing over them.
    func testADoubleClickOnARowWithRowsOpensTheWholeNodeAsAPanel() throws {
        let controller = try open(UEFITestImage.make())
        let outline = try outline()
        let window = try XCTUnwrap(self.window)
        let node = try node(atRow: 0)
        try XCTSkipIf(node.header.isEmpty, "this node has no header to keep")
        try XCTSkipIf(node.children.isEmpty && !node.isExpandable, "this node has no rows")

        // Inside the name column, past the disclosure triangle.
        let rect = outline.rect(ofRow: 0)
        let point = outline.convert(NSPoint(x: rect.minX + 60, y: rect.midY), to: nil)
        outline.mouseDown(with: mouse(.leftMouseDown, at: point, window: window, clickCount: 2))
        XCTAssertTrue(pumpUntil(2) { controller.fragments.expanded != nil }, "the panel is raised")

        let id = try XCTUnwrap(controller.fragments.expanded)
        let part = try XCTUnwrap(controller.fragments.pane(id))
        XCTAssertEqual(part.fileSize, UInt64(node.range.count), "the node, header and all")
        XCTAssertEqual(try XCTUnwrap(part.origin).sourceRange, node.range)
        controller.fragments.close(id, animated: false)
    }

    /// A node taken out of the tree opens with the UEFI Structure tool on in
    /// its panel and the tree's first level open; a part opened any other way
    /// opens with no tool.
    func testANodeOpenedAsAPanelOpensWithItsTreeShown() throws {
        let controller = try open(UEFITestImage.make())
        let volume = try node(atRow: 0)
        try session().openNodeInPanel(for: volume.id, body: false)
        let id = try XCTUnwrap(controller.fragments.expanded, "the panel is raised")
        let surface = try XCTUnwrap(controller.fragments.surface(id))
        XCTAssertTrue(surface.tools.session is UEFIToolSession, "the UEFI tool is on in the panel")
        let tree = try XCTUnwrap(descendants(of: surface.tools.panel, NSOutlineView.self).first)
        XCTAssertTrue(pumpUntil(5) {
            tree.numberOfRows > 1 && tree.isItemExpanded(tree.item(atRow: 0))
        }, "the volume's row is open: \(tree.numberOfRows) rows")
        controller.fragments.close(id, animated: false)

        let pane = controller.windowModel.pane1
        controller.openPart(named: "copy", from: pane, source: 0..<0x100, codec: CopyPartCodec())
        let other = try XCTUnwrap(controller.fragments.expanded)
        XCTAssertNil(controller.fragments.surface(other)?.tools.session, "a part opened otherwise has no tool")
        controller.fragments.close(other, animated: false)
    }

    /// The triangle folds and unfolds on every click, however quick: two of
    /// them are not a request to open the node.
    func testADoubleClickOnTheTriangleOpensNothing() throws {
        let controller = try open(UEFITestImage.make())
        let outline = try outline()
        let window = try XCTUnwrap(self.window)
        XCTAssertTrue(outline.isExpandable(try XCTUnwrap(outline.item(atRow: 0))))

        let triangle = outline.frameOfOutlineCell(atRow: 0)
        let point = outline.convert(NSPoint(x: triangle.midX, y: triangle.midY), to: nil)
        outline.mouseDown(with: mouse(.leftMouseDown, at: point, window: window, clickCount: 2))

        XCTAssertFalse(pumpUntil(0.5) { controller.fragments.expanded != nil }, "no panel was raised")
    }

    /// The same bytes can be saved to a file instead: the node, and its body
    /// alone, offered under the name its panel would have.
    func testANodeAndItsBodySaveToAFile() throws {
        let controller = try open(UEFITestImage.make())
        let node = try node(atRow: 0)
        try XCTSkipIf(node.header.isEmpty, "this node has no header to leave behind")
        let bytes = UEFITestImage.make()

        for body in [false, true] {
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("node-save-\(UUID().uuidString).bin")
            defer { try? FileManager.default.removeItem(at: destination) }
            var suggested: String?
            controller.toolSavePanel = { panel in
                suggested = panel.nameFieldStringValue
                return destination
            }

            try session().saveNode(for: node.id, body: body)
            XCTAssertTrue(pumpUntil(2) { FileManager.default.fileExists(atPath: destination.path) },
                          "the file is written")

            let range = body ? node.body : node.range
            XCTAssertEqual([UInt8](try Data(contentsOf: destination)),
                           Array(bytes[Int(range.lowerBound)..<Int(range.upperBound)]))
            XCTAssertEqual(suggested?.hasSuffix(body ? " body.bin" : ".bin"), true, suggested ?? "")
        }
        controller.toolSavePanel = nil
    }

    /// The tree's own menu is where a reader reaches them.
    func testTheTreeMenuOffersBothOnANodeWithAHeader() throws {
        _ = try open(UEFITestImage.make())
        let node = try node(atRow: 0)
        XCTAssertNotNil(UEFIPresenter.nodeOpenTitle(for: node, body: false))
        XCTAssertEqual(UEFIPresenter.nodeOpenTitle(for: node, body: true) != nil,
                       !node.header.isEmpty,
                       "a body is offered exactly where there is a header to leave behind")
    }

    // MARK: - The ME region's sub-tree (Design/ME_REGION_IN_UEFI_TREE_PLAN.md)

    /// What a row says in the Name column — the node's title for a UEFI row,
    /// the curated title for an ME row.
    private func titleText(_ outline: NSOutlineView, row: Int) -> String? {
        (outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)?
            .textField?.stringValue
    }

    /// The analysis a test parks in the pane's cache: an identity, one FPT
    /// region with a range, and nothing else — enough for a mappable row and an
    /// info leaf. Decoded the way the engine hands it, so no internal
    /// initializers are needed.
    /// `emptyRegionNamed` adds an erased region beside the real one — a row
    /// whose section holds nothing, which the panel draws grey. `withEFSVolume`
    /// adds a volume whose file names come from the table in the database, so
    /// the reading has a reason to reach for it. Both are off by default: the
    /// other tests count this sub-tree's rows.
    private func meAnalysisFixture(
        emptyRegionNamed empty: String? = nil, withEFSVolume: Bool = false
    ) throws -> FirmwareAnalysis {
        var regions: [[String: Any]] = [
            ["id": 0, "name": "FTPR", "offset": 0x1000, "size": 0x1000, "flags": 0x8000],
        ]
        if let empty {
            regions.append(["id": 1, "name": empty, "offset": 0x2000, "size": 0, "flags": 0])
        }
        var base: [String: Any] = [
            "family": "csme",
            "variant": "CSME",
            "version": ["major": 15, "minor": 40, "hotfix": 37, "build": 3121],
            "release": "production",
            "type": "region",
            "sku": "",
            "platform": "",
            "sizeBytes": 0x2000,
            "regions": regions,
            "issues": [],
            // The one field in the identity's list that carries a status rather
            // than just a value: it is drawn bold and coloured, and the tone it
            // is drawn by is shared with the Summary tab.
            "mfsState": "configured",
        ]
        if withEFSVolume {
            // A volume whose file list is not in its own bytes: naming its rows
            // costs the `FileTable` this suite's source refuses, which is what
            // makes the reading reach for the database at all.
            base["efsVolume"] = [
                "offset": 0x2000, "pageSize": 0x1000, "systemPageCount": 1,
                "dataPageCount": 4, "scratchPageCount": 1,
                "scratchPagesEmpty": true, "dataPageCountMatchesSystem": true,
                "dictionary": 1, "revision": 1, "unknown1": 0, "dictionaryRevision": 1,
                "dataPagesCommitted": 4, "dataPagesReserved": 0,
                "systemHeaderCRCValid": true, "indexesCRCValid": true,
                "firstIndexPaddingEmpty": true, "dataPageOrder": [0, 1, 2, 3],
                "dataPageHeaderCRCsValid": true, "dataPageFooterCRCsValid": true,
            ]
        }
        return try JSONDecoder().decode(
            FirmwareAnalysis.self,
            from: JSONSerialization.data(withJSONObject: base))
    }

    /// Opens the ME-region image, parks a cached analysis, and opens the region
    /// onto its sub-tree, returning the outline once the sub-tree is on screen.
    ///
    /// The image is an Intel image, so the tree folds the "Intel image" root
    /// into the title and the outline's top level is the root's children — the
    /// descriptor and the ME region, two rows. The ME region is already at the
    /// top level; opening it runs the shared analysis (a cache hit reads
    /// nothing) and presents the curated sub-tree as its children, so the open
    /// lands in the same step and the reveal that follows has already selected
    /// the first root.
    private func openMERegion(
        analysis: FirmwareAnalysis? = nil, image: [UInt8]? = nil
    ) throws -> NSOutlineView {
        let controller = try open(image ?? UEFITestImage.intelImageWithME())
        let cached = try analysis ?? meAnalysisFixture()
        controller.windowModel.pane1.uefiState.setCachedMEAnalysis(
            cached, meRegion: 0x1000..<0x2000)
        let outline = try outline()
        let meRow = try XCTUnwrap(
            (0..<outline.numberOfRows).first { (try? node(atRow: $0))?.kind == .region },
            "the descriptor maps an ME region")
        // A reader opens the region by clicking its disclosure triangle, which
        // asks the delegate `shouldExpandItem` — the seam that starts the ME
        // analysis. The test invokes that delegate method directly, the way the
        // outline would on a click, so the analysis runs and the row opens onto
        // the sub-tree it presents.
        let vc = try XCTUnwrap(session().viewController as? UEFIToolViewController)
        let item = outline.item(atRow: meRow)
        _ = vc.outlineView(outline, shouldExpandItem: item as Any)
        let open = pumpUntil(5) { outline.numberOfRows >= 5 }
        XCTAssertTrue(open,
                      "the ME region opened onto its roots: \(outline.numberOfRows) rows")
        return outline
    }

    /// The ME region node is the graft point: opening it runs the shared ME
    /// analysis and presents the curated sub-tree as its children, in place of
    /// a raw-area scan the tree would otherwise find nothing in.
    func testTheMERegionExpandsToTheMESubTree() throws {
        let outline = try openMERegion()
        // The three roots the curator presents, in its order — the identity,
        // the regions, and the checksums — not a raw-area scan. They sit under
        // the ME region (row 1), after the descriptor (row 0).
        XCTAssertEqual((2..<outline.numberOfRows).map { titleText(outline, row: $0) },
                       ["Firmware", "Regions (FPT)", "Checksums"])
    }

    /// A row of the sub-tree that stands for bytes publishes a zone for its own
    /// range, the way the ME Analyzer does — and the host brings it on screen
    /// the way it already does for a UEFI node.
    func testSelectingAMappableMENodePublishesItsRange() throws {
        let outline = try openMERegion()
        let pane = try XCTUnwrap(controller?.windowModel.pane1)

        // The region is under the "Regions (FPT)" root, which is opened first.
        let regionsRow = try XCTUnwrap(
            (0..<outline.numberOfRows).first { titleText(outline, row: $0) == "Regions (FPT)" })
        outline.expandItem(outline.item(atRow: regionsRow))
        window?.layoutIfNeeded()
        let ftpRow = try XCTUnwrap(
            (0..<outline.numberOfRows).first { titleText(outline, row: $0) == "FTPR" })
        outline.selectRowIndexes(IndexSet(integer: ftpRow), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()

        XCTAssertEqual(pane.zones.zones.map(\.id), ["1/0"], "one zone, the node's own")
        XCTAssertEqual(pane.zones.zones.map(\.range), [0x1000..<0x2000],
                       "the region's range, as the analysis gave it")
        XCTAssertEqual(pane.zones.focus, "1/0")
    }

    /// A click on an ME row's zone in the dump keeps its row selected and its
    /// zone in focus, the detail on the row. The zone on screen is only ever
    /// the selected row's own: folding the branch it sits in takes the
    /// selection, the ME focus and the zone with it — so the click lands on
    /// the row the table is already on.
    func testClickingAnMEZoneInTheDumpKeepsItsRow() throws {
        let outline = try openMERegion()
        let pane = try XCTUnwrap(controller?.windowModel.pane1)
        let regionsRow = try XCTUnwrap(
            (0..<outline.numberOfRows).first { titleText(outline, row: $0) == "Regions (FPT)" })
        let regions = outline.item(atRow: regionsRow)
        outline.expandItem(regions)
        window?.layoutIfNeeded()
        let ftpRow = try XCTUnwrap(
            (0..<outline.numberOfRows).first { titleText(outline, row: $0) == "FTPR" })
        outline.selectRowIndexes(IndexSet(integer: ftpRow), byExtendingSelection: false)
        followUEFISelection(controller)
        XCTAssertEqual(pane.zones.focus, "1/0", "the row's zone is in the dump")

        controller?.tools.zoneSelected("1/0", in: pane)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        XCTAssertEqual(outline.selectedRow, ftpRow, "the row stays selected")
        XCTAssertEqual(pane.zones.zones.map(\.id), ["1/0"], "its zone is the one in the dump")
        XCTAssertEqual(pane.zones.focus, "1/0", "and in focus")
        let panel = try XCTUnwrap(controller?.tools.panel)
        XCTAssertTrue(shownTexts(panel).contains("FTPR"), "the detail is the row's")

        // Folded, the zone goes with the selection: nothing is left to click.
        outline.collapseItem(regions)
        followUEFISelection(controller)
        XCTAssertTrue(pane.zones.zones.isEmpty, "folding the row's branch takes its zone")
    }

    /// A row that stands for no bytes — the identity — publishes no zone and
    /// shows its fields in the detail only.
    func testSelectingAnInfoLeafMENodePublishesNoZone() throws {
        let outline = try openMERegion()
        let pane = try XCTUnwrap(controller?.windowModel.pane1)

        // The open's reveal already settled on the first root, the identity, so
        // a plain re-select would be a change of nothing the outline does not
        // report. Deselect first, so settling back on the identity is a real
        // selection — the one that reads its detail and says what the map holds.
        let firmwareRow = try XCTUnwrap(
            (0..<outline.numberOfRows).first { titleText(outline, row: $0) == "Firmware" })
        outline.deselectAll(nil)
        outline.selectRowIndexes(IndexSet(integer: firmwareRow), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()

        XCTAssertTrue(pane.zones.zones.isEmpty, "an info leaf has no range to publish")
        // Its fields are in the detail, the way the ME Analyzer shows them.
        let panel = try XCTUnwrap(controller?.tools.panel)
        let text = shownTexts(panel)
        XCTAssertTrue(text.contains("Family"), "the identity's fields: \(text)")
        XCTAssertTrue(text.contains("CSME"), "\(text)")
    }

    /// A caret inside the ME region is the sub-tree's to place, not the region
    /// node's. The sub-tree's rows are presented under the region rather than
    /// parsed into the UEFI tree, so the deepest node the tree can find inside
    /// the region is the region itself — and the reveal asks the ME half first.
    func testRevealingACaretInsideTheMERegionPicksTheSubTreesRow() throws {
        let outline = try openMERegion()
        let pane = try XCTUnwrap(controller?.windowModel.pane1)

        // 0x1000 is the FPT region the fixture's analysis gives a range for.
        pane.moveCaret(to: 0x1000)
        try session().revealNodeAtCaret()

        XCTAssertTrue(pumpUntil(5) {
            outline.selectedRow >= 0 && titleText(outline, row: outline.selectedRow) == "FTPR"
        }, "the reveal settled on the sub-tree's row, not the region: \(outline.selectedRow)")
        XCTAssertEqual(pane.zones.focus, "1/0", "and published the row's own zone")
    }

    /// A caret inside an ME region nobody has opened is still the sub-tree's to
    /// place. The rows that could own the byte do not exist yet, so the reveal
    /// opens the region rather than answering with the node above it, and
    /// settles on the row once the sub-tree is there.
    func testRevealingIntoAnUnopenedMERegionOpensItAndPicksTheRow() throws {
        let controller = try open(UEFITestImage.intelImageWithME())
        controller.windowModel.pane1.uefiState.setCachedMEAnalysis(
            try meAnalysisFixture(), meRegion: 0x1000..<0x2000)
        let outline = try outline()
        let pane = controller.windowModel.pane1

        // The descriptor and the region are the whole tree: the region is shut.
        XCTAssertEqual(outline.numberOfRows, 2, "the region has not been opened")

        pane.moveCaret(to: 0x1000)
        try session().revealNodeAtCaret()

        XCTAssertTrue(pumpUntil(5) {
            outline.selectedRow >= 0 && titleText(outline, row: outline.selectedRow) == "FTPR"
        }, "the reveal opened the region and settled on its row: \(outline.selectedRow)")
        XCTAssertEqual(pane.zones.focus, "1/0", "and published the row's own zone")
    }

    /// When the reading fails there is no sub-tree to place the caret in, and
    /// the nearest node above it is the region — so the reveal lands there
    /// rather than nowhere. The fixture's ME region is erased, which is what
    /// makes the reading fail; the failure itself is said under the tree.
    func testARevealWhoseReadingFailsFallsBackToTheRegionNode() throws {
        // No cached analysis, so the open has to read the region — and the
        // region holds a manifest, which the analysis names out of the firmware
        // database, which this suite's offline source refuses.
        let controller = try open(UEFITestImage.intelImageWithReadableME())
        let outline = try outline()
        let pane = controller.windowModel.pane1
        XCTAssertEqual(outline.numberOfRows, 2, "the descriptor and the region")

        pane.moveCaret(to: 0x1000)
        try session().revealNodeAtCaret()

        XCTAssertTrue(pumpUntil(5) { outline.selectedRow == 1 },
                      "the reveal fell back to the region node: \(outline.selectedRow)")
        XCTAssertEqual(try node(atRow: outline.selectedRow).kind, .region,
                       "the region stands for the bytes the caret is in")
        XCTAssertEqual(outline.numberOfRows, 2,
                       "and nothing was opened onto: the reading failed")
    }

    /// A reveal that moves off an ME row takes that row's zone off the dump —
    /// and puts nothing in its place. Publishing the new node's own zone instead
    /// would be what makes the host bring it on screen, and what it brings is
    /// the *start* of it: for a node the caret sits deep inside, that is a jump
    /// away from the byte the reveal was asked about.
    func testARevealOffAnMERowClearsTheZoneMap() throws {
        let outline = try openMERegion()
        let pane = try XCTUnwrap(controller?.windowModel.pane1)

        // An ME row that stands for bytes, so there is a zone to lose.
        let regionsRow = try XCTUnwrap(
            (0..<outline.numberOfRows).first { titleText(outline, row: $0) == "Regions (FPT)" })
        outline.expandItem(outline.item(atRow: regionsRow))
        window?.layoutIfNeeded()
        let ftpRow = try XCTUnwrap(
            (0..<outline.numberOfRows).first { titleText(outline, row: $0) == "FTPR" })
        outline.selectRowIndexes(IndexSet(integer: ftpRow), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        XCTAssertEqual(pane.zones.zones.map(\.id), ["1/0"], "the ME row's zone is up")

        // The caret moves into the descriptor, off the ME region entirely, so
        // the reveal crosses to a UEFI node.
        pane.moveCaret(to: 0x50)
        try session().revealNodeAtCaret()

        XCTAssertTrue(pumpUntil(5) { pane.zones.zones.isEmpty },
                      "the zone went with the row it stood for: "
                      + "\(pane.zones.zones.map(\.id))")
        XCTAssertEqual(pane.zones.focus, nil, "and nothing took its place")
    }

    /// A row whose section holds nothing reads grey — the whole row, every
    /// column, the way the ME Analyzer draws it. Setting it in the cell is the
    /// only way the model's `isEmptySection` can reach this panel:
    /// `ToolRowMarks` carries a problem, badges and a tooltip, and no colour.
    func testAnEmptyMESectionReadsGrey() throws {
        let outline = try openMERegion(analysis: meAnalysisFixture(emptyRegionNamed: "MFS"))

        let regionsRow = try XCTUnwrap(
            (0..<outline.numberOfRows).first { titleText(outline, row: $0) == "Regions (FPT)" })
        outline.expandItem(outline.item(atRow: regionsRow))
        window?.layoutIfNeeded()

        func nameColor(ofRowTitled title: String) throws -> NSColor? {
            let row = try XCTUnwrap(
                (0..<outline.numberOfRows).first { titleText(outline, row: $0) == title },
                "the row titled \(title)")
            let cell = try XCTUnwrap(
                outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)
            return cell.textField?.textColor
        }

        XCTAssertEqual(try nameColor(ofRowTitled: "MFS"), .secondaryLabelColor,
                       "a section holding nothing is a place in the layout, not one to read")
        XCTAssertEqual(try nameColor(ofRowTitled: "FTPR"), .labelColor,
                       "and one that holds something reads normally")
    }

    /// An ME row's second fact — how many things it holds — reaches the detail
    /// when the row has no fields to say it with. A group carries none, so its
    /// heading is the whole of what the detail can say about it, and without
    /// this the count would be nowhere in the panel.
    func testTheDetailCarriesAGroupsCount() throws {
        let outline = try openMERegion()
        let panel = try XCTUnwrap(controller?.tools.panel)
        func detailText() -> [String] {
            shownTexts(panel)
        }

        // A group row, which has nothing but its count to say.
        let regionsRow = try XCTUnwrap(
            (0..<outline.numberOfRows).first { titleText(outline, row: $0) == "Regions (FPT)" })
        outline.selectRowIndexes(IndexSet(integer: regionsRow), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        XCTAssertTrue(detailText().contains("Regions (FPT) · 1 region"),
                      "a group's count has nowhere else to be: \(detailText())")

        // And a row that stands for bytes does not repeat itself: its heading
        // is its name, and the fields below it carry the offset and the size.
        outline.expandItem(outline.item(atRow: regionsRow))
        window?.layoutIfNeeded()
        let ftpRow = try XCTUnwrap(
            (0..<outline.numberOfRows).first { titleText(outline, row: $0) == "FTPR" })
        outline.selectRowIndexes(IndexSet(integer: ftpRow), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()
        let text = detailText()
        XCTAssertTrue(text.contains("FTPR"), "the row is named: \(text)")
        XCTAssertFalse(text.contains("FTPR · 0x1000 · 0x1000"),
                       "and its heading is not the fields under it said twice: \(text)")
    }

    /// A reading that could not reach the database is not asked again on the
    /// next re-presentation. The answer would be the same, and every attempt
    /// costs the repository's own timeout while the reader waits behind it.
    func testAFailedNameFetchIsNotAskedAgain() throws {
        let outline = try openMERegion(analysis: meAnalysisFixture(withEFSVolume: true))
        let source = try XCTUnwrap(offlineSource)

        // A volume whose names come from the table, and a table the source
        // cannot hand over: the reading asks once, and the ask fails.
        XCTAssertTrue(pumpUntil(5) { source.fetches == 1 },
                      "the reading asked the database: \(source.fetches)")

        // Selecting the Checksums row is what asks for the digests, and their
        // landing re-presents the sub-tree — the re-presentation that used to
        // ask the database a second time. (This is `MEACurator.pendingValue`,
        // the placeholder the group carries until they arrive.)
        let checksumsRow = try XCTUnwrap(
            (0..<outline.numberOfRows).first { titleText(outline, row: $0) == "Checksums" })
        outline.selectRowIndexes(IndexSet(integer: checksumsRow), byExtendingSelection: false)
        followUEFISelection(controller)

        let panel = try XCTUnwrap(controller?.tools.panel)
        XCTAssertTrue(pumpUntil(5) {
            !shownTexts(panel).contains("Loading…")
        }, "the digests landed, so the sub-tree has been presented again")
        XCTAssertEqual(source.fetches, 1,
                       "and the database was not asked a second time for it")
    }

    /// A count a `@MainActor` closure can add to.
    private final class Tally { var count = 0 }

    /// A source that can announce a new firmware database on demand, and counts
    /// how often it was asked for one — the count is what says a panel went back
    /// to the database at all.
    private final class AnnouncingSource: MEADataSource, @unchecked Sendable {
        private let stream: AsyncStream<Void>
        private let announce: AsyncStream<Void>.Continuation
        private let lock = NSLock()
        private var count = 0

        var fetches: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }

        init() {
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            self.stream = stream
            self.announce = continuation
        }

        private func counted() -> MEADataError {
            lock.lock()
            count += 1
            lock.unlock()
            return .offline(underlying: "test offline")
        }

        func database() async throws -> MEADatabase { throw counted() }
        func fileTable() async throws -> FileTable { throw counted() }
        func databaseChanges() async -> AsyncStream<Void> { stream }
        func aNewDatabaseHasArrived() { announce.yield() }
    }

    /// A firmware database that has been replaced makes every analysis made
    /// against the old one a description of a world that is gone — the
    /// identification, the names and the known-bad hashes all came out of that
    /// file. The cache drops it on that event itself, so every panel finds it
    /// gone rather than only the one that happened to be running.
    func testANewDatabaseDropsTheCachedAnalysis() async throws {
        let source = AnnouncingSource()
        UEFIToolSession.dataSource = source
        let state = PaneUEFIState()
        state.setCachedMEAnalysis(try meAnalysisFixture(), meRegion: 0x1000..<0x2000)
        XCTAssertNotNil(state.cachedMEAnalysis(), "the analysis is cached")

        source.aNewDatabaseHasArrived()
        await awaitUntil(5) { state.cachedMEAnalysis() == nil }
        XCTAssertNil(state.cachedMEAnalysis(), "and the new database dropped it")
    }

    /// The analysis reads the flash descriptor as well: whether End of
    /// Manufacturing closes depends on its rights.
    func testAnEditOfTheDescriptorDropsTheCachedAnalysis() throws {
        let state = PaneUEFIState()
        state.setCachedMEAnalysis(try meAnalysisFixture(), meRegion: 0x8000..<0x9000)
        state.invalidate(.overwrite(range: 0x5000..<0x5010))
        XCTAssertNotNil(state.cachedMEAnalysis(), "neither the descriptor nor the region")
        state.invalidate(.overwrite(range: 0x80..<0x84))
        XCTAssertNil(state.cachedMEAnalysis())
        state.setCachedMEAnalysis(try meAnalysisFixture(), meRegion: 0x8000..<0x9000)
        state.invalidate(.overwrite(range: 0x1080..<0x1084))
        XCTAssertNil(state.cachedMEAnalysis(), "the second copy of the descriptor")
    }

    /// With no region known the analysis read the whole file.
    func testAnyEditDropsAnAnalysisOfTheWholeFile() throws {
        let state = PaneUEFIState()
        state.setCachedMEAnalysis(try meAnalysisFixture(), meRegion: nil)
        state.invalidate(.overwrite(range: 0x9_0000..<0x9_0010))
        XCTAssertNil(state.cachedMEAnalysis())
    }

    /// The UEFI panel refreshes what it is showing when the firmware database is
    /// replaced, the way the ME Analyzer re-runs its analysis: the names those
    /// rows wear came out of the file that was just superseded. The pane's cache
    /// drops the analysis on the same event, so the reading has to be made again
    /// rather than taken from it.
    ///
    /// The image's region holds a real manifest, which is what makes the reading
    /// reach the database at all — an erased one parses and never asks.
    func testANewDatabaseMakesTheUEFIPanelReadTheRegionAgain() throws {
        let source = AnnouncingSource()
        UEFIToolSession.dataSource = source
        _ = try openMERegion(analysis: meAnalysisFixture(),
                             image: UEFITestImage.intelImageWithReadableME())
        XCTAssertEqual(source.fetches, 0,
                       "a cached analysis was presented, so nothing was read")

        source.aNewDatabaseHasArrived()
        XCTAssertTrue(pumpUntil(5) { source.fetches > 0 },
                      "the new database made the panel read the region again")
        XCTAssertEqual(source.fetches, 1, "once")
    }

    /// The detail draws a value that carries a status the way the Summary tab
    /// draws it — bold, and in the app's colour for that status. File System
    /// State is the field that carries one, and it reaches this panel through
    /// the same shared tone the Summary's row carries, which is what keeps the
    /// two halves of the app saying the same thing about it.
    func testAStatusValueIsDrawnBoldAndColoured() throws {
        let outline = try openMERegion()
        let panel = try XCTUnwrap(controller?.tools.panel)

        // The identity root, whose fields carry the File System State.
        let firmwareRow = try XCTUnwrap(
            (0..<outline.numberOfRows).first { titleText(outline, row: $0) == "Firmware" })
        outline.selectRowIndexes(IndexSet(integer: firmwareRow), byExtendingSelection: false)
        followUEFISelection(controller)
        window?.layoutIfNeeded()

        let value = try XCTUnwrap(
            descendants(of: panel, ToolFieldRow.self).first { $0.valueText.contains("Configured") },
            "the detail shows the File System State")
        let text = value.attributedValue
        XCTAssertTrue(text.string.contains("\u{FFFC}"),
                      "led by the tick a passed check carries: \(text.string)")
        let index = (text.string as NSString).range(of: "Configured").location
        XCTAssertEqual(text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor,
                       SemanticColors.good, "a settled state reads in the app's green")
        let font = text.attribute(.font, at: index, effectiveRange: nil) as? NSFont
        XCTAssertEqual(font?.fontDescriptor.symbolicTraits.contains(.bold), true,
                       "and bold, so the state reads at a glance")
    }

    /// Two panels on one file ask for the region in the same moment — the UEFI
    /// Structure opening it, the ME Analyzer re-parsing on the switch to it —
    /// and the pane's cache runs that ask once: the second caller waits on the
    /// first reading instead of starting its own. The read behind it is the
    /// largest the app makes, a whole region.
    func testTwoAsksForOneRegionReadItOnce() async throws {
        let state = PaneUEFIState()
        let analysis = try meAnalysisFixture()
        let reads = Tally()

        @Sendable @MainActor func ask() async -> Result<FirmwareAnalysis, Error> {
            await state.meAnalysis(for: 0x1000..<0x2000) {
                reads.count += 1
                // Long enough that the second ask arrives while this one runs,
                // which is the whole point: the two are in the same moment.
                try? await Task.sleep(nanoseconds: 50_000_000)
                return .success(analysis)
            }
        }

        async let first = ask()
        async let second = ask()
        let (one, other) = await (first, second)

        XCTAssertEqual(reads.count, 1, "the region was read once, not twice")
        XCTAssertEqual(try one.get().version.text, analysis.version.text,
                       "and both callers were answered")
        XCTAssertEqual(try other.get().version.text, analysis.version.text)
    }

    /// An edit inside the region drops the reading in flight with the cache:
    /// what it is reading is no longer what the file holds, so a panel asking
    /// again must not join it.
    func testAnEditInsideTheRegionDropsTheReadingInFlight() async throws {
        let state = PaneUEFIState()
        let analysis = try meAnalysisFixture()
        let reads = Tally()

        @Sendable @MainActor func ask() async -> Result<FirmwareAnalysis, Error> {
            await state.meAnalysis(for: 0x1000..<0x2000) {
                reads.count += 1
                try? await Task.sleep(nanoseconds: 50_000_000)
                return .success(analysis)
            }
        }

        async let before = ask()
        // The reading has begun, which is what says its marker is up: the marker
        // is set before the work it stands for is handed to the engine.
        await awaitUntil(5) { reads.count == 1 }
        state.invalidate(.overwrite(range: 0x1400..<0x1401))

        // Asked after the edit, so it must not join what the edit invalidated.
        // Started here rather than alongside the first: a second ask that raced
        // the edit would be testing the wrong thing.
        async let after = ask()
        _ = await (before, after)
        XCTAssertEqual(reads.count, 2, "the ask after the edit read the region again")
    }

    /// A table with a line under it — the BIOS access masks' verdict — builds
    /// that line before the list holds it. A constraint from it to the list
    /// then throws, and AppKit swallowing the throw inside a main-actor task
    /// leaves the concurrency runtime pointing at a task that is gone: the
    /// next `MainActor.assumeIsolated` anywhere crashes.
    /// A double click on a section's line opens it, and leaves it open: the
    /// second press of a double click is not a second toggle.
    func testADoubleClickOnASectionOpensIt() throws {
        let table = UEFIDetailTable(title: "Straps", symbol: "switch.2", columns: ["Field", "Value"],
                                    rows: [[.init("A_FIELD"), .init("1")]],
                                    sections: [.init(title: "PCHSTRP0", rows: 0..<1)])
        let view = DetailTableView(table: table, onFollow: { _ in })
        let window = makeTestWindow(width: 400, height: 200)
        window.contentView?.addSubview(view)
        view.frame = NSRect(origin: .zero, size: view.intrinsicContentSize)
        view.layoutSubtreeIfNeeded()
        let line = try XCTUnwrap(view.sectionRows.first)
        let point = line.convert(NSPoint(x: 4, y: 4), to: nil)

        line.mouseDown(with: mouse(.leftMouseDown, at: point, window: window, clickCount: 1))
        XCTAssertEqual(view.openSections, ["PCHSTRP0"], "the first press opens the section")
        line.mouseDown(with: mouse(.leftMouseDown, at: point, window: window, clickCount: 2))
        XCTAssertEqual(view.openSections, ["PCHSTRP0"], "the second press of a double click leaves it open")
        line.mouseDown(with: mouse(.leftMouseDown, at: point, window: window, clickCount: 1))
        XCTAssertEqual(view.openSections, [], "a click after that folds it")
    }

    func testATableWithANoteShowsTheNoteUnderIt() throws {
        let controller = UEFIToolViewController()
        _ = controller.view
        let table = UEFIDetailTable(title: "BIOS access", symbol: "lock",
                                    columns: ["Region", "Read"], rows: [[.init("BIOS"), .init("yes", tone: .yes)]],
                                    note: "The host may read and write every region.")
        controller.show(image: nil, tree: nil, focus: nil,
                        detail: UEFINodeDetail(title: "Descriptor", fields: [UEFIDetailField("Size", "0x1000")],
                                               tables: [table]),
                        catalogue: .empty, badChecksums: [:], canWrite: false, isBuilding: false,
                        rowsChanged: false)

        let labels = descendants(of: controller.view, ToolWrappingLabel.self)
        let note = try XCTUnwrap(labels.first { $0.stringValue == table.note }, "the note is drawn under its table")
        XCTAssertEqual(note.textColor, .labelColor, "in the ordinary colour, as the rows above it")
    }

    /// What an EC event means can run to a sentence: its column wraps, and
    /// the whole table stays within the panel instead of running past it.
    func testAWrappingColumnKeepsTheTableWithinThePanel() throws {
        let meaning = Array(repeating: "the battery reported a temperature outside its limits", count: 3)
            .joined(separator: ", and ")
        var table = UEFIDetailTable(title: "Event log", symbol: "list.bullet",
                                    columns: ["#", "Event", "Meaning", "Data"],
                                    rows: [[.init("1"), .init("0x21"), .init(meaning), .init("00 11 22 33")],
                                           [.init("2"), .init("0x05"), .init("Lid opened"), .init("00")]])
        table.wrapColumn = 2
        let controller = UEFIToolViewController()
        controller.view.frame = NSRect(x: 0, y: 0, width: 420, height: 600)
        controller.show(image: nil, tree: nil, focus: nil,
                        detail: UEFINodeDetail(title: "EC", fields: [UEFIDetailField("Size", "0x1000")],
                                               tables: [table]),
                        catalogue: .empty, badChecksums: [:], canWrite: false, isBuilding: false,
                        rowsChanged: false)
        let window = makeTestWindow(width: 420, height: 600)
        window.contentView = controller.view
        controller.view.layoutSubtreeIfNeeded()
        controller.view.layoutSubtreeIfNeeded()

        let view = try XCTUnwrap(descendants(of: controller.view, DetailTableView.self).first)
        let scroll = try XCTUnwrap(view.enclosingScrollView, "the table sits in the detail's scroll view")
        let visible = view.convert(view.bounds, to: scroll.contentView)
        XCTAssertLessThanOrEqual(visible.maxX, scroll.contentView.bounds.maxX + 0.5,
                                 "the table ends within the panel")
        let rows = view.selectableRows.compactMap { $0 as? NSView }
        let long = try XCTUnwrap(rows.first { ($0 as? DetailTableRow)?.cells.contains { $0.text == meaning } == true })
        let short = try XCTUnwrap(rows.first { ($0 as? DetailTableRow)?.cells.contains { $0.text == "Lid opened" } == true })
        XCTAssertGreaterThan(long.frame.height, short.frame.height * 1.8,
                             "the long meaning runs onto further lines")
        XCTAssertLessThan(view.intrinsicContentSize.height, 600, "and the table grows only by those lines")
    }
}

/// A 4 KiB FFSv2 volume with one sectioned file in it, built byte by byte — the
/// app suite's own fixture, since the parser package's builders do not ship.
///
/// The layout the parse is checked against:
///
/// ```
/// 0x00  volume header, 0x48 long: base header + a two-entry block map
/// 0x48  file "MyDriver" (0x44)
/// 0x60    name section "MyDriver"
/// 0x78    raw section
/// 0x8C  padding to the next eight-byte boundary
/// 0x90  free space to the end of the volume
/// ```
///
/// `HeaderLength` covers the block map, so the body starts at `ALIGN8(0x48)` —
/// past the map, on the first file (§3.2).
enum UEFITestImage {
    static func make() -> [UInt8] {
        let volumeLength: UInt64 = 0x1000
        var image = [UInt8](repeating: 0xFF, count: Int(volumeLength))

        // The volume header: the file system GUID, the length, the signature,
        // the erase polarity, and a block map that agrees with the length.
        // `HeaderLength` spans the base header and the block map, so the body
        // starts past it (§3.2).
        var header: [UInt8] = []
        header += [UInt8](repeating: 0, count: 0x10)
        header += KnownGUIDs.ffsV2.bytes
        header += u64(volumeLength)
        header += u32(0x4856_465F)          // _FVH
        header += u32(0x0000_0800)          // erase polarity
        header += u16(0x48)                 // header length, over the block map
        header += u16(0)                    // checksum, filled in below
        header += u16(0)                    // no extended header
        header += [0, 2]                    // reserved, revision 2
        header += u32(1)                    // block map: one block…
        header += u32(UInt32(volumeLength)) // …of this size
        header += u32(0)                    // …terminated by the {0, 0} pair
        header += u32(0)
        // The sum covers the whole `HeaderLength` (§3.3).
        let checksum = Checksums.checksum16(header) ?? 0
        header[0x32] = UInt8(truncatingIfNeeded: checksum)
        header[0x33] = UInt8(truncatingIfNeeded: checksum >> 8)
        image.replaceSubrange(0x00..<0x48, with: header)

        // The file: a driver, named by its user-interface section.
        image.replaceSubrange(0x48..<0x8C, with: file())
        return image
    }

    /// The same volume with 4 KiB of erased bytes behind it. Two things at the
    /// top level rather than one, so the parser groups them under the "UEFI
    /// image" root it invents for exactly that case — which is the shape the
    /// panel folds into its title.
    static func withTrailingPadding() -> [UInt8] {
        make() + [UInt8](repeating: 0xFF, count: 0x1000)
    }

    /// A volume whose one file (a firmware volume image, with a data
    /// checksum) holds the volume `make()` builds. Every checksum is left
    /// zero: `uefi_fix_checksum` with `all: true` puts them right.
    static func nested() -> [UInt8] {
        let inner = make()
        var header = Array(inner[0..<0x48])
        header.replaceSubrange(0x20..<0x28, with: u32(0x2000) + u32(0))   // length
        header.replaceSubrange(0x3C..<0x40, with: u32(0x2000))            // block size
        header[0x32] = 0
        header[0x33] = 0
        var file = EFIGUID(low: 0x0000_0000_0000_0003, high: 0x0000_0000_0000_0004).bytes
        file += [0, 0, 0x0B, 0x40]             // checksums, a volume image, a data checksum
        file += u24(UInt32(24 + 4 + inner.count))
        file += [0xF8]
        file += u24(UInt32(4 + inner.count))
        file += [0x17]                         // a firmware volume image section
        file += inner
        var image = [UInt8](repeating: 0xFF, count: 0x2000)
        image.replaceSubrange(0..<0x48, with: header)
        image.replaceSubrange(0x48..<(0x48 + file.count), with: file)
        return image
    }

    /// Two volumes back to back: two branches a reader can open at once.
    static func withTwoVolumes() -> [UInt8] {
        make() + make()
    }

    /// A whole SPI dump: a flash descriptor with a master section and a VSCC
    /// table, a BIOS region holding the volume above, and nothing else. What
    /// the descriptor's own detail is read from.
    /// An image with no volume, only a Dell DVAR store in erased bytes: the
    /// declaration of a namespace, three copies of variable 0x40 — the last
    /// one stored — and one of 0x50, deleted. Every field after the
    /// signature is stored as its complement.
    static func dvarImage() -> [UInt8] {
        let namespace: [UInt8] = [0xE0, 0xCE, 0x7A, 0x41, 0xA9, 0x6F, 0x82, 0x4A,
                                  0x99, 0xD7, 0xF9, 0xB1, 0xDD, 0x27, 0x1E, 0x48]
        func entry(_ state: UInt8, declares: Bool = false, _ nameId: UInt8, _ value: UInt8) -> [UInt8] {
            var bytes: [UInt8] = [0xFF - state, declares ? 0xF9 : 0xFD, 0xFF, 0xF8, 0xFE]
            if declares { bytes += namespace }
            return bytes + [0xFF - nameId, 0xFE, value]
        }
        var store = Array("DVAR".utf8) + [0xFF, 0xFE, 0xFF, 0xFF, 0x7C]   // 0x100 bytes
        store += entry(0x55, declares: true, 0x40, 1)
        store += entry(0x55, 0x40, 2)
        store += entry(0x55, 0x50, 9)
        store += entry(0x05, 0x40, 3)
        store += [UInt8](repeating: 0xFF, count: 0x100 - store.count)
        return [UInt8](repeating: 0xFF, count: 0x100) + store + [UInt8](repeating: 0xFF, count: 0x100)
    }

    /// An NVRAM volume whose only store is an Apple SysF store holding the
    /// `overrides` variable — two rules in a bzip2 stream — and the EOF chunk.
    static func sysfOverridesImage() -> [UInt8] {
        var image = make()
        image.replaceSubrange(0x10..<0x20, with: EFIGUID("FFF12B8D-7696-4C8B-A985-2747075B4F50")!.bytes)
        image.replaceSubrange(0x48..<0x1000, with: [UInt8](repeating: 0xFF, count: 0x1000 - 0x48))
        image[0x32] = 0
        image[0x33] = 0
        let checksum = Checksums.checksum16(Array(image[0..<0x48])) ?? 0
        image[0x32] = UInt8(truncatingIfNeeded: checksum)
        image[0x33] = UInt8(truncatingIfNeeded: checksum >> 8)

        let hex = "425a683931415926535908fd786100000fdf804030116600023e26db0aaae59c002000750d48f5007a81a00036a3d20d12311a1a00d1a0069a21ab331a405d168066c611d26150891d52bf217f01ce1aa06e4b560f7bb9cab67128c48c9cac40f1a84d9a1ea5d0998e4a0183138ec7d1856a924bc0926c503f17724538509008fd7861"
        let stream: [UInt8] = stride(from: 0, to: hex.count, by: 2).map {
            UInt8(hex.dropFirst($0).prefix(2), radix: 16)!
        }
        var variables: [UInt8] = [9]
        variables += Array("overrides".utf8)
        variables += u16(UInt16(stream.count))
        variables += stream
        variables += [3]
        variables += Array("EOF".utf8)
        let size = 11 + variables.count + 4
        var store: [UInt8] = Array("Fsys".utf8)
        store += [0, 0, 0, 0, 0]
        store += u16(UInt16(size))
        store += variables
        store += [0, 0, 0, 0]
        image.replaceSubrange(0x48..<(0x48 + store.count), with: store)
        return image
    }

    static func intelImage() -> [UInt8] {
        let biosAt = 0x1000
        var image = [UInt8](repeating: 0xFF, count: 0x2000)
        func put(_ value: UInt32, at offset: Int) {
            for index in 0..<4 { image[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
        }
        func put16(_ value: UInt16, at offset: Int) {
            image[offset] = UInt8(truncatingIfNeeded: value)
            image[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        }

        // The vector, the signature, and a map naming the three sections.
        image.replaceSubrange(0..<16, with: [0x11, 0x00, 0x00, 0x9C, 0x90, 0x02, 0x00, 0xD6,
                                             0x00, 0x00, 0x00, 0x05, 0xFF, 0xFF, 0xFF, 0xFF])
        put(0x0FF0_A55A, at: 0x10)
        put(0x0004_0000, at: 0x14)          // RegionBase 0x04
        // A version 1 descriptor, laid out as a Cougar Point board's: its
        // strap lengths and bases are what tell the generation.
        put(0x1200_000A, at: 0x18)          // PCH straps 0x12, MasterBase 0x0A
        put(0x0021_0120, at: 0x1C)
        image[0x0EFF] = 0x00                // no MIP table

        for index in 0..<16 {               // every region absent…
            put16(0, at: 0x40 + index * 4)
            put16(0, at: 0x40 + index * 4 + 2)
        }
        put16(UInt16(biosAt >> 12), at: 0x44)                 // …but BIOS,
        put16(UInt16((image.count - 1) >> 12), at: 0x46)      // which is the rest

        // The BIOS master: reads its own region and the ME one, writes neither.
        image[0xA2] = 0x06
        image[0xA3] = 0x00

        // Two chips in the VSCC table: one the catalogue knows, one it does not.
        put16(0x0410, at: 0x0EFC)           // base 0x10, two entries (four dwords)
        for (index, id) in [0xEF4019, 0x0A0B0C].enumerated() {
            let entry = 0x100 + index * 8
            image[entry] = UInt8(truncatingIfNeeded: id >> 16)
            image[entry + 1] = UInt8(truncatingIfNeeded: id >> 8)
            image[entry + 2] = UInt8(truncatingIfNeeded: id)
            put(0x2005, at: entry + 4)
        }

        image.replaceSubrange(biosAt..<(biosAt + 0x1000), with: make())
        return image
    }

    /// A whole SPI dump with an ME region: a flash descriptor that maps an ME
    /// region after itself, and nothing else. The ME region's bytes are padding
    /// — the tests that use this park a cached analysis first, so the content
    /// is never read.
    static func intelImageWithME() -> [UInt8] {
        var image = [UInt8](repeating: 0xFF, count: 0x2000)
        func put(_ value: UInt32, at offset: Int) {
            for index in 0..<4 { image[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
        }
        func put16(_ value: UInt16, at offset: Int) {
            image[offset] = UInt8(truncatingIfNeeded: value)
            image[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        }

        // The vector, the signature, and a map naming the sections.
        image.replaceSubrange(0..<16, with: [0x11, 0x00, 0x00, 0x9C, 0x90, 0x02, 0x00, 0xD6,
                                             0x00, 0x00, 0x00, 0x05, 0xFF, 0xFF, 0xFF, 0xFF])
        put(0x0FF0_A55A, at: 0x10)
        put(0x0004_0000, at: 0x14)          // RegionBase 0x04
        // A version 1 descriptor, laid out as a Cougar Point board's.
        put(0x1200_00FF, at: 0x18)          // PCH straps 0x12, no masters
        put(0x0021_0120, at: 0x1C)
        image[0x0EFF] = 0x00                // no MIP table

        for index in 0..<16 {               // every region absent…
            put16(0, at: 0x40 + index * 4)
            put16(0, at: 0x40 + index * 4 + 2)
        }
        put16(0x01, at: 0x48)               // …but ME, 0x1000–0x1FFF.
        put16(0x01, at: 0x4A)
        return image
    }

    /// The same image with a real ME manifest in its region instead of the
    /// erased bytes. Enough for the analysis to get as far as the firmware
    /// database — which is where a machine that cannot reach it fails, and the
    /// only failure this session can actually be driven into.
    static func intelImageWithReadableME() -> [UInt8] {
        var image = intelImageWithME()
        let manifest = METestImage.manifestFile()
        image.replaceSubrange(0x1000..<(0x1000 + manifest.count), with: manifest)
        return image
    }

    /// The one file in the volume: a 0x44-byte driver whose body is a name
    /// section and a raw section.
    private static func file() -> [UInt8] {
        let name = EFIGUID(low: 0x0000_0000_0000_0001, high: 0x0000_0000_0000_0002)
        var bytes: [UInt8] = []
        bytes += name.bytes
        bytes += [0, 0xAA, 0x07, 0x00]      // header/body checksum, type, attributes
        bytes += u24(0x44)                  // size
        bytes += [0xF8]                     // state, erase polarity

        // Name section: the UCS-2 string a person gave the file.
        bytes += u24(0x16)
        bytes += [0x15]
        bytes += ucs2("MyDriver")

        // Two erased bytes to the next four-byte boundary.
        bytes += [0xFF, 0xFF]

        // Raw section: sixteen bytes of payload.
        bytes += u24(0x14)
        bytes += [0x19]
        bytes += [UInt8](repeating: 0x5A, count: 16)
        return bytes
    }

    // MARK: - Little-endian writers

    private static func u16(_ value: UInt16) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]
    }

    private static func u24(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF)]
    }

    private static func u32(_ value: UInt32) -> [UInt8] {
        (0..<4).map { UInt8((value >> (8 * $0)) & 0xFF) }
    }

    private static func u64(_ value: UInt64) -> [UInt8] {
        (0..<8).map { UInt8((value >> (8 * $0)) & 0xFF) }
    }

    /// UCS-2 little-endian, with the terminating zero the section carries.
    private static func ucs2(_ string: String) -> [UInt8] {
        var bytes: [UInt8] = []
        for scalar in string.unicodeScalars {
            bytes += [UInt8(truncatingIfNeeded: scalar.value), 0]
        }
        bytes += [0, 0]
        return bytes
    }

}

/// Runs what a row selected in the UEFI tree drives — the detail, the dump's
/// zones — now: the session follows a selection on a later turn, after the
/// table has moved (`UEFIToolSession.followSelection`).
@MainActor func followUEFISelection(_ controller: MainViewController?) {
    (controller?.tools.session as? UEFIToolSession)?.followSelectionNowForTesting()
}
