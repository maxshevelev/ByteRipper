import AppKit
import AppPalette
import XCTest
import Localization
import MEFirmware
import MEPresentation
import UEFIImage
@testable import MEATool
@testable import MEAToolUI
import ToolModuleKit
@testable import ByteRipper

/// The ME Analyzer tool-module end to end in the app: the automatic analysis on
/// show and on change, the curated tree on the Full Tree tab, the zone a
/// selection publishes, and what an unreachable firmware database does to the
/// panel (`Design/ME_ANALYZER_PANEL.md`).
///
/// No test here touches the network: `MEAToolSession.dataSource` is stubbed
/// before the session is built, the way the engine's own suite does, and the
/// dumps are synthetic — an FPT table and a manifest, built in this file.
@MainActor
final class MEAToolFlowTests: XCTestCase {
    private var files: [URL] = []
    private var controller: MainViewController?
    private var window: NSWindow?
    private var defaultsName: String?
    /// The zoom as the user left it: one test moves it, and the app's zoom is
    /// a real preference rather than something this suite may keep.
    private var zoomSize: CGFloat = ToolPanelFont.defaultSize

    /// A stub data source whose database is always reachable. A pure-FPT parse
    /// never reads it (identification needs a manifest), so this is really the
    /// "healthy MEAnalyzer" stand-in for the analyses that do.
    private struct ReachableSource: MEADataSource {
        func database() async throws -> MEADatabase {
            MEADatabase(revision: 378)
        }
    }

    /// A stub data source whose database fetch fails the way an offline
    /// MEAnalyzer does — the shape the panel's retry affordance exists for.
    private struct OfflineSource: MEADataSource {
        func database() async throws -> MEADatabase {
            throw MEADataError.offline(underlying: "test offline")
        }
    }

    /// A reachable database that counts how often it was asked for one, and can
    /// announce a newer one on demand. The count is what says the panel went back
    /// to the database rather than answering out of what it already had.
    private final class CountingAnnouncingSource: MEADataSource, @unchecked Sendable {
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

        func database() async throws -> MEADatabase {
            lock.withLock { count += 1 }
            return MEADatabase(revision: 378)
        }

        func fileTable() async throws -> FileTable {
            throw MEADataError.offline(underlying: "test offline")
        }

        func databaseChanges() async -> AsyncStream<Void> { stream }
        func aNewDatabaseHasArrived() { announce.yield() }
    }

    override func setUp() {
        super.setUp()
        let isolated = isolatedDefaults(for: self)
        defaultsName = isolated.name
        ToolController.defaults = isolated.store
        ToolController.changeDelay = 0
        MEAToolSession.dataSource = ReachableSource()
        zoomSize = AppearanceSettings.fontSize
    }

    override func tearDown() {
        controller?.windowModel.pane1.close()
        for file in files { try? FileManager.default.removeItem(at: file) }
        if let defaultsName { discardIsolatedDefaults(defaultsName, ToolController.defaults) }
        ToolController.defaults = .standard
        ToolController.changeDelay = 0.15
        MEAToolSession.dataSource = MEAGitHubDataRepository()
        AppearanceSettings.set(fontFamily: AppearanceSettings.fontFamily,
                               rowHeightScale: AppearanceSettings.rowHeightScale,
                               fontSize: zoomSize)
        controller = nil
        window = nil
        files = []
        super.tearDown()
    }

    /// Opens a file and turns the ME Analyzer on, waiting for the first
    /// analysis — which runs off the main actor — to land.
    private func open(_ bytes: [UInt8], dataSource: (any MEADataSource)? = nil)
        throws -> MainViewController {
        let controller = try openWithoutWaiting(bytes, dataSource: dataSource)
        _ = try waitForDisplay(of: session())
        return controller
    }

    /// The same open, stopping the moment the analysis has been asked for. It
    /// runs off the main actor, so this is the panel as a user sees it *while*
    /// the ME region is being read — the state the empty tab speaks for.
    private func openWithoutWaiting(_ bytes: [UInt8],
                                    dataSource: (any MEADataSource)? = nil,
                                    cachedAnalysis: FirmwareAnalysis? = nil)
        throws -> MainViewController {
        if let dataSource { MEAToolSession.dataSource = dataSource }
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
        // Parked before the panel is switched on, because switching it on is
        // what reads it — the same cache the UEFI Structure's panel shares.
        if let cachedAnalysis {
            controller.windowModel.pane1.uefiState.setCachedMEAnalysis(
                cachedAnalysis, meRegion: nil)
        }
        controller.tools.activate(MEAToolModule.identifier, animated: false)
        window.layoutIfNeeded()
        return controller
    }

    /// The pages differ in height. More than the screen holds
    /// scrolls, and a window standing low is moved up, then back.
    func testTheCleaningSheetStaysOnTheScreen() throws {
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        // Tall enough for the steps, not for the question.
        let window = NSWindow(contentRect: NSRect(x: screen.minX, y: screen.minY, width: 800, height: 450),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }
        let stood = window.frame.origin

        for (names, scrolls) in [(1, false), (400, true)] {
            let sheet = MEACleaningSheet(MEACleaningWizard(major: 12, manufacturing: .unknown),
                                         room: MEACleaningSheet.room(over: window))
            let closed = expectation(description: "closed")
            sheet.onEnd = { plan in
                XCTAssertNil(plan)
                closed.fulfill()
            }
            sheet.present(on: window)
            let files = (0 ..< names).map { "home/dir/setting\($0)" }
            sheet.update {
                $0.finish(.success(.init(writes: [], outcome: .init(
                    major: 12, areas: ["MFS"], writes: [], configuration: .init(isOEMRebuilt: true, unread: files)))),
                    version: "12.0.39.1431")
            }
            sheet.action.performClick(nil)
            XCTAssertEqual(sheet.wizard.page, .settings)
            XCTAssertFalse(sheet.action.isEnabled)

            XCTAssertTrue(screen.contains(sheet.window.frame), "\(sheet.window.frame) is outside \(screen)")
            for button in [sheet.cancel, sheet.back, sheet.action] {
                XCTAssertTrue(sheet.window.frame.contains(
                    sheet.window.convertToScreen(button.convert(button.bounds, to: nil))))
            }
            XCTAssertEqual(sheet.scroll.hasVerticalScroller, scrolls)
            XCTAssertEqual(sheet.scroll.contentView.bounds.minY, 0, "it opens at the top")

            sheet.cancel.performClick(nil)
            wait(for: [closed], timeout: 5)
            XCTAssertEqual(window.frame.origin, stood)
        }
    }

    /// The dialog after Unlock FD: what has changed in the ME configuration and
    /// the rights the descriptor gives now.
    func testTheUnlockedDialogShowsTheChangeAndTheRights() throws {
        let descriptor = try XCTUnwrap(DescriptorInfo.read(at: 0, in: ImageReader(UEFITestImage.intelImage())))
        let outcome = DescriptorUnlocker.Outcome(
            major: 12, opensRights: true, eom: .cleared, isInitialized: true,
            descriptorWrites: [], regionWrites: [])
        let alert = MEAUnlockedAlert.make(outcome, descriptor: descriptor)
        XCTAssertEqual(alert.buttons.map(\.title), ["Show Descriptor", "Close"])
        let box = try XCTUnwrap(alert.accessoryView)
        alert.layout()
        let texts = descendants(of: box, NSTextField.self).map(\.stringValue)
        XCTAssertTrue(texts.contains("EOM on First Boot: Enabled → Disabled"), "\(texts)")
        XCTAssertTrue(texts.contains("Region access settings"), "\(texts)")
        XCTAssertTrue(texts.contains("BIOS access table"), "\(texts)")
        XCTAssertTrue(texts.contains("The change can be undone."), "\(texts)")
        XCTAssertEqual(descendants(of: box, DetailTableView.self).count, 2)
    }

    private func session() throws -> MEAToolSession {
        try XCTUnwrap(controller?.tools.session as? MEAToolSession)
    }

    /// Waits on the session's own seam rather than on the clock: the analysis
    /// lands, off the main actor, and this returns what it showed — nil when the
    /// read failed, which is itself the news a failure test is waiting for.
    @discardableResult
    private func waitForDisplay(
        of session: MEAToolSession,
        after trigger: () -> Void = {},
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> FirmwareAnalysis? {
        let displayed = expectation(description: "the ME analysis lands")
        var result: FirmwareAnalysis?
        session.onDisplay = { result = $0; displayed.fulfill() }
        trigger()
        wait(for: [displayed], timeout: 5)
        session.onDisplay = nil
        window?.layoutIfNeeded()
        return result
    }

    private func panel() throws -> NSView {
        try XCTUnwrap(controller?.tools.panel)
    }

    private func outline() throws -> NSOutlineView {
        let panel = try panel()
        return try XCTUnwrap(descendants(of: panel, NSOutlineView.self).first)
    }

    /// What a row says in the name column — the only way in to the tree a user
    /// has. The row's model value is not read here: `MEATool` is embedded inside
    /// the module's own UI framework (the test target links `MEAToolUI`, never
    /// the pure target), and an app-suite test drives the module the way a user
    /// does — through what is on screen. What a row is *called* is what its
    /// cell shows, and the shape of the tree itself is the pure target's own
    /// tests' job (`MEAToolTests`).
    private func titleText(_ tree: NSOutlineView, row: Int) -> String? {
        let cell = tree.view(atColumn: 0, row: row, makeIfNecessary: true)
            as? NSTableCellView
        return cell?.textField?.stringValue
    }

    /// What a row says in the summary column — the hex `offset · size` line.
    private func subtitleText(_ tree: NSOutlineView, row: Int) -> String? {
        let cell = tree.view(atColumn: 1, row: row, makeIfNecessary: true)
            as? NSTableCellView
        return cell?.textField?.stringValue
    }

    /// The row whose title is `title`, among the rows currently on screen. The
    /// tree's roots are not fixed in number — the engine surfaces whatever it
    /// decoded (checksums join a plain FPT file) — so rows are found by what
    /// they say, not by a position.
    private func row(ofTitle title: String, in tree: NSOutlineView) -> Int? {
        for row in 0..<tree.numberOfRows where titleText(tree, row: row) == title {
            return row
        }
        return nil
    }

    /// The tab switch — the same control a person clicks. The tree lives on the
    /// last segment, so a test that wants the outline asks for it here.
    private func showFullTree() throws {
        let panel = try panel()
        let tabs = try XCTUnwrap(
            descendants(of: panel, NSSegmentedControl.self).first {
                $0.label(forSegment: 2) == "Full Info"
            },
            "the panel's own Summary / Configuration / Full Info switch")
        tabs.selectedSegment = 2
        tabs.sendAction(tabs.action, to: tabs.target)
        window?.layoutIfNeeded()
    }

    // MARK: - The tab a workspace keeps

    /// The tab is kept by name: a number would point at another tab as soon
    /// as one was added before it — which the Configuration tab was.
    func testTheTabIsKeptByName() throws {
        let kept = try XCTUnwrap(MEAParkedState(tabIndex: 1, focusPath: [0, 2]).encoded)
        XCTAssertTrue(String(decoding: kept, as: UTF8.self).contains("\"configuration\""))
        let back = try XCTUnwrap(MEAToolModule.restoredState(from: kept) as? MEAParkedState)
        XCTAssertEqual(back.tabIndex, 1)
        XCTAssertEqual(back.focusPath, [0, 2])
    }

    /// A workspace written before the Configuration tab numbered Full Info 1;
    /// it still opens on Full Info, not on the tab that now sits there.
    func testAWorkspaceFromBeforeTheConfigurationTabKeepsItsTab() throws {
        let fullInfo = Data(#"{"tabIndex":1,"focusPath":[0,2]}"#.utf8)
        let state = try XCTUnwrap(MEAToolModule.restoredState(from: fullInfo) as? MEAParkedState)
        XCTAssertEqual(MEAParkedState.tabNames[state.tabIndex], "fullInfo")
        XCTAssertEqual(state.focusPath, [0, 2])
        let summary = Data(#"{"tabIndex":0}"#.utf8)
        XCTAssertEqual(try XCTUnwrap(MEAToolModule.restoredState(from: summary) as? MEAParkedState).tabIndex, 0)
    }

    // MARK: - The app ships it

    func testTheAppShipsIt() {
        XCTAssertTrue(
            ToolRegistry.builtIn.contains { $0.identifier == MEAToolModule.identifier },
            "the registry ships the ME Analyzer"
        )
    }

    // MARK: - A healthy parse

    /// The first tab is the summary: opening a file lands on it with the MEA
    /// default table's own rows on screen. A pure-FPT file is unidentified, so
    /// the table is honest — the identity rows only, no "coming soon" roadmap.
    func testTheSummaryTabShowsTheDefaultTableOnOpen() throws {
        _ = try open(METestImage.fptFile())

        let panel = try panel()
        let tabs = try XCTUnwrap(
            descendants(of: panel, NSSegmentedControl.self).first {
                $0.segmentCount == 3
            })
        XCTAssertEqual(tabs.label(forSegment: 0), "Summary")
        XCTAssertEqual(tabs.label(forSegment: 1), "Configuration")
        XCTAssertEqual(tabs.label(forSegment: 2), "Full Info")
        XCTAssertEqual(tabs.selectedSegment, 0)

        let rows = try shownRows(of: panel)
        XCTAssertTrue(rows.map(\.label).contains("Family"), "\(rows.map(\.texts))")
        XCTAssertTrue(rows.map(\.label).contains("Size"), "\(rows.map(\.texts))")
        XCTAssertTrue(rows.map(\.valueText).contains("0x4000 (16384 bytes)"),
                      "\(rows.map(\.texts))")
    }

    /// The Full Tree explains its marks: a legend under the tree, listing the
    /// rail, the problem and the badges in the shared catalogue's words — and
    /// no Boot Guard background, which an ME row never wears — with the Show
    /// Markings switch for the rail; and the tree's rows are the rows that
    /// paint it.
    func testTheFullTreeCarriesALegendOfItsMarks() throws {
        _ = try open(METestImage.fptFile())
        let legend = try XCTUnwrap(descendants(of: try panel(), ToolRowMarksLegend.self).first,
                                   "a legend in the ME panel")
        XCTAssertTrue(legend.listedMeanings.contains(ToolRowMark.decompressed.meaning))
        XCTAssertTrue(legend.listedMeanings.contains(ToolRowMark.holdsChecks.meaning))
        XCTAssertTrue(legend.listedMeanings.contains(ToolRowMark.error.meaning))
        XCTAssertFalse(legend.listedMeanings.contains(ToolRowMark.protectedIBB.meaning))
        XCTAssertTrue(legend.offersShowMarkings)

        let tree = try outline()
        XCTAssertGreaterThan(tree.numberOfRows, 0, "the identity row at least")
        XCTAssertTrue(tree.rowView(atRow: 0, makeIfNecessary: true) is ToolPanelRowView,
                      "a tree row can wear the rail")
    }

    /// The Summary's rows keep the same margins inside their list as the
    /// detail's rows do — clear of the list's edges, not pressed against them.
    func testTheSummaryRowsKeepTheDetailListsMargins() throws {
        _ = try open(METestImage.fptFile())
        let panel = try panel()
        let scroll = try XCTUnwrap(descendants(of: panel, ToolDetailScroll.self).first { !$0.isHidden },
                                   "the Summary tab's list")
        let first = try XCTUnwrap(scroll.content.arrangedSubviews.first, "a summary row")
        let row = first.convert(first.bounds, to: scroll)
        let clip = scroll.contentView.convert(scroll.contentView.bounds, to: scroll)
        XCTAssertGreaterThanOrEqual(row.minX - clip.minX, 10, "leading margin: row \(row), clip \(clip)")
        XCTAssertGreaterThanOrEqual(clip.maxX - row.maxX, 10, "trailing margin: row \(row), clip \(clip)")
        XCTAssertGreaterThanOrEqual(row.minY - clip.minY, 8, "top margin: row \(row), clip \(clip)")
    }

    /// The Summary tab's two ways out, in its own row against the trailing
    /// edge: the rows as rich text to paste, and the whole page as a picture.
    /// They belong to that tab — the tree has no one page to hand over — so
    /// they go with it.
    func testTheSummaryTabCopiesItsRowsAndItsPicture() throws {
        _ = try open(METestImage.fptFile())
        let panel = try panel()
        let pasteboard = NSPasteboard.general
        let restored = pasteboard.string(forType: .string)
        addTeardownBlock {
            pasteboard.clearContents()
            if let restored { pasteboard.setString(restored, forType: .string) }
        }

        let copy = try button(named: "Copy Summary", in: panel)
        let picture = try button(named: "Copy Screenshot", in: panel)
        let tabs = try XCTUnwrap(
            descendants(of: panel, NSSegmentedControl.self).first { $0.segmentCount == 3 })
        XCTAssertTrue(isOnScreen(copy, under: panel), "both are up on the Summary tab")
        XCTAssertTrue(isOnScreen(picture, under: panel))
        let inPanel = { (view: NSView) in view.convert(view.bounds, to: panel) }
        XCTAssertGreaterThan(inPanel(copy).minX, inPanel(tabs).maxX,
                             "they sit after the switch, not over it")
        XCTAssertEqual(inPanel(picture).maxX, panel.bounds.maxX - 8, accuracy: 2,
                       "and against the trailing edge")
        XCTAssertEqual(inPanel(copy).midY, inPanel(tabs).midY, accuracy: 2,
                       "on the switch's own line")

        // Copy: the rows as rich text, with the plain spelling under it.
        copy.performClick(nil)
        let rtf = try XCTUnwrap(pasteboard.data(forType: .rtf), "rich text, not only a string")
        let pasted = try XCTUnwrap(NSAttributedString(rtf: rtf, documentAttributes: nil))
        XCTAssertTrue(pasted.string.contains("Family\t"), "a row is a label and its value: \(pasted.string)")
        XCTAssertTrue(pasted.string.contains("0x4000 (16384 bytes)"), pasted.string)
        XCTAssertEqual(pasteboard.string(forType: .string), pasted.string,
                       "and a plain-text field gets the same rows")

        // Screenshot: all of the summary, not the part on screen. The window is
        // made short first, so the summary really does outgrow the area it is
        // shown in and "the whole of it" is a claim with something behind it.
        let window = try XCTUnwrap(self.window)
        window.setContentSize(NSSize(width: window.frame.width, height: 180))
        zoom(to: ToolPanelFont.sizeRange.upperBound)
        window.layoutIfNeeded()
        let scroll = try XCTUnwrap(
            descendants(of: panel, ToolDetailScroll.self).first { !$0.isHidden })
        XCTAssertGreaterThan(scroll.content.bounds.height, scroll.contentView.bounds.height,
                             "the premise: the summary no longer fits the visible area")

        picture.performClick(nil)
        let image = try XCTUnwrap(
            pasteboard.readObjects(forClasses: [NSImage.self])?.first as? NSImage,
            "a picture on the clipboard")
        // Cropped to the rows, with an even margin: the list they scroll in is
        // as wide as the panel and never shorter than the visible area, so
        // picturing *it* would be the summary in a field of empty background.
        XCTAssertEqual(image.size.height - scroll.content.bounds.height,
                       image.size.width - scroll.content.bounds.width, accuracy: 1,
                       "the same margin on both axes, and no more")
        XCTAssertGreaterThan(image.size.height, scroll.content.bounds.height,
                             "all of the rows are in it")
        XCTAssertLessThan(image.size.height - scroll.content.bounds.height, 40,
                          "and little else")

        // And it is a picture, not a wash: opaque, on the background the panel
        // shows the rows against. A dark panel draws pale rows, so a background
        // resolved in the wrong appearance pastes them onto white — which is
        // what the clipboard got before.
        panel.appearance = NSAppearance(named: .darkAqua)
        window.layoutIfNeeded()
        pasteboard.clearContents()
        picture.performClick(nil)
        let dark = try XCTUnwrap(
            pasteboard.readObjects(forClasses: [NSImage.self])?.first as? NSImage)
        let corner = try XCTUnwrap(
            (try XCTUnwrap(dark.tiffRepresentation).flatMap { NSBitmapImageRep(data: $0) })?
                .colorAt(x: 2, y: 2),
            "the picture's own background pixel")
        XCTAssertEqual(corner.alphaComponent, 1, accuracy: 0.01, "nothing shows through it")
        XCTAssertLessThan(corner.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 1, 0.5,
                          "a dark panel's picture is dark, not white")
        panel.appearance = nil

        // The Full Tree tab has no page to hand over, so they go with the tab.
        try showFullTree()
        XCTAssertFalse(isOnScreen(copy, under: panel))
        XCTAssertFalse(isOnScreen(picture, under: panel))
    }

    /// The panel's button carrying `name` — the accessibility label, which is
    /// what an icon-only button says it is.
    private func button(named name: String, in panel: NSView) throws -> NSButton {
        try XCTUnwrap(
            descendants(of: panel, NSButton.self).first { $0.accessibilityLabel() == name },
            "no button called \"\(name)\" in the panel")
    }

    /// Neither way out of the Summary tab is silent. Each is confirmed over the
    /// window — in the same plate a search result is reported in, which is what
    /// makes it recognisable as this app's answer rather than the panel's — and
    /// each plate wears the glyph of the button that was clicked, so the two
    /// halves of the action are one sign.
    func testASummaryCopyIsConfirmedOverTheWindowWithItsButtonsGlyph() throws {
        _ = try open(METestImage.fptFile())
        let controller = try XCTUnwrap(self.controller)
        let panel = try panel()
        let pasteboard = NSPasteboard.general
        let restored = pasteboard.string(forType: .string)
        addTeardownBlock {
            pasteboard.clearContents()
            if let restored { pasteboard.setString(restored, forType: .string) }
        }

        XCTAssertNil(controller.transientNotice, "nothing is said before anything is done")

        try button(named: "Copy Summary", in: panel).performClick(nil)
        XCTAssertEqual(controller.transientNotice?.lines, ["Summary Copied"])
        XCTAssertEqual(controller.transientNotice?.symbolName, "doc.on.doc",
                       "the glyph on the plate is the one on the button")

        try button(named: "Copy Screenshot", in: panel).performClick(nil)
        XCTAssertEqual(controller.transientNotice?.lines, ["Screenshot Copied"])
        XCTAssertEqual(controller.transientNotice?.symbolName, "camera",
                       "and the picture's plate wears the camera, not the document")
    }

    /// And the plate is a confirmation, not a decoration. While the ME region
    /// is still being read there is no summary to take away — the firmware
    /// table is always non-empty once one lands, so "nothing to copy" is
    /// exactly this state — and the actions behind the two (off-tab) buttons
    /// decline quietly rather than announce a copy that did not happen. The
    /// same action confirms once the summary is up: the plate follows the
    /// summary, not the click.
    func testNothingIsConfirmedWhileThereIsNoSummaryToCopy() throws {
        _ = try openWithoutWaiting(METestImage.fptFile())
        let controller = try XCTUnwrap(self.controller)
        let panel = try panel()
        let pasteboard = NSPasteboard.general
        let restored = pasteboard.string(forType: .string)
        addTeardownBlock {
            pasteboard.clearContents()
            if let restored { pasteboard.setString(restored, forType: .string) }
        }

        let copy = try button(named: "Copy Summary", in: panel)
        let picture = try button(named: "Copy Screenshot", in: panel)
        XCTAssertFalse(isOnScreen(copy, under: panel), "the premise: nothing to hand over yet")

        // Sent rather than clicked: the buttons are off the tab while the panel
        // waits, and what is being checked is the action's own answer — it has
        // to decline quietly rather than confirm a copy it did not make.
        copy.sendAction(copy.action, to: copy.target)
        picture.sendAction(picture.action, to: picture.target)
        XCTAssertNil(controller.transientNotice, "and so nothing says a copy happened")

        _ = try waitForDisplay(of: try session())
        XCTAssertTrue(isOnScreen(copy, under: panel), "the summary takes the tab")
        copy.sendAction(copy.action, to: copy.target)
        XCTAssertEqual(controller.transientNotice?.lines, ["Summary Copied"],
                       "and now there is something to confirm")
    }

    /// "Reading ME…" is the line under the panel while a parse runs — and only
    /// while it runs. Once the analysis lands the line returns to empty, as the
    /// other panels' do, so the busy reading is not mistaken for a result that
    /// is still coming.
    func testTheReadingNoticeNamesWhatItReadsAndGoesWhenTheAnalysisLands() throws {
        _ = try openWithoutWaiting(METestImage.fptFile())
        let running = descendants(of: try panel(), NSTextField.self).map(\.stringValue)
        XCTAssertTrue(running.contains("Reading ME…"),
                      "a running analysis says what it is reading: \(running)")

        _ = try waitForDisplay(of: try session())
        let finished = descendants(of: try panel(), NSTextField.self).map(\.stringValue)
        XCTAssertFalse(finished.contains("Reading ME…"),
                       "a finished analysis is not still reading: \(finished)")
    }

    /// The wait belongs to whichever tab is open, not to Summary alone: on Full
    /// Tree an analysis that has not landed is an empty outline, which says
    /// nothing about whether one is coming. The same icon and words stand in
    /// for the tree until it has rows, and step aside the moment it does.
    func testTheFullTreeTabSaysTheSameWhileTheAnalysisRuns() throws {
        _ = try openWithoutWaiting(METestImage.fptFile())
        try showFullTree()
        let panel = try panel()

        let waiting = try XCTUnwrap(
            descendants(of: panel, NSTextField.self)
                .first { $0.stringValue == "Analyzing the ME firmware…" },
            "the Full Tree tab waits with the same words: "
                + "\(descendants(of: panel, NSTextField.self).map(\.stringValue))")
        XCTAssertTrue(isOnScreen(waiting, under: panel),
                      "and shows them rather than an empty outline")
        XCTAssertTrue(
            descendants(of: panel, NSImageView.self).contains {
                isOnScreen($0, under: panel)
                    && $0.image?.accessibilityDescription == "Analyzing the ME firmware…"
            },
            "with the same symbol over them")
        XCTAssertEqual(try outline().numberOfRows, 0, "the premise: no tree yet")

        // The tree lands and takes the tab back.
        _ = try waitForDisplay(of: session())
        try showFullTree()
        XCTAssertGreaterThan(try outline().numberOfRows, 0, "the tree has rows now")
        XCTAssertFalse(isOnScreen(waiting, under: panel),
                       "and the wait has stepped aside")
    }

    /// An empty Summary tab is the whole panel while the ME region is read, so
    /// it says what is being waited for — with an icon over the words — rather
    /// than promising a summary in the same sentence it uses for a file that
    /// has none and for an analysis that failed.
    func testTheEmptyTabSaysWhatItIsWaitingFor() throws {
        _ = try openWithoutWaiting(METestImage.fptFile())
        let panel = try panel()

        let waiting = descendants(of: panel, NSTextField.self).map(\.stringValue)
        XCTAssertTrue(waiting.contains("Analyzing the ME firmware…"),
                      "the wait says what it is waiting for: \(waiting)")
        XCTAssertTrue(
            descendants(of: panel, NSImageView.self).contains {
                !$0.isHidden && $0.image?.accessibilityDescription == "Analyzing the ME firmware…"
            },
            "and wears a system symbol over the words")
        XCTAssertFalse(anyAmbiguousLayout(under: panel),
                       "the icon and its two lines have a size the engine can solve")

        // Once the analysis lands the panel is not still saying it is reading:
        // this file has firmware, so the summary itself takes the tab.
        _ = try waitForDisplay(of: session())
        let landed = descendants(of: panel, NSTextField.self).map(\.stringValue)
        XCTAssertFalse(landed.contains("Analyzing the ME firmware…"),
                       "a finished analysis is not still analyzing: \(landed)")
    }

    /// A generation whose map no dump has confirmed says so over its rows, and
    /// the warning goes with the next file.
    func testAnUntriedMapIsNamedOverTheConfiguration() {
        let controller = MEAToolViewController()
        let block = MEAConfigurationBlock(alias: "A", detail: "/a, 1 byte", rows: [
            MEAConfigurationRow(name: "Setting", identifier: "s", fitc: "No", mfs: "Yes")])
        func isWarned() -> Bool {
            let text = MEAText.configurationUntried(major: 21, in: Localization.appLanguage)
            return descendants(of: controller.view, ToolNoticeBanner.self).contains { banner in
                descendants(of: banner, NSTextField.self).contains { $0.stringValue.contains(text) }
            }
        }
        controller.loadViewIfNeeded()
        controller.showConfiguration([block], untriedMajor: 21)
        XCTAssertTrue(isWarned())
        controller.showConfiguration([block])
        XCTAssertFalse(isWarned())
    }

    /// The Configuration tab's warnings and column names stay in sight: the
    /// list's own, or once the rows are scrolled the same ones at the same
    /// place over them. In a low panel the names alone, and another tab takes
    /// all of it away.
    func testTheConfigurationTopStaysInSight() throws {
        let controller = MEAToolViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = controller.view
        window.orderFront(nil)
        defer { window.close() }
        let rows = (0 ..< 60).map {
            MEAConfigurationRow(name: "Setting \($0)", identifier: "s\($0)", fitc: "No", mfs: "Yes")
        }
        controller.showConfiguration([.init(alias: "A", detail: "/a, 1 byte", rows: rows)],
                                     isOEMMissing: true, isIntelForeign: true)
        let tabs = try XCTUnwrap(descendants(of: controller.view, NSSegmentedControl.self).first)
        func show(tab: Int) {
            tabs.selectedSegment = tab
            tabs.sendAction(tabs.action, to: tabs.target)
            window.layoutIfNeeded()
        }
        show(tab: 1)

        func place(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }
        func top() throws -> MEAConfigurationFloatingTop {
            try XCTUnwrap(descendants(of: controller.view, MEAConfigurationFloatingTop.self).first)
        }
        let floating = try top()
        let scroll = try XCTUnwrap(descendants(of: controller.view, MEAConfigurationHeader.self)
            .compactMap(\.enclosingScrollView).first)
        let content = try XCTUnwrap(scroll.documentView)
        XCTAssertTrue(floating.isHidden)
        let listBanner = try place(XCTUnwrap(descendants(of: content, ToolNoticeBanner.self).first))
        let listNames = try place(XCTUnwrap(descendants(of: content, ToolFieldRow.self).first))

        // From the first point on, and nothing has moved.
        for offset in [1.0, 400] {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
            window.layoutIfNeeded()
            XCTAssertFalse(floating.isHidden)
            let banner = try XCTUnwrap(floating.banner)
            XCTAssertFalse(banner.isHidden)
            let names = try place(XCTUnwrap(descendants(of: floating, ToolFieldRow.self).first))
            for (shown, own) in [(place(banner), listBanner), (names, listNames)] {
                XCTAssertEqual(shown.minX, own.minX, accuracy: 0.5)
                XCTAssertEqual(shown.minY, own.minY, accuracy: 0.5)
                XCTAssertEqual(shown.size.width, own.size.width, accuracy: 0.5)
            }
            XCTAssertEqual(place(floating).width, place(scroll.contentView).width, accuracy: 0.5)
            XCTAssertEqual(scroll.scrollerInsets.top, floating.frame.height, accuracy: 0.5)
        }

        // A page on, the first row that was not seen whole is.
        func uncovered() -> NSRect {
            var seen = scroll.contentView.bounds
            seen.origin.y += floating.frame.height
            seen.size.height -= floating.frame.height
            return seen
        }
        let next = try XCTUnwrap(descendants(of: content, ToolFieldRow.self)
            .map { scroll.contentView.convert($0.bounds, from: $0) }
            .first { $0.maxY > uncovered().maxY })
        let before = scroll.contentView.bounds.minY
        scroll.pageDown(nil)
        let paged = Date() + 5
        while scroll.contentView.bounds.minY < before + 50, Date() < paged {
            RunLoop.main.run(until: Date() + 0.05)
        }
        RunLoop.main.run(until: Date() + 0.4)
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, before + 50)
        XCTAssertTrue(uncovered().contains(next), "\(next) is not in \(uncovered())")

        show(tab: 2)
        XCTAssertTrue(floating.isHidden)
        show(tab: 1)
        XCTAssertFalse(floating.isHidden)

        // Too low for both, then high enough again.
        let whole = floating.frame.height
        for (height, both) in [(250.0, false), (500, true)] {
            window.setContentSize(NSSize(width: 600, height: height))
            window.layoutIfNeeded()
            XCTAssertFalse(floating.isHidden)
            XCTAssertEqual(floating.banner?.isHidden, !both)
            XCTAssertEqual(floating.frame.height == whole, both)
            XCTAssertEqual(scroll.scrollerInsets.top, floating.frame.height, accuracy: 0.5)
        }

        // Narrower, where the words wrap, and another type size, which builds
        // the list and its top anew.
        window.setContentSize(NSSize(width: 400, height: 900))
        window.layoutIfNeeded()
        XCTAssertGreaterThan(floating.frame.height, whole)
        XCTAssertEqual(scroll.scrollerInsets.top, floating.frame.height, accuracy: 0.5)
        let size = ToolPanelFont.size
        defer { zoom(to: size) }
        zoom(to: size + 4)
        window.layoutIfNeeded()
        let rebuilt = try top()
        XCTAssertFalse(rebuilt === floating)
        XCTAssertFalse(rebuilt.isHidden)
        XCTAssertEqual(scroll.scrollerInsets.top, rebuilt.frame.height, accuracy: 0.5)

        scroll.contentView.scroll(to: .zero)
        XCTAssertTrue(rebuilt.isHidden)
        XCTAssertEqual(scroll.scrollerInsets.top, 0)
    }

    /// A file that was read as ME firmware but gave no configuration — here an
    /// unidentified $FPT image, which no generation's map covers — says so on
    /// the Configuration tab, not "No ME firmware" beside a Summary full of it.
    func testTheConfigurationTabOfFirmwareWithoutAMapSaysNoConfiguration() throws {
        _ = try open(METestImage.fptFile())
        let panel = try panel()
        let tabs = try XCTUnwrap(
            descendants(of: panel, NSSegmentedControl.self).first { $0.segmentCount == 3 })
        tabs.selectedSegment = 1
        tabs.sendAction(tabs.action, to: tabs.target)
        window?.layoutIfNeeded()

        let shown = descendants(of: panel, NSTextField.self)
            .filter { isOnScreen($0, under: panel) }.map(\.stringValue)
        XCTAssertTrue(shown.contains("No configuration read"), "\(shown)")
        XCTAssertFalse(shown.contains("No ME firmware"), "\(shown)")

        // Back on the Summary the firmware is there, and nothing says otherwise.
        tabs.selectedSegment = 0
        tabs.sendAction(tabs.action, to: tabs.target)
        window?.layoutIfNeeded()
        XCTAssertFalse(try shownRows(of: panel).isEmpty)
    }

    /// An FPT table in a file is a reason the analysis has something to say on
    /// the tree: the regions it lists, each a row standing for real bytes. The
    /// tree opens on the Full Tree tab only.
    func testRegionsAppearOnTheFullTreeTabAndSelectingOnePublishesItsRange()
        throws {
        _ = try open(METestImage.fptFile())

        try showFullTree()
        let tree = try outline()

        // The identity the engine can always name is the first root; the FPT
        // table the file carries is the group that opens into its regions. The
        // file also decoded checksums, so the roots are not only these two — the
        // group is found by what it says rather than by a count of rows.
        XCTAssertEqual(titleText(tree, row: 0), "Firmware")
        let regionsRow = try XCTUnwrap(row(ofTitle: "Regions (FPT)", in: tree))
        XCTAssertEqual(subtitleText(tree, row: regionsRow), "2 regions")

        // Open the group: one row per region, each subtitled by its byte range.
        tree.expandItem(tree.item(atRow: regionsRow))
        XCTAssertEqual(subtitleText(tree, row: try XCTUnwrap(row(ofTitle: "FTUE", in: tree))),
                       "0x1000 · 0x800")
        XCTAssertEqual(subtitleText(tree, row: try XCTUnwrap(row(ofTitle: "rbe", in: tree))),
                       "0x2000 · 0x200")

        // Picking FTUE publishes the bytes it stands for as the one zone,
        // focused — and the selection is not lost to the re-show the selection
        // itself causes.
        let ftueRow = try XCTUnwrap(row(ofTitle: "FTUE", in: tree))
        tree.selectRowIndexes(IndexSet(integer: ftueRow), byExtendingSelection: false)
        let zones = controller?.windowModel.pane1.zones
        XCTAssertEqual(zones?.zones.map(\.id), ["1/0"])
        XCTAssertEqual(zones?.zones.map(\.range), [0x1000..<0x1800])
        XCTAssertEqual(zones?.focus, "1/0")
        XCTAssertEqual(tree.selectedRow, ftueRow,
                       "the selection survives the re-show the selection itself causes")

        // The detail list says the row's own things: its offset and its size.
        // The row's name is the detail's title, and its fields are the rows
        // under it.
        XCTAssertTrue(descendants(of: try panel(), NSTextField.self).map(\.stringValue)
            .contains("FTUE"), "the row's name heads the detail")
        let rows = try shownRows(of: try panel())
        XCTAssertTrue(rows.map(\.valueText).contains("0x800 (2048 bytes)"),
                      "\(rows.map(\.texts))")
    }

    /// The region's SHA-256/SHA-384/CRC-32 are three passes over the whole
    /// buffer for three rows, so the engine leaves them out of a parse. The row
    /// is still there, with placeholders, and looking at it is what asks.
    /// A row of the tree is one object for as long as the tree has its shape:
    /// choosing a row does not show the tree again under it, so the row the
    /// reader clicked stays selected and what was open stays open — and a
    /// re-show of the same analysis keeps both. A value handed to the outline
    /// was boxed afresh on every ask; the outline took each reload for a new
    /// tree, lost the selection and opened its rows again from the top.
    func testChoosingARowKeepsTheTreeAsItWas() throws {
        _ = try open(METestImage.fptFile())
        try showFullTree()
        let tree = try outline()
        let regionsRow = try XCTUnwrap(row(ofTitle: "Regions (FPT)", in: tree))
        let regions = try XCTUnwrap(tree.item(atRow: regionsRow) as AnyObject?)
        tree.expandItem(regions)
        let ftueRow = try XCTUnwrap(row(ofTitle: "FTUE", in: tree))
        let ftue = try XCTUnwrap(tree.item(atRow: ftueRow) as AnyObject?)

        (tree as? ToolPanelOutlineView)?.handlingClick {
            tree.selectRowIndexes(IndexSet(integer: ftueRow), byExtendingSelection: false)
        }
        XCTAssertEqual(tree.selectedRow, ftueRow, "the clicked row stays selected")
        XCTAssertTrue(tree.item(atRow: ftueRow) as AnyObject === ftue,
                      "and is the same row, not one built again")
        XCTAssertTrue(tree.isItemExpanded(regions), "the group stays open")

        // The same analysis shown again — a tab switched away and back.
        try showFullTree()
        XCTAssertTrue(tree.item(atRow: regionsRow) as AnyObject === regions)
        XCTAssertTrue(tree.isItemExpanded(regions), "still open after a re-show")
        XCTAssertEqual(tree.selectedRow, ftueRow, "still selected after a re-show")
    }

    /// Without `FileTable.dat` — offline, or not downloaded yet — an EFS
    /// volume located with a Flash Image Tool table is still named, and the
    /// MFS volume beside it is not. That answer is the answer for this
    /// reading: the names are asked for once. Asked again at once, the panel
    /// re-showed its tree in a loop, and a click's selection was put back
    /// before it landed.
    func testNamesMissingOfflineAreAskedForOncePerReading() throws {
        let source = OfflineFileTableSource()
        _ = try openWithoutWaiting(METestImage.fptFile(), dataSource: source,
                                   cachedAnalysis: try analysisWithAToolNamedEFS())
        let session = try session()
        var displays = 0
        session.onDisplay = { _ in displays += 1 }
        let settled = expectation(description: "the panel has had time to ask again")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        session.onDisplay = nil
        XCTAssertEqual(source.fileTableFetches, 1, "one ask for the names, not a loop")
        XCTAssertLessThanOrEqual(displays, 2,
                                 "the reading, and once more with the EFS names — not over and over")
    }

    /// A reachable MEA.dat and no `FileTable.dat`, counting the asks for it.
    private final class OfflineFileTableSource: MEADataSource, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var fileTableFetches: Int { lock.withLock { count } }

        func database() async throws -> MEADatabase { MEADatabase(revision: 378) }

        func fileTable() async throws -> FileTable {
            lock.withLock { count += 1 }
            throw MEADataError.offline(underlying: "test offline")
        }
    }

    /// A CSME 18 reading as a booted dump gives it: an FTBL-mode MFS volume
    /// with a file to name, and an EFS volume the engine located with a Flash
    /// Image Tool table.
    private func analysisWithAToolNamedEFS() throws -> FirmwareAnalysis {
        let mfs: [String: Any] = [
            "offset": 0x1FF000, "pageSize": 0x2000, "pageCount": 49,
            "systemPageCount": 1, "dataPageCount": 48, "signatureValid": true,
            "volumeSize": 0x64000, "computedVolumeSize": 0x64000,
            "fileRecordCount": 1024, "usedFileCount": 1,
            "ftblDictionary": 0x0B, "ftblPlatform": 0x12,
            "ftblReserved": 0, "usesFTBL": true, "presentFileCount": 1,
            "fileBytes": 0x200, "files": [["index": 0, "size": 0x200]],
            "configurations": [], "reservedIntegrity": [],
        ]
        let efs: [String: Any] = [
            "offset": 0x463000, "pageSize": 0x1000, "systemPageCount": 1,
            "dataPageCount": 14, "scratchPageCount": 1, "scratchPagesEmpty": true,
            "dataPageCountMatchesSystem": true, "dictionary": 0x0B,
            "revision": 1, "unknown1": 2, "dictionaryRevision": 1,
            "dataPagesCommitted": 10, "dataPagesReserved": 4,
            "systemHeaderCRCValid": true, "indexesCRCValid": true,
            "firstIndexPaddingEmpty": true, "dataPageOrder": [],
            "dataPageHeaderCRCsValid": true, "dataPageFooterCRCsValid": true,
            "fileTable": "mfit-18.0.10.2285-0B",
            "files": [["fileID": 19, "dataOffset": 0, "storedSize": 0x100,
                       "metadataUnknown": 0xAB12, "contentSize": 0x100]],
        ]
        let base: [String: Any] = [
            "family": "csme", "variant": "CSME",
            "version": ["major": 18, "minor": 0, "hotfix": 5, "build": 2000],
            "release": "production", "type": "region", "sku": "", "platform": "",
            "sizeBytes": 0x800000, "regions": [], "issues": [],
            "mfsVolume": mfs, "efsVolume": efs,
        ]
        return try JSONDecoder().decode(
            FirmwareAnalysis.self, from: JSONSerialization.data(withJSONObject: base))
    }

    func testTheChecksumsRowFillsInWhenItIsLookedAt() throws {
        _ = try open(METestImage.fptFile())
        try showFullTree()
        let tree = try outline()

        let checksumsRow = try XCTUnwrap(row(ofTitle: "Checksums", in: tree))
        let session = try session()

        // Selecting the row is the request; the digests run off the main actor
        // and the row fills in when they land.
        let filled = try waitForDisplay(of: session) {
            tree.selectRowIndexes(IndexSet(integer: checksumsRow),
                                  byExtendingSelection: false)
        }
        XCTAssertNotNil(filled?.checksums?.crc32)

        // Spelled out rather than read off the curator: this is the panel's
        // own text, and the pure target is not linked here.
        let values = try shownRows(of: try panel()).map(\.valueText)
        XCTAssertFalse(values.contains("Loading…"),
                       "the placeholders are gone once the numbers are in: \(values)")
        let crc = try XCTUnwrap(filled?.checksums?.crc32)
        XCTAssertTrue(values.contains(String(format: "0x%08X", crc)), "\(values)")
    }

    /// A revert replaces the bytes wholesale, so the analysis cached against
    /// the pane describes a file that is gone — and the reload has to be
    /// announced with that cache already dropped, or the tool-module re-reads
    /// and finds the stale analysis waiting for it.
    ///
    /// Every other path that replaces the storage — an open, a reload from
    /// disk — drops it first. `revert` alone dropped it afterwards, and only
    /// got away with it because the announcement used to sit in the
    /// coalescing window while the rest of `revert` finished.
    func testARevertDropsTheCachedAnalysisBeforeAnnouncingTheReload() throws {
        let controller = try open(METestImage.fptFile())
        let pane = controller.windowModel.pane1
        XCTAssertNotNil(pane.uefiState.cachedMEAnalysis(),
                        "the analysis that just landed is cached against the pane")

        var cachedWhenAnnounced: Bool?
        let announce = pane.onFullInvalidation
        pane.onFullInvalidation = {
            cachedWhenAnnounced = pane.uefiState.cachedMEAnalysis() != nil
            announce?()
        }
        defer { pane.onFullInvalidation = announce }

        try pane.revert()

        XCTAssertEqual(cachedWhenAnnounced, false,
                       "the reload is announced with nothing stale left to answer with")
    }

    /// A value too long for the column wraps inside it rather than running off
    /// the side: a manifest's SHA-256 is 64 characters, and there is no
    /// sideways scroller to reach the rest of it with.
    func testALongValueWrapsInsideItsColumn() throws {
        _ = try open(METestImage.manifestFile())

        try showFullTree()
        let tree = try outline()
        let manifestRow = try XCTUnwrap(row(ofTitle: "Manifest", in: tree))
        tree.selectRowIndexes(IndexSet(integer: manifestRow), byExtendingSelection: false)
        window?.layoutIfNeeded()

        let panel = try panel()
        let rows = try shownRows(of: panel)
        // The hash is the longest thing the detail shows.
        let hash = try XCTUnwrap(
            rows.first { $0.valueText.count == 64
                && $0.valueText.allSatisfy(\.isHexDigit) },
            "the manifest's SHA-256 is one of the rows: "
                + "\(rows.map(\.texts))"
        )
        let oneLine = ToolPanelFont.body().boundingRectForFont.height

        XCTAssertGreaterThan(hash.textHeight, oneLine,
                             "64 characters do not fit one line of this column")
        // And it stays inside the panel rather than reaching past its edge.
        let inPanel = hash.convert(hash.bounds, to: panel)
        XCTAssertLessThanOrEqual(inPanel.maxX, panel.bounds.maxX,
                                 "the value runs off the side of the panel")
    }

    /// The engine's field names run long, and a column narrower than one of
    /// them cuts it off mid-word ("systemHeaderCRCVa…"). The name column is
    /// one width for every row — never narrower than the shared default, and
    /// never narrower than the longest name in the list — and when the panel
    /// is too narrow for even that, it stops at half the list and the name
    /// wraps instead of being cut.
    func testTheNameColumnFitsTheLongestNameAndStopsAtHalfTheList() throws {
        _ = try open(METestImage.manifestFile())

        try showFullTree()
        let tree = try outline()
        let manifestRow = try XCTUnwrap(row(ofTitle: "Manifest", in: tree))
        tree.selectRowIndexes(IndexSet(integer: manifestRow), byExtendingSelection: false)
        window?.layoutIfNeeded()

        let rows = try shownRows(of: try panel())
        let longest = try XCTUnwrap(rows.max { textWidth($0.label) < textWidth($1.label) },
                                    "the manifest's detail has named rows")

        // One column for every row, so the values line up: as wide as the
        // longest name the list carries, and at least the shared default —
        // which is a floor under it rather than a cap, the rule
        // `ToolFieldListTests` holds with a name of its own.
        let widths = Set(rows.map { $0.nameColumnWidth.rounded() })
        XCTAssertEqual(widths.count, 1, "one column for every row: \(widths)")
        let column = try XCTUnwrap(widths.first)
        XCTAssertGreaterThanOrEqual(column, ToolPanelFont.detailLabelWidth,
                                    "never narrower than the shared default")
        XCTAssertGreaterThanOrEqual(column, textWidth(longest.label),
                                    "\"\(longest.label)\" is shown whole")

        // Squeezed — the narrowest panel the split allows, zoomed to the
        // largest type the app offers — and the name no longer fits in half
        // the list. The column stops there and the name wraps.
        let controller = try XCTUnwrap(self.controller)
        controller.setToolPanelWidth(ToolController.minPanelWidth, animated: false)
        zoom(to: ToolPanelFont.sizeRange.upperBound)
        window?.layoutIfNeeded()

        let squeezed = try shownRows(of: try panel())
        let widest = try XCTUnwrap(squeezed.first { $0.label == longest.label })
        // The column gives up the gap between the two blocks of a row, so half
        // the list is where it stops and half the gap is where it lands.
        let half = (try detailContent().frame.width - ToolFieldRow.columnSpacing) / 2
        let zoomedLine = ToolPanelFont.body().boundingRectForFont.height
        XCTAssertLessThan(half, textWidth(widest.label),
                          "the premise: half the list no longer holds the name")
        XCTAssertEqual(widest.nameColumnWidth, half, accuracy: 1,
                       "the column stops at half the list")
        XCTAssertGreaterThan(widest.textHeight, zoomedLine,
                             "and the name wraps rather than being cut")
    }

    /// Zooms to `size` the way the View menu does.
    private func zoom(to size: CGFloat) {
        AppearanceSettings.set(fontFamily: AppearanceSettings.fontFamily,
                               rowHeightScale: AppearanceSettings.rowHeightScale,
                               fontSize: size)
        window?.layoutIfNeeded()
    }

    /// The list in front on the current tab: the Summary tab's, or the detail
    /// under the tree on the Full Info tab. A hidden list keeps its rows in the
    /// hierarchy — `descendants(of:)` finds them all — so what is on screen is
    /// what tells the two apart. A tab with nothing to show yet has no list in
    /// front at all.
    private func shownList() throws -> ToolDetailScroll {
        let panel = try panel()
        return try XCTUnwrap(
            descendants(of: panel, ToolDetailScroll.self).first { isOnScreen($0, under: panel) },
            "a list in front on this tab")
    }

    /// That list's rows — the shape the panel's summary and the detail under
    /// its tree are both drawn in (`ToolFieldList`), one row per field.
    private func shownRows(of panel: NSView) throws -> [ToolFieldRow] {
        descendants(of: try shownList(), ToolFieldRow.self)
    }

    private func detailContent() throws -> NSStackView {
        try shownList().content
    }

    /// Whether `view` is actually shown: a view stays in the hierarchy — and in
    /// `descendants(of:)` — while it is hidden, and so does everything under a
    /// hidden ancestor, which is exactly how a tab switch works here.
    private func isOnScreen(_ view: NSView, under root: NSView) -> Bool {
        var here: NSView? = view
        while let step = here, step !== root.superview {
            if step.isHidden { return false }
            here = step.superview
        }
        return true
    }

    /// What a row's own name needs on one line, in the font the rows are drawn
    /// in.
    private func textWidth(_ name: String) -> CGFloat {
        (name as NSString).size(withAttributes: [.font: ToolPanelFont.body()]).width
    }

    /// A section that holds nothing reads grey across the whole row — name and
    /// value both: it is a place in the layout, not something to go and look
    /// at. A row with bytes in it is drawn at full strength in both columns.
    func testAnEmptySectionIsGreyThroughoutInTheTree() throws {
        _ = try open(METestImage.fptFileWithEmptyRegion())

        try showFullTree()
        let tree = try outline()
        let regionsRow = try XCTUnwrap(row(ofTitle: "Regions (FPT)", in: tree))
        tree.expandItem(tree.item(atRow: regionsRow))
        window?.layoutIfNeeded()

        func colours(row: Int) throws -> (name: NSColor?, value: NSColor?) {
            let name = try XCTUnwrap(
                tree.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)
            let value = try XCTUnwrap(
                tree.view(atColumn: 1, row: row, makeIfNecessary: true) as? NSTableCellView)
            return (name.textField?.textColor, value.textField?.textColor)
        }

        let emptyRow = try XCTUnwrap(row(ofTitle: "FTUP", in: tree))
        XCTAssertEqual(subtitleText(tree, row: emptyRow), "0x3000 · Empty",
                       "the value says the section holds nothing")
        let empty = try colours(row: emptyRow)
        XCTAssertEqual(empty.value, .secondaryLabelColor)
        XCTAssertEqual(empty.name, .secondaryLabelColor,
                       "and the name with it — the row is quiet, not half-quiet")

        // A region with bytes in it is drawn as before.
        let real = try colours(row: try XCTUnwrap(row(ofTitle: "FTUE", in: tree)))
        XCTAssertEqual(real.value, .labelColor)
        XCTAssertEqual(real.name, .labelColor)
    }

    /// Any change is a reason to read the file again: the analysis is automatic,
    /// and it runs afresh on a content change exactly as on a first open.
    func testAChangeToTheContentRunsTheAnalysisAgain() throws {
        _ = try open(METestImage.fptFile())
        let session = try session()

        // A whole-content change — a reload, the kind of edit that moves every
        // offset — re-parses, and the panel shows a fresh analysis.
        let refreshed = try waitForDisplay(of: session, after: {
            session.contentChanged(.reloaded)
        })
        XCTAssertNotNil(refreshed, "a content change re-runs the analysis")
    }

    /// Another file opened into the pane is another analysis to wait for, and
    /// until it lands the panel is as it opens — the wait, no summary, no tree
    /// — rather than the last file's analysis under the new file's name.
    func testAnotherFileShowsTheWaitNotTheLastFilesAnalysis() throws {
        let controller = try open(METestImage.fptFile())
        let panel = try panel()
        XCTAssertTrue(try shownRows(of: panel).map(\.label).contains("Family"),
                      "the premise: the first file's summary is up")

        let other = try tempFile(METestImage.fptFile())
        files.append(other)
        let session = try session()
        let landed = expectation(description: "the other file's analysis lands")
        session.onDisplay = { _ in landed.fulfill() }
        try controller.windowModel.pane1.open(url: other)
        window?.layoutIfNeeded()

        let waiting = descendants(of: panel, NSTextField.self).map(\.stringValue)
        // The empty tab shows the placeholder rather than a list, so the rows
        // are asked of the panel itself: none of them may be left over.
        let stillThere = descendants(of: panel, ToolFieldRow.self).map(\.label)
        XCTAssertFalse(stillThere.contains("Family"),
                       "no summary of the last file: \(stillThere)")
        XCTAssertTrue(waiting.contains("Analyzing the ME firmware…"), "the wait, as on a first open: \(waiting)")
        XCTAssertEqual(try outline().numberOfRows, 0, "and no tree")

        wait(for: [landed], timeout: 5)
        session.onDisplay = nil
        window?.layoutIfNeeded()
        XCTAssertTrue(try shownRows(of: panel).map(\.label).contains("Family"),
                      "the new file's summary takes its place")
    }

    // MARK: - Parking

    /// Coming back to the ME Analyzer hands it the tab and the row it was on:
    /// the panel is switchable, not a thing you lose your place in.
    func testComingBackKeepsTheTabAndTheSelection() throws {
        _ = try open(METestImage.fptFile())
        try showFullTree()

        let tree = try outline()
        let regionsRow = try XCTUnwrap(row(ofTitle: "Regions (FPT)", in: tree))
        tree.expandItem(tree.item(atRow: regionsRow))
        let ftueRow = try XCTUnwrap(row(ofTitle: "FTUE", in: tree))
        tree.selectRowIndexes(IndexSet(integer: ftueRow), byExtendingSelection: false)

        // Away to None and back to the ME Analyzer.
        controller?.tools.activate(nil, animated: false)
        XCTAssertEqual(controller?.tools.parkedModuleIdentifiers,
                       [MEAToolModule.identifier])
        controller?.tools.activate(MEAToolModule.identifier, animated: false)
        let restored = try waitForDisplay(of: session())
        XCTAssertNotNil(restored, "coming back shows the analysis again")

        // The restored session is on the same tab, with the same row chosen —
        // re-found by its path after the re-parse, so the row is selected again
        // and its ancestors opened.
        let panel = try panel()
        let tabs = try XCTUnwrap(descendants(of: panel, NSSegmentedControl.self).first {
            $0.label(forSegment: 2) == "Full Info"
        })
        XCTAssertEqual(tabs.selectedSegment, 2, "the parked tab comes back")
        let outlineAfter = try outline()
        let row = outlineAfter.selectedRow
        XCTAssertGreaterThanOrEqual(row, 0, "the parked row comes back selected")
        XCTAssertEqual(titleText(outlineAfter, row: row), "FTUE")
        XCTAssertEqual(controller?.windowModel.pane1.zones.zones.map(\.id), ["1/0"])
    }

    // MARK: - A database the panel cannot reach

    /// An unreachable firmware database is a problem with a remedy: the status
    /// line says so in red and offers Try Again, which re-runs the same failed
    /// read — and, still offline, lands on the same problem.
    func testAnOfflineDatabaseShowsTheProblemAndRetryReAttempts() throws {
        // A manifest-bearing file, so identification asks for MEA.dat at all.
        _ = try open(METestImage.manifestFile(), dataSource: OfflineSource())
        let session = try session()

        // The status line is red and names the failure, and the panel offers
        // the way out.
        let panel = try panel()
        let notice = try XCTUnwrap(
            descendants(of: panel, NSTextField.self).first {
                $0.stringValue.contains("Could not reach the MEAnalyzer repository")
            })
        XCTAssertEqual(notice.textColor, SemanticColors.bad)
        let retry = try XCTUnwrap(
            descendants(of: panel, NSButton.self).first { $0.title == "Try Again" })
        XCTAssertFalse(retry.isHidden)

        // The empty tab above the line stops promising a summary and points at
        // the line that says why there is none.
        let text = descendants(of: panel, NSTextField.self).map(\.stringValue)
        XCTAssertTrue(text.contains("The analysis did not finish"), "\(text)")
        XCTAssertFalse(text.contains("Analyzing the ME firmware…"),
                       "the failure is not still a wait: \(text)")
        XCTAssertEqual(controller?.windowModel.pane1.zones.zones.isEmpty ?? true, true,
                       "no analysis, no zone")

        // Try Again re-runs the read — a second display, still the same failure
        // while the source is offline. (Recovery when it is reachable again is
        // the reactivation case above.)
        let retried = try waitForDisplay(of: session, after: {
            retry.performClick(nil)
        })
        XCTAssertNil(retried, "still offline, still no analysis")
        XCTAssertEqual(notice.stringValue.contains("Could not reach the MEAnalyzer repository"),
                       true)
    }

    /// A firmware database that has been replaced makes every analysis made
    /// against the old one a description of a world that is gone — the
    /// identification, the names and the known-bad hashes all came out of that
    /// file. The panel reads again rather than answering out of what it has: the
    /// pane's cache drops the analysis on the same event, and this re-reading
    /// does not go near it either, so the answer comes from the new database
    /// whichever of the two arrives first.
    func testANewDatabaseMakesThePanelReadAgain() throws {
        let source = CountingAnnouncingSource()
        _ = try open(METestImage.manifestFile(), dataSource: source)
        XCTAssertEqual(source.fetches, 1, "the first analysis read the database")

        try waitForDisplay(of: session()) { source.aNewDatabaseHasArrived() }
        XCTAssertEqual(source.fetches, 2,
                       "and the new one made the panel read the database again")
    }

    /// An analysis whose two status-bearing fields are both a passed check: the
    /// identity's File System State — a volume that is fully set up — and the
    /// metadata table's Unmatched Hashes, which every module accounted for.
    private func analysisWithStatuses() throws -> FirmwareAnalysis {
        let base: [String: Any] = [
            "family": "csme",
            "variant": "CSME",
            "version": ["major": 15, "minor": 40, "hotfix": 37, "build": 3121],
            "release": "production",
            "type": "region",
            "sku": "",
            "platform": "",
            "sizeBytes": 0x4000,
            "regions": [],
            "issues": [],
            "mfsState": "configured",
            "rbePmMetadata": [[
                "id": 0, "variant": "r2", "unknown0": 0, "deviceID": 0, "vendorID": 0x8086,
                "sizeUncompressed": 0x1000, "sizeCompressed": 0x80, "hash": "CD",
            ]],
            "unmatchedMetadataHashes": [],
        ]
        return try JSONDecoder().decode(
            FirmwareAnalysis.self,
            from: JSONSerialization.data(withJSONObject: base))
    }

    /// One status, one rendering — and the same one for each field that carries
    /// a status. `ME -> Firmware -> File System State` reads the same in this
    /// panel's detail, in the UEFI Structure's detail and in the Summary's row,
    /// and `Unmatched Hashes` reads the same wherever it appears: bold, in the
    /// app's colour for the status, and led by the tick a passed check carries.
    /// That mark is the tone's own, which is what makes the three agree.
    func testTheDetailDrawsStatusValuesLikeTheOtherPanels() throws {
        _ = try openWithoutWaiting(METestImage.manifestFile(),
                                   cachedAnalysis: try analysisWithStatuses())
        _ = try waitForDisplay(of: session())
        try showFullTree()
        let tree = try outline()
        let panel = try panel()

        /// The rows reading exactly `value` behind its tick — the whole string,
        /// so a row drawn without the mark is a failure to find rather than a
        /// quietly passing assertion. Every list in the panel is searched, the
        /// hidden one included: the summary and the detail behind the tree are
        /// drawn from the same call, and a reader switching tabs must not find
        /// two colours.
        func assertDrawn(_ value: String, under rowTitle: String) throws {
            let index = try XCTUnwrap(row(ofTitle: rowTitle, in: tree),
                                      "the \(rowTitle) row")
            tree.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            window?.layoutIfNeeded()

            let all = descendants(of: panel, ToolFieldRow.self)
            let shown = all.filter { $0.attributedValue.string == "\u{FFFC} " + value }
            XCTAssertFalse(shown.isEmpty,
                           "“\(value)” is on screen behind its tick: "
                           + "\(all.map(\.texts))")
            for row in shown {
                let text = row.attributedValue
                let at = (text.string as NSString).range(of: value).location
                XCTAssertEqual(
                    text.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor,
                    SemanticColors.good, "a passed check reads in the app's green")
                let font = text.attribute(.font, at: at, effectiveRange: nil) as? NSFont
                XCTAssertEqual(font?.fontDescriptor.symbolicTraits.contains(.bold), true,
                               "and bold, so it reads at a glance")
            }
        }

        try assertDrawn("Configured", under: "Firmware")
        try assertDrawn("None", under: "RBE/PM Metadata")
    }
}

// MARK: - The ME image the app-suite parses

/// Synthetic ME region bytes, built by hand — the app suite's own fixtures,
/// since the engine's test fixtures do not ship. Layout mirrors the engine's
/// own `FPTFixture`/`ManifestFixture`.
enum METestImage {
    /// Little-endian `UInt32` at `offset` in `bytes`.
    private static func u32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        for shift in stride(from: 0, to: 32, by: 8) {
            bytes[offset + shift / 8] = UInt8((value >> shift) & 0xFF)
        }
    }

    /// A 0x4000 region: a `$FPT` v2.0 header at its base listing two regions —
    /// FTUE at 0x1000 (0x800 bytes) and rbe at 0x2000 (0x200 bytes) — with the
    /// rest of the region erased. A pure-FPT parse: no manifest, so no database
    /// read, and the tree shows identity + Regions (FPT).
    static func fptFile() -> [UInt8] {
        var bytes = [UInt8](repeating: 0xFF, count: 0x4000)

        let header = 0
        for (index, byte) in "$FPT".utf8.enumerated() {
            bytes[header + index] = byte
        }
        u32(2, into: &bytes, at: header + 0x04)     // NumPartitions
        bytes[header + 0x08] = 0x20                 // HeaderVersion
        bytes[header + 0x09] = 0x10                 // EntryVersion
        bytes[header + 0x0A] = 0x20                 // HeaderLength

        // FTUE: 0x1000, 0x800, flags 0x01.
        let ftue = header + 0x20
        for (index, byte) in "FTUE".utf8.enumerated() { bytes[ftue + index] = byte }
        u32(0x1000, into: &bytes, at: ftue + 0x08)
        u32(0x800, into: &bytes, at: ftue + 0x0C)
        u32(0x01, into: &bytes, at: ftue + 0x1C)

        // rbe: 0x2000, 0x200, flags 0. The 4-byte name field is written full,
        // not left to the 0xFF fill: a decoder reads all four bytes, and an
        // erased 0xFF where the terminator should be reads as no name.
        let rbe = header + 0x40
        for (index, byte) in "rbe".utf8.enumerated() { bytes[rbe + index] = byte }
        bytes[rbe + 3] = 0
        u32(0x2000, into: &bytes, at: rbe + 0x08)
        u32(0x200, into: &bytes, at: rbe + 0x0C)
        u32(0, into: &bytes, at: rbe + 0x1C)

        return bytes
    }

    /// The same table with a third region that claims a place and no bytes —
    /// `FTUP` at 0x3000, size 0. What an image looks like where the layout
    /// leaves a slot unused.
    static func fptFileWithEmptyRegion() -> [UInt8] {
        var bytes = fptFile()
        u32(3, into: &bytes, at: 0x04)              // NumPartitions
        let ftup = 0x60
        for (index, byte) in "FTUP".utf8.enumerated() { bytes[ftup + index] = byte }
        u32(0x3000, into: &bytes, at: ftup + 0x08)  // Offset
        u32(0, into: &bytes, at: ftup + 0x0C)       // Size — none
        u32(0x01, into: &bytes, at: ftup + 0x1C)
        return bytes
    }

    /// A region that is one `$MN2` R1 manifest at its base — enough for the
    /// analysis to reach identification, where the firmware database is read.
    /// With an offline data source that read fails and the panel says so.
    static func manifestFile() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 0x284)

        func put(_ value: [UInt8], at offset: Int) {
            for (i, b) in value.enumerated() { bytes[offset + i] = b }
        }
        func u16(_ value: UInt16, at offset: Int) {
            put([UInt8(value & 0xFF), UInt8(value >> 8)], at: offset)
        }
        // HeaderLength 0xA1 dwords, R1 header version, Production flags.
        u32(0xA1, into: &bytes, at: 0x04)
        u32(0x1_0000, into: &bytes, at: 0x08)
        u32(0x1, into: &bytes, at: 0x0C)
        u16(0x8086, at: 0x10)                        // VEN_ID — the anchor
        bytes[0x14] = 0x24                           // Day (BCD)
        bytes[0x15] = 0x03                           // Month (BCD)
        u16(0x2021, at: 0x16)                        // Year (BCD)
        put(Array("$MN2".utf8), at: 0x1C)            // Tag
        u32(0x1000_0000, into: &bytes, at: 0x20)     // R1 BuildTag
        u16(15, at: 0x24); u16(40, at: 0x26)
        u16(37, at: 0x28); u16(3121, at: 0x2A)
        u32(3, into: &bytes, at: 0x2C)               // SVN
        u16(15, at: 0x30); u16(40, at: 0x32)         // MEU major/minor
        u16(0, at: 0x34); u16(0, at: 0x36)           // MEU hotfix/build
        u32(0x40, into: &bytes, at: 0x78)            // PublicKeySize (dwords)
        u32(1, into: &bytes, at: 0x7C)               // ExponentSize
        put(Array(0..<0x100).map { UInt8($0 % 0x100) }, at: 0x80)     // RSA key
        put([0x01, 0x00, 0x01, 0x00], at: 0x180)     // Exponent (65537)
        put(Array(0..<0x100).map { UInt8((0xFF - ($0 % 0x100)) & 0xFF) },
            at: 0x184)                                // Signature

        return bytes
    }
}
