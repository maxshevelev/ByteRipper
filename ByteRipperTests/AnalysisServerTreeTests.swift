import CodeAnalysis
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
