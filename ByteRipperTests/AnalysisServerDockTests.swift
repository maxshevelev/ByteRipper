import CodeAnalysis
import XCTest
@testable import ByteRipper

/// `Design/FRAGMENT_PANELS_PLAN.md`, DK1–DK10: the dock over a tab that holds
/// no files — the Analysis Server's — and what it does there that it does over
/// a dump: code opens, folds, comes back, closes and leaves for a tab.
@MainActor
final class AnalysisServerDockTests: XCTestCase {
    private let registry = OpenDocumentRegistry()
    private var tabs: [MainViewController] = []

    private func makeTab(width: CGFloat = 1200) -> (AnalysisServerViewController, NSWindow) {
        let tab = AnalysisServerViewController()
        tab.openDocuments = registry
        registry.register(tab.fragments)
        tab.makeSiblingTab = { [weak self] in
            guard let self else { return nil }
            let made = MainViewController()
            let window = makeTestWindow(width: 1200, height: 700)
            window.contentViewController = made
            made.openDocuments = self.registry
            self.registry.register(made)
            self.tabs.append(made)
            return made
        }
        let window = makeTestWindow(width: width, height: 700)
        window.contentViewController = tab
        window.setContentSize(NSSize(width: width, height: 700))
        window.makeKeyAndOrderFront(nil)
        tab.view.layoutSubtreeIfNeeded()
        addTeardownBlock { @MainActor in window.close() }
        return (tab, window)
    }

    private func opening(_ fill: UInt8 = 0x90, name: String = "CpuPei") throws -> CatalogModuleOpening {
        let bytes = Data(repeating: fill, count: 0x100)
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: Data("""
        {"script_version":2,"ghidra":"12.1.2","functions":[
          {"entry":"0x0","name":"entry","c":"return Status;","instructions":[
            {"address":"0x0","bytes":"90","mnemonic":"NOP","text":"NOP"}]}]}
        """.utf8))
        let manifest = AnalysisManifest(
            module: ModuleIdentity(sha256: SHA256Digest(data: bytes), size: bytes.count, name: name,
                                   kind: "TE", language: "x86:LE:32:default", imageBase: "0x0"),
            recipe: AnalysisRecipe(id: "code-v2-ghidra-12.1.2", exporter: 2, ghidra: "12.1.2",
                                   script: "ExportCode.java"),
            artifact: AnalysisArtifact(sha256: SHA256Digest(data: Data("artifact".utf8)), size: 8,
                                       mediaType: "application/json"),
            analyzedAt: "2026-10-25T15:00:00+00:00", stats: AnalysisStats())
        return CatalogModuleOpening(manifest: manifest, artifact: artifact, bytes: bytes)
    }

    /// What is put off to the next turn of the run loop, and the strip's glide.
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }

    // MARK: Opening (DK4, DK6, DK7)

    func testCodeOpensInThisTabsDockOverTheCatalogue() throws {
        let (tab, _) = makeTab()
        let id = try XCTUnwrap(tab.fragments.openCode(of: opening(), animated: false))
        XCTAssertEqual(tab.fragments.expanded, id)
        XCTAssertNotNil(tab.fragments.codePane(id))
        XCTAssertTrue(tabs.isEmpty, "no tab is made for it")
        let panel = try XCTUnwrap(tab.fragments.panelView(id))
        XCTAssertGreaterThan(panel.frame.height, 400)
        XCTAssertGreaterThan(tab.fragments.strip.frame.height, 0)
    }

    /// The panel and its shade lie over the tab's header too, as over a
    /// dump's panes and their headers: the panel's top is measured from the
    /// tab's top, not from under the header.
    func testThePanelCoversTheHeader() throws {
        let (tab, _) = makeTab()
        let id = try XCTUnwrap(tab.fragments.openCode(of: opening(), animated: false))
        tab.view.layoutSubtreeIfNeeded()
        let panel = try XCTUnwrap(tab.fragments.panelView(id))
        let header = tab.stateLine.convert(tab.stateLine.bounds, to: nil)
        let host = try XCTUnwrap(panel.superview)
        XCTAssertTrue(host.convert(host.bounds, to: nil).contains(header), "the shade covers the header")
        XCTAssertLessThan(panel.convert(panel.bounds, to: nil).maxY, header.maxY, "it ends above the header's foot")
    }

    func testTheSameModuleIsRaisedNotOpenedTwice() throws {
        let (tab, _) = makeTab()
        let first = tab.fragments.openCode(of: try opening(), animated: false)
        let other = tab.fragments.openCode(of: try opening(0x91, name: "PeiCore"), animated: false)
        XCTAssertNotEqual(first, other)
        XCTAssertEqual(tab.fragments.openCode(of: try opening(), animated: false), first)
        XCTAssertEqual(tab.fragments.count, 2)
        XCTAssertEqual(tab.fragments.expanded, first)
    }

    func testAPanelWithoutAParentAsksNothingAndCannotBePutBack() throws {
        let (tab, _) = makeTab()
        let id = try XCTUnwrap(tab.fragments.openCode(of: opening(), animated: false))
        XCTAssertNil(tab.fragments.pane(id)?.origin)
        XCTAssertFalse(tab.fragments.hasSomethingToLose(id))
        let item = NSMenuItem(title: "", action: #selector(SurfaceCommands.updateInParent), keyEquivalent: "")
        XCTAssertFalse(tab.validateMenuItem(item))
    }

    // MARK: Marks

    func testAPanelsOwnMarksReachItsMenusAndStayItsOwn() throws {
        let (tab, _) = makeTab()
        let first = try XCTUnwrap(tab.fragments.openCode(of: opening(), animated: false))
        let second = try XCTUnwrap(tab.fragments.openCode(of: opening(0x91), animated: false))
        let a = try XCTUnwrap(tab.fragments.pane(first)), b = try XCTUnwrap(tab.fragments.pane(second))
        var repainted: [String] = []
        a.onBookmarksChanged = { _ in repainted.append("a") }
        b.onBookmarksChanged = { _ in repainted.append("b") }
        a.bookmarks?.store.toggle(rowContaining: 0x20)
        XCTAssertEqual(a.bookmarks?.bookmarks.count, 1)
        XCTAssertEqual(b.bookmarks?.bookmarks.count, 0)
        XCTAssertEqual(repainted, ["a"])
    }

    // MARK: Commands (DK5)

    func testPaneCommandsAreAnsweredOnlyWhileAPanelIsUp() throws {
        let (tab, _) = makeTab()
        let find = #selector(SurfaceCommands.toggleFindBar)
        XCTAssertFalse(tab.responds(to: find))
        let id = try XCTUnwrap(tab.fragments.openCode(of: opening(), animated: false))
        XCTAssertTrue(tab.responds(to: find))
        XCTAssertTrue(tab.forwardingTarget(for: find) as AnyObject? === tab.fragments.surface(id)?.commands)
        tab.fragments.collapse(animated: false)
        XCTAssertFalse(tab.responds(to: find))
        XCTAssertFalse(tab.validateMenuItem(NSMenuItem(title: "", action: find, keyEquivalent: "")))
    }

    func testEscapeFoldsThePanelAndCloseClosesIt() throws {
        let (tab, window) = makeTab()
        let id = try XCTUnwrap(tab.fragments.openCode(of: opening(), animated: false))
        tab.cancelOperation(nil)
        XCTAssertNil(tab.fragments.expanded)
        XCTAssertEqual(tab.fragments.count, 1)
        tab.fragments.expand(id, animated: false)
        tab.closeDocument()
        XCTAssertTrue(tab.fragments.isEmpty)
        XCTAssertTrue(window.isVisible, "the tab stays: the panel was what ⌘W closed")
    }

    func testBackRaisesAFoldedPanel() throws {
        let (tab, _) = makeTab()
        let id = try XCTUnwrap(tab.fragments.openCode(of: opening(), animated: false))
        let pane = try XCTUnwrap(tab.fragments.pane(id))
        tab.recordJump(in: pane)
        tab.fragments.collapse(animated: false)
        let back = NSMenuItem(title: "", action: #selector(AnalysisServerViewController.navigateBack), keyEquivalent: "")
        XCTAssertTrue(tab.validateMenuItem(back))
        tab.navigateBack()
        XCTAssertEqual(tab.fragments.expanded, id)
    }

    // MARK: The keyboard (DK5)

    func testACoveredViewHandsTheKeyboardBackToThePanel() throws {
        let (tab, window) = makeTab()
        let id = try XCTUnwrap(tab.fragments.openCode(of: opening(), animated: false))
        let panel = try XCTUnwrap(tab.fragments.panelView(id))
        tab.showTree()
        tab.takeKeyboardBack()
        XCTAssertTrue(window.firstResponder is NSOutlineView)
        settle()
        XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: panel) == true)
        tab.fragments.collapse(animated: false)
        tab.takeKeyboardBack()
        settle()
        XCTAssertTrue(window.firstResponder is NSOutlineView)
    }

    func testWithNoCatalogueShownAFoldedPanelStillLosesTheKeyboard() throws {
        let (tab, window) = makeTab()
        let id = try XCTUnwrap(tab.fragments.openCode(of: opening(), animated: false))
        let panel = try XCTUnwrap(tab.fragments.panelView(id))
        tab.fragments.collapse(animated: false)
        settle()
        XCTAssertFalse((window.firstResponder as? NSView)?.isDescendant(of: panel) == true)
    }

    // MARK: To a tab of its own (DK8)

    func testAPanelLeavesForATabThatIsNotKeptInTheSession() throws {
        let (tab, _) = makeTab()
        let id = try XCTUnwrap(tab.fragments.openCode(of: opening(), animated: false))
        let pane = try XCTUnwrap(tab.fragments.pane(id))
        XCTAssertTrue(tab.canMoveToNewTab(pane))
        tab.moveToNewTab(pane)
        XCTAssertTrue(tab.fragments.isEmpty)
        let made = try XCTUnwrap(tabs.first)
        XCTAssertTrue(made.windowModel.pane1 === pane)
        XCTAssertTrue(made.hasCodeScreen)
        XCTAssertTrue(made.isCatalogueCode)
    }

    func testADragToTheNewTabStripMovesAndOptionCopies() throws {
        let (tab, _) = makeTab()
        let id = try XCTUnwrap(tab.fragments.openCode(of: opening(), animated: false))
        let pane = try XCTUnwrap(tab.fragments.pane(id))
        tab.panelDragChanged(pane.dragID)
        settle()
        XCTAssertGreaterThan(tab.fragments.newTabStripTargetHeight, 0)
        tab.fragments.newTabStrip.onPaneDropped?(pane.dragID, true)
        XCTAssertEqual(tab.fragments.count, 1)
        XCTAssertTrue(try XCTUnwrap(tabs.last).isCatalogueCode, "a copy is from the catalogue too")
        tab.fragments.newTabStrip.onPaneDropped?(pane.dragID, false)
        XCTAssertTrue(tab.fragments.isEmpty)
        XCTAssertTrue(try XCTUnwrap(tabs.last).isCatalogueCode)
        tab.panelDragChanged(nil)
        let start = Date()
        while tab.fragments.newTabStripTargetHeight > 0, Date().timeIntervalSince(start) < 3 { settle() }
        XCTAssertEqual(tab.fragments.newTabStripTargetHeight, 0, "still up after \(Date().timeIntervalSince(start)) s")
    }

    func testADumpsPanelCanBeLetGoOnThisTabsStrip() throws {
        let (tab, _) = makeTab()
        let dump = try XCTUnwrap(tab.makeSiblingTab?())
        try dump.windowModel.pane1.open(url: tempFile([UInt8](repeating: 0x11, count: 256)))
        dump.apply(mode: .singleFile)
        let id = try XCTUnwrap(dump.openFragment([1, 2, 3, 4], named: "part", animated: false))
        let part = try XCTUnwrap(dump.fragments.pane(id))
        dump.panelDragChanged(part.dragID)
        settle()
        XCTAssertGreaterThan(tab.fragments.newTabStripTargetHeight, 0)
        tab.fragments.newTabStrip.onPaneDropped?(part.dragID, false)
        XCTAssertTrue(dump.fragments.isEmpty)
        XCTAssertTrue(try XCTUnwrap(tabs.last).windowModel.pane1 === part)
        XCTAssertFalse(try XCTUnwrap(tabs.last).isCatalogueCode)
    }

    // MARK: Closing the tab (DK10)

    /// A tab with one panel, one byte of it changed.
    private func editedTab() throws -> (AnalysisServerViewController, NSWindow) {
        let (tab, window) = makeTab()
        let id = try XCTUnwrap(tab.fragments.openCode(of: opening(), animated: false))
        try XCTUnwrap(tab.fragments.pane(id)).applyToolWrites([(offset: 0, bytes: [0x01])], named: "Patch")
        return (tab, window)
    }

    func testAnEditedPanelIsAskedAboutBeforeTheTabCloses() throws {
        let (tab, window) = try editedTab()
        var asked = 0
        AppModal.responder = { _ in asked += 1; return .alertThirdButtonReturn }
        defer { AppModal.responder = nil }
        XCTAssertFalse(tab.mayClose(window), "Cancel keeps the tab")
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(tab.fragments.count, 1)
        AppModal.responder = { _ in .alertSecondButtonReturn }
        XCTAssertTrue(tab.mayClose(window), "Don't Save lets it go")
    }

    func testACleanPanelIsNotAskedAbout() throws {
        let (tab, window) = makeTab()
        tab.fragments.openCode(of: try opening(), animated: false)
        XCTAssertTrue(tab.mayClose(window), "a question answers Cancel under test")
    }

    func testQuittingAsksThisTabAndIsAnsweredWhenCancelled() throws {
        let (tab, _) = try editedTab()
        XCTAssertEqual(tab.unsavedDocumentCount(keeping: { _ in false }), 1)
        var answer: Bool?
        AppDelegate().askToClose([tab], keeping: { _ in false }) { answer = $0 }
        XCTAssertEqual(answer, false, "a quit with no answer waits for ever")
        answer = nil
        AppDelegate().askToClose([tab], keeping: { _ in true }) { answer = $0 }
        XCTAssertEqual(answer, true)
    }

    func testADumpTabsCancelledPanelAnswersTheQuitToo() throws {
        let (tab, _) = makeTab()
        let dump = try XCTUnwrap(tab.makeSiblingTab?())
        try dump.windowModel.pane1.open(url: tempFile([UInt8](repeating: 0x11, count: 256)))
        dump.apply(mode: .singleFile)
        let id = try XCTUnwrap(dump.openFragment([1, 2, 3, 4], named: "part", animated: false))
        try XCTUnwrap(dump.fragments.pane(id)).applyToolWrites([(offset: 0, bytes: [0xFF])], named: "Patch")
        var answer: Bool?
        AppDelegate().askToClose([dump], keeping: { _ in false }) { answer = $0 }
        XCTAssertEqual(answer, false)
    }

    func testClosingTheTabLetsItsPanelsAndAReadingGo() throws {
        let (tab, _) = makeTab()
        tab.fragments.openCode(of: try opening(), animated: false)
        tab.open(SHA256Digest(data: Data("absent".utf8)), root: FileManager.default.temporaryDirectory
            .appendingPathComponent("no-store-\(UUID().uuidString)"))
        let reading = try XCTUnwrap(tab.openingTask)
        tab.tabIsClosing()
        XCTAssertTrue(tab.fragments.isEmpty)
        XCTAssertTrue(reading.isCancelled)
        XCTAssertNil(tab.openingTask)
    }
}
