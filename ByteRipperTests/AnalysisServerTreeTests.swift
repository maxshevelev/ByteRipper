import CodeAnalysis
import Localization
import XCTest
@testable import ByteRipper

/// The Analysis Server tab's tree while the catalogue changes under it
/// (`Design/CATALOG.md`, C12): a branch that is open shows its modules after
/// every read, whatever happened to the reads before.
@MainActor
final class AnalysisServerTreeTests: XCTestCase {
    /// The server: how many modules the firmware holds, and what its next
    /// reads of them do.
    private actor Server {
        var modules = 1
        var failures = 0
        var delay: UInt64 = 0
        struct Down: Error {}
        func set(modules: Int? = nil, failures: Int? = nil, delay: UInt64? = nil) {
            if let modules { self.modules = modules }
            if let failures { self.failures = failures }
            if let delay { self.delay = delay }
        }
        func answer(_ request: Data) async throws -> Data {
            let asked = try JSONSerialization.jsonObject(with: request) as? [String: Any] ?? [:]
            let counts = #"{"complete":0,"mechanical":0,"partial":\#(modules)}"#
            guard asked["firmware"] != nil else {
                return Data(#"{"catalogue_version":\#(CatalogBook.currentSchema),"next":null,"unknown":{"complete":0,"mechanical":0,"partial":0},"boards":[{"id":"b","board":"NM-D711","title":"NM-D711","model":null,"devices":[],"firmware":[{"id":"fw9","profile":"uefi","version":"H1CN56WW","chip":null,"devices":[],"counts":\#(counts)}]}]}"#.utf8)
            }
            let list = (0..<modules).map {
                #"{"kind":"PE32","module":"\#(SHA256Digest(data: Data([UInt8($0)])).hex)","name":"M\#($0)","readiness":"partial","revision":1}"#
            }.joined(separator: ",")
            let wait = delay
            if wait > 0 { try? await Task.sleep(nanoseconds: wait) }
            if failures > 0 { failures -= 1; throw Down() }
            return Data(#"{"catalogue_version":\#(CatalogBook.currentSchema),"next":null,"firmware":{"id":"fw9","profile":"uefi","version":"H1CN56WW","chip":null,"devices":[],"counts":\#(counts),"modules":[\#(list)]}}"#.utf8)
        }
    }

    private let server = Server()

    private func makeTab() async -> AnalysisServerViewController {
        let tab = AnalysisServerViewController()
        let server = server
        tab.clientForTesting = CatalogClient(call: { try await server.answer($0) })
        let window = makeTestWindow(width: 1000, height: 600)
        window.contentViewController = tab
        window.setContentSize(NSSize(width: 1000, height: 600))
        window.makeKeyAndOrderFront(nil)
        addTeardownBlock { @MainActor in window.close() }
        tab.loadCatalogue()
        await tab.loading?.value
        tab.outline.expandItem(tab.roots.first)
        tab.outline.expandItem(tab.roots.first?.children?.first)
        await rows(["NM-D711", "H1CN56WW", "M0"], in: tab)
        return tab
    }

    private func names(_ tab: AnalysisServerViewController) -> [String] {
        (0..<tab.outline.numberOfRows).compactMap { (tab.outline.item(atRow: $0) as? CatalogTreeNode)?.name }
    }

    /// What the rows on screen say, not only what the tree holds.
    private func drawn(_ tab: AnalysisServerViewController) -> [String] {
        (0..<tab.outline.numberOfRows).compactMap {
            (tab.outline.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue
        }
    }

    private func rows(_ expected: [String], in tab: AnalysisServerViewController,
                      file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<60 where names(tab) != expected { try? await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(names(tab), expected, file: file, line: line)
        XCTAssertEqual(drawn(tab).last, expected.last, file: file, line: line)
    }

    /// The choice of the description's language is at the card's right edge,
    /// after a short name and after one too long for the card.
    func testTheCardsLanguageIsAtTheRight() throws {
        let card = CatalogNodeCard(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let window = makeTestWindow(width: 600, height: 400)
        window.contentView = card
        func popUp(in view: NSView) -> NSPopUpButton? {
            (view as? NSPopUpButton) ?? view.subviews.lazy.compactMap { popUp(in: $0) }.first
        }
        for title in ["EC", String(repeating: "KB9542 EC ", count: 20)] {
            card.show(.init(title: title, mark: nil, fields: [], sentence: nil, isModule: true))
            let button = try XCTUnwrap(popUp(in: card))
            button.addItem(withTitle: "English")
            button.isHidden = false
            button.superview?.isHidden = false
            card.layoutSubtreeIfNeeded()
            let frame = button.convert(button.bounds, to: card)
            XCTAssertEqual(frame.maxX, 600 - 16, accuracy: 4, title)
            XCTAssertGreaterThan(frame.width, 40, title)
        }
    }

    /// What a module's share button sends: the card and the text of the newest
    /// revision in the store, in a file named after both.
    func testTheSharedPDFIsOfTheNewestRevision() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SharedPDF-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = try ContentStore(root: root.appendingPathComponent("store"))
        let bytes = Data("module".utf8)
        let module = ModuleIdentity(sha256: SHA256Digest(data: bytes), size: bytes.count, name: "Fan/Dxe", kind: "PE",
                                    language: "x86:LE:64:default", imageBase: "0x0")
        let recipe = AnalysisRecipe(id: "code-v4-ghidra-12.1.2", exporter: 4, ghidra: "12.1.2", script: "ExportCode.java")
        let artifact = Data(#"{"script_version": 4, "ghidra": "12.1.2", "functions": [], "strings": [], "post_codes": [], "status_code_calls": []}"#.utf8)
        for (rev, words) in [(1, "The old words."), (2, "The new words.")] {
            let object = try store.putObject(Data("# Fan\n\n\(words)\n".utf8))
            try store.putAnalysis(module: module, recipe: recipe, artifact: artifact,
                                  reading: AnalysisReading(rev: rev, description: object), replace: true)
        }
        let document = try await ModuleDescriptionSharing.document(of: module.sha256, language: "en", listed: "Board A",
                                                                   root: root.appendingPathComponent("store"))
        do {
            _ = try await ModuleDescriptionSharing.document(of: module.sha256, language: "ru", listed: nil,
                                                            root: root.appendingPathComponent("store"))
            XCTFail("an English file in place of a Russian one")
        } catch ModuleDescriptionSharing.Failure.noTranslation {}
        XCTAssertEqual(document.card.fields.map(\.value).suffix(3), ["2", module.sha256.hex, "Board A"])
        XCTAssertEqual(document.texts.english, "# Fan\n\nThe new words.\n")
        XCTAssertEqual(document.fileName, "Fan_Dxe r2.pdf")
        let file = try ModuleDescriptionSharing.write(document, under: root.appendingPathComponent("shared"))
        XCTAssertEqual(file.lastPathComponent, "Fan_Dxe r2.pdf")
        XCTAssertTrue(try Data(contentsOf: file).starts(with: Data("%PDF".utf8)))
    }

    /// The card offers it once there is a description to send.
    func testTheCardSharesADescription() {
        let card = CatalogNodeCard(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        var asked = 0
        card.onShareDescription = { _, _ in asked += 1 }
        card.show(.init(title: "Fan", mark: nil, fields: [], sentence: nil, isModule: true))
        XCTAssertFalse(card.offersShare)
        card.setDescription(DescriptionTexts(english: "# Fan\n"))
        XCTAssertTrue(card.offersShare)
        card.clickShare()
        XCTAssertEqual(asked, 1)
        card.setDescription(DescriptionTexts(english: nil))
        XCTAssertFalse(card.offersShare)
    }

    /// The line with the server's state is the tab's header, drawn as a dump
    /// pane's: at the top, the header's height, over the tree.
    func testTheStateLineIsAHeaderAtTheTop() throws {
        let tab = AnalysisServerViewController()
        let window = makeTestWindow(width: 900, height: 600)
        window.contentViewController = tab
        window.setContentSize(NSSize(width: 900, height: 600))
        tab.view.layoutSubtreeIfNeeded()
        let line = tab.stateLine.convert(tab.stateLine.bounds, to: nil)
        let tree = tab.scroll.convert(tab.scroll.bounds, to: nil)
        XCTAssertEqual(line.height, FilePaneView.headerHeight, accuracy: 0.5)
        XCTAssertEqual(line.maxY, tab.view.convert(tab.view.bounds, to: nil).maxY, accuracy: 1)
        XCTAssertLessThanOrEqual(tree.maxY, line.minY + 0.5)
        XCTAssertEqual(tree.minY, 0, accuracy: 1)
    }

    /// The line with the server's state is a header's height and no more:
    /// the rest of the tab is the catalogue's, before it is read, with a node
    /// chosen, whatever sizes the window has gone through, and when something
    /// in the tab would rather be low.
    func testTheStateLineLeavesTheTabToTheCatalogue() async throws {
        func check(_ tab: AnalysisServerViewController, _ what: String, line: UInt = #line) throws {
            let window = try XCTUnwrap(tab.view.window)
            for size in [NSSize(width: 800, height: 375), NSSize(width: 1000, height: 600), NSSize(width: 520, height: 300),
                         NSSize(width: 1400, height: 900), NSSize(width: 800, height: 375)] {
                window.setContentSize(size)
                window.layoutIfNeeded()
                let list = try XCTUnwrap(tab.outline.enclosingScrollView)
                XCTAssertGreaterThan(list.frame.height, tab.view.bounds.height - 60, "\(what), \(size)", line: line)
            }
        }
        let unread = AnalysisServerViewController()
        let window = makeTestWindow(width: 800, height: 375)
        window.contentViewController = unread
        window.makeKeyAndOrderFront(nil)
        addTeardownBlock { @MainActor in window.close() }
        try check(unread, "not read")
        let tab = await makeTab()
        try check(tab, "read")
        let covered = try XCTUnwrap(tab.outline.enclosingScrollView?.superview?.superview)
        let low = covered.heightAnchor.constraint(equalToConstant: 30)
        low.priority = .defaultLow
        low.isActive = true
        try check(tab, "with a wish to be low")
        tab.outline.selectRowIndexes([2], byExtendingSelection: false)
        try check(tab, "a module chosen")
        // A long reason keeps the header one line high.
        tab.stateLabel.stringValue = "The analysis server is not available. "
            + String(repeating: "The server closed the connection before it answered. ", count: 5)
        for width in [520.0, 800] {
            tab.view.window?.setContentSize(NSSize(width: width, height: 375))
            tab.view.window?.layoutIfNeeded()
            XCTAssertEqual(tab.stateLine.frame.height, FilePaneView.headerHeight, accuracy: 0.5, "\(width)")
            XCTAssertLessThanOrEqual(tab.stateLabel.frame.maxX, tab.stateLine.bounds.width, "\(width)")
        }
    }

    /// Open with Code shows a bar on the module's card until its panel is up:
    /// on that card only, and there again when the reader comes back to it.
    func testACardShowsItsModulesCodeBeingLoaded() async throws {
        let tab = await makeTab()
        await server.set(modules: 2)
        tab.catalogueMayHaveChanged()
        await rows(["NM-D711", "H1CN56WW", "M0", "M1"], in: tab)
        tab.card.openingShownAfter = 0
        func choose(_ row: Int) { tab.outline.selectRowIndexes([row], byExtendingSelection: false) }
        choose(2)
        XCTAssertFalse(tab.card.showsOpeningBar)
        let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent("no-store-\(UUID().uuidString)")
        let module = SHA256Digest(data: Data([0]))
        tab.open(module, root: nowhere)
        let load = try XCTUnwrap(tab.openingTask)
        XCTAssertTrue(tab.card.showsOpeningBar)
        XCTAssertFalse(tab.card.canOpenCode, "one load at a time")
        tab.open(module, root: nowhere)
        XCTAssertFalse(load.isCancelled, "asked for again, the load goes on")
        choose(3)
        XCTAssertFalse(tab.card.showsOpeningBar, "another module's card")
        choose(2)
        XCTAssertTrue(tab.card.showsOpeningBar, "and the module's again")
        tab.stopOpening()
        XCTAssertTrue(load.isCancelled)
        XCTAssertFalse(tab.card.showsOpeningBar)
    }

    /// Where the server gives out no modules, nothing offers a module's code:
    /// not the row's menu, not the card, not its hint.
    func testNothingOffersTheCodeWhereTheServerGivesOutNoModules() async throws {
        let tab = await makeTab()
        func menu() -> [String] {
            let menu = NSMenu()
            tab.fill(menu, forRow: 2)
            return menu.items.map(\.title)
        }
        let open = L("Open with Code")
        XCTAssertTrue(menu().contains(open))
        XCTAssertTrue(try XCTUnwrap(tab.card.shownHint).contains("Double-click"))
        tab.outline.selectRowIndexes([2], byExtendingSelection: false)
        XCTAssertTrue(tab.card.showsOpenButton)

        let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent("no-store-\(UUID().uuidString)")
        tab.open(SHA256Digest(data: Data([0])), root: nowhere)
        let load = try XCTUnwrap(tab.openingTask)
        tab.offersCodeForTesting = false
        tab.refresh()
        XCTAssertTrue(load.isCancelled, "an opening under way ends without an error")
        XCTAssertEqual(menu(), [L("Copy Name")])
        XCTAssertFalse(tab.card.showsOpenButton)
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(tab.card.shownCodeNote, "", "a restriction is no missing module")
        tab.outline.deselectAll(nil)
        XCTAssertFalse(try XCTUnwrap(tab.card.shownHint).contains("Double-click"))
    }

    func testAPublishShowsInAnOpenBranch() async {
        let tab = await makeTab()
        await server.set(modules: 3)
        tab.loadCatalogue()
        await rows(["NM-D711", "H1CN56WW", "M0", "M1", "M2"], in: tab)
    }

    /// Changes that come faster than the tab waits before a read do not put
    /// the read off for as long as they last.
    func testAFeedThatDoesNotRestIsStillRead() async {
        let tab = await makeTab()
        await server.set(modules: 2)
        for _ in 0..<8 where tab.outline.numberOfRows < 4 {
            tab.catalogueMayHaveChanged()
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        XCTAssertEqual(names(tab), ["NM-D711", "H1CN56WW", "M0", "M1"], "read while the changes still came")
    }

    /// The branch's read with the catalogue fails, and it is read as it opens.
    func testABranchWhoseReadFailedIsReadAsItOpensAgain() async {
        let tab = await makeTab()
        await server.set(modules: 2, failures: 1)
        tab.loadCatalogue()
        await rows(["NM-D711", "H1CN56WW", "M0", "M1"], in: tab)
    }

    /// The branch is opened while the catalogue is read again.
    func testABranchOpenedDuringAReadOpens() async {
        let tab = await makeTab()
        tab.outline.collapseItem(tab.roots.first?.children?.first)
        await server.set(modules: 2, delay: 100_000_000)
        tab.loadCatalogue()
        tab.outline.expandItem(tab.roots.first?.children?.first)
        await rows(["NM-D711", "H1CN56WW", "M0", "M1"], in: tab)
    }

    /// Several publishes in a row, each read replacing the one before.
    func testReadsThatReplaceEachOtherLeaveNoBranchReading() async {
        let tab = await makeTab()
        await server.set(delay: 60_000_000)
        for count in 2...6 {
            await server.set(modules: count)
            tab.loadCatalogue()
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        await rows(["NM-D711", "H1CN56WW"] + (0..<6).map { "M\($0)" }, in: tab)
    }

    /// The catalogue is replaced while the branch, just opened, is still read:
    /// the read ends for a node the tree no longer has.
    func testATreeReplacedWhileABranchIsReadShowsItsModules() async {
        let tab = await makeTab()
        await server.set(modules: 2, failures: 1, delay: 150_000_000)
        tab.loadCatalogue()
        try? await Task.sleep(nanoseconds: 200_000_000)
        await server.set(modules: 3)
        tab.loadCatalogue()
        await rows(["NM-D711", "H1CN56WW", "M0", "M1", "M2"], in: tab)
    }
}
