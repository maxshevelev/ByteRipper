import AgentKit
import CodeAnalysis
import ToolModuleKit
import UEFIToolUI
import Workspace
import XCTest
@testable import ByteRipper

/// `Design/FRAGMENT_PANELS_PLAN.md`, DK11 and DK12: the Analysis Server tab's
/// panels are written with the session and come back, and an agent finds them.
@MainActor
final class AnalysisServerSessionTests: XCTestCase {
    private var root: URL!
    private var previousRoot: URL?
    private var location: CodeAnalysisLocation!

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ServerSession-\(UUID().uuidString)")
        _ = try ContentStore(root: root)
        previousRoot = UEFIToolModule.codeAnalysisRoot
        UEFIToolModule.codeAnalysisRoot = root
        // Its own location: no server set, so the store on this Mac answers.
        location = CodeAnalysisLocation(localRoot: root, mirrorsRoot: root.appendingPathComponent("Mirrors"),
                                        tokenFile: root.appendingPathComponent("token"))
    }

    override func tearDown() async throws {
        UEFIToolModule.codeAnalysisRoot = previousRoot
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    private func makeTab() -> (AnalysisServerViewController, NSWindow) {
        let tab = AnalysisServerViewController(location: location)
        let window = makeTestWindow(width: 1200, height: 700)
        window.contentViewController = tab
        window.setContentSize(NSSize(width: 1200, height: 700))
        window.makeKeyAndOrderFront(nil)
        tab.view.layoutSubtreeIfNeeded()
        addTeardownBlock { @MainActor in window.close() }
        return (tab, window)
    }

    private func bytes(_ fill: UInt8) -> Data { Data(repeating: fill, count: 0x100) }

    /// Puts the module's analysis in the store, and its bytes when `withBytes`.
    @discardableResult
    private func store(_ fill: UInt8, name: String, withBytes: Bool = true) throws -> SHA256Digest {
        let store = try ContentStore(root: root)
        let data = bytes(fill)
        try store.putAnalysis(
            module: ModuleIdentity(sha256: SHA256Digest(data: data), size: data.count, name: name,
                                   kind: "TE", language: "x86:LE:32:default", imageBase: "0x0"),
            recipe: AnalysisRecipe(id: "code-v2-ghidra-12.1.2", exporter: 2, ghidra: "12.1.2",
                                   script: "ExportCode.java"),
            artifact: Data("""
            {"script_version":2,"ghidra":"12.1.2","functions":[
              {"entry":"0x0","name":"entry","c":"return \(name);","instructions":[
                {"address":"0x0","bytes":"90","mnemonic":"NOP","text":"NOP"}]},
              {"entry":"0x10","name":"Second","c":"return 1;","instructions":[
                {"address":"0x10","bytes":"90","mnemonic":"NOP","text":"NOP"}]}]}
            """.utf8))
        if withBytes { try store.putObject(data) }
        return SHA256Digest(data: data)
    }

    private func openPanel(_ module: SHA256Digest, in tab: AnalysisServerViewController) async throws
        -> FragmentDock.PanelID {
        let opening = try await CatalogModuleOpening.load(module, root: root)
        return try XCTUnwrap(tab.fragments.openCode(of: opening, animated: false))
    }

    private func settle(_ tab: AnalysisServerViewController) async { await tab.panelsReading?.value }

    // MARK: The session (DK11)

    func testTwoPanelsComeBackWithTheirMarksAndTheOneThatWasUp() async throws {
        let first = try store(0x90, name: "CpuPei"), second = try store(0x91, name: "PeiCore")
        let (tab, window) = makeTab()
        let a = try await openPanel(first, in: tab)
        _ = try await openPanel(second, in: tab)
        tab.fragments.pane(a)?.bookmarks?.store.toggle(rowContaining: 0x20)
        tab.fragments.codePane(a)?.go(to: CodeLocation(function: CodeAddress(hex: "0x10")))
        tab.fragments.codePane(a)?.showDecompiledC(false)
        tab.fragments.expand(a, animated: false)

        let recorder = WorkspaceRecorder(
            folder: WorkspaceFolder(url: root.appendingPathComponent("Workspace")), controllers: { [] },
            notes: { nil }, appTabs: { [("analysisServer", window)] })
        let written = try XCTUnwrap(recorder.snapshot().windows.first?.appTabs?.first?.codePanels)
        XCTAssertEqual(written.map(\.module), [first.hex, second.hex])
        XCTAssertEqual(written.map(\.isRaised), [true, false])

        let (again, _) = makeTab()
        again.restorePanels(try JSONDecoder().decode([CatalogPanelState].self, from: JSONEncoder().encode(written)))
        await settle(again)
        let ids = again.fragments.dock.panels
        XCTAssertEqual(ids.compactMap { again.fragments.pane($0)?.status.fileName }, ["CpuPei", "PeiCore"])
        XCTAssertEqual(again.fragments.expanded, ids.first)
        XCTAssertEqual(again.fragments.pane(ids[0])?.bookmarks?.bookmarks.map(\.row), [0x20])
        XCTAssertEqual(again.fragments.pane(ids[1])?.bookmarks?.bookmarks.count, 0)
        XCTAssertEqual(again.fragments.codePane(ids[0])?.selectedFunction?.name, "Second")
        XCTAssertEqual(again.fragments.codePane(ids[0])?.showsDecompiledC, false)
        // The listing opens on the function's first instruction, as every
        // code panel does: the function is what is compared.
        let rewritten = try XCTUnwrap(again.sessionPanels())
        XCTAssertEqual(rewritten.map(\.module), written.map(\.module))
        XCTAssertEqual(rewritten.map(\.bookmarks), written.map(\.bookmarks))
        XCTAssertEqual(rewritten.map(\.isRaised), written.map(\.isRaised))
        XCTAssertEqual(rewritten.map { $0.code.place?.function }, written.map { $0.code.place?.function })
    }

    func testAPanelNotAtHandIsKeptUntilTheServerAnswersAndComesAsAPill() async throws {
        let module = try store(0x90, name: "CpuPei", withBytes: false)
        let other = try store(0x91, name: "PeiCore")
        let state = CatalogPanelState(module: module.hex, code: CodeScreenState(manifest: try manifest(module)),
                                      bookmarks: [BookmarkState(row: 0x20, name: "")], isRaised: true)
        let (tab, _) = makeTab()
        tab.restorePanels([state])
        await settle(tab)
        XCTAssertTrue(tab.fragments.isEmpty)
        XCTAssertEqual(tab.sessionPanels(), [state])
        XCTAssertEqual(tab.sessionPanels(), [state], "a second snapshot has it too")

        // The reader is in another panel when the server answers.
        let up = try await openPanel(other, in: tab)
        try ContentStore(root: root).putObject(bytes(0x90))
        tab.openWaitingPanels()
        await settle(tab)
        XCTAssertEqual(tab.fragments.count, 2)
        XCTAssertEqual(tab.fragments.expanded, up, "it comes as a pill")
        XCTAssertTrue(tab.waitingPanels.isEmpty)
        let restored = try XCTUnwrap(tab.fragments.dock.panels.last)
        XCTAssertEqual(tab.fragments.pane(restored)?.bookmarks?.bookmarks.map(\.row), [0x20])
        tab.fragments.expand(restored, animated: false)
        XCTAssertGreaterThan(try XCTUnwrap(tab.fragments.panelView(restored)).frame.height, 400)
    }

    func testClosingTheTabDropsWhatIsStillWaiting() async throws {
        let module = try store(0x90, name: "CpuPei", withBytes: false)
        let (tab, _) = makeTab()
        tab.restorePanels([CatalogPanelState(module: module.hex,
                                             code: CodeScreenState(manifest: try manifest(module)))])
        await settle(tab)
        tab.tabIsClosing()
        try ContentStore(root: root).putObject(bytes(0x90))
        tab.openWaitingPanels()
        await settle(tab)
        XCTAssertTrue(tab.fragments.isEmpty)
        XCTAssertNil(tab.sessionPanels())
    }

    func testClosingTheTabWhileAPanelIsReadOpensNothing() async throws {
        let module = try store(0x90, name: "CpuPei")
        let (tab, _) = makeTab()
        tab.restorePanels([CatalogPanelState(module: module.hex,
                                             code: CodeScreenState(manifest: try manifest(module)))])
        let reading = tab.panelsReading
        tab.tabIsClosing()
        await reading?.value
        XCTAssertTrue(tab.fragments.isEmpty)
    }

    func testAModuleWhoseAnalysisIsGoneOpensAsBytesAndKeepsItsRecord() async throws {
        let module = try ContentStore(root: root).putObject(bytes(0x90))
        let state = CatalogPanelState(module: module.hex,
                                      code: CodeScreenState(manifest: try manifest(module, name: "CpuPei")))
        let (tab, _) = makeTab()
        tab.restorePanels([state])
        await settle(tab)
        let id = try XCTUnwrap(tab.fragments.dock.panels.first)
        XCTAssertNil(tab.fragments.codePane(id))
        XCTAssertEqual(tab.fragments.pane(id)?.status.fileName, "CpuPei")
        XCTAssertEqual(tab.sessionPanels(), [state])
    }

    /// A module opened by hand while its record waits is one panel, once.
    func testAModuleOpenedMeanwhileIsNotOpenedTwice() async throws {
        let module = try store(0x90, name: "CpuPei", withBytes: false)
        let (tab, _) = makeTab()
        tab.restorePanels([CatalogPanelState(module: module.hex,
                                             code: CodeScreenState(manifest: try manifest(module)))])
        await settle(tab)
        try ContentStore(root: root).putObject(bytes(0x90))
        _ = try await openPanel(module, in: tab)
        XCTAssertEqual(tab.sessionPanels()?.count, 1)
        tab.openWaitingPanels()
        await settle(tab)
        XCTAssertEqual(tab.fragments.count, 1)
        XCTAssertTrue(tab.waitingPanels.isEmpty)
    }

    private func manifest(_ module: SHA256Digest, name: String = "CpuPei") throws -> String {
        let manifest = AnalysisManifest(
            module: ModuleIdentity(sha256: module, size: 0x100, name: name, kind: "TE",
                                   language: "x86:LE:32:default", imageBase: "0x0"),
            recipe: AnalysisRecipe(id: "code-v2-ghidra-12.1.2", exporter: 2, ghidra: "12.1.2",
                                   script: "ExportCode.java"),
            artifact: AnalysisArtifact(sha256: SHA256Digest(data: Data("gone".utf8)), size: 4,
                                       mediaType: "application/json"),
            analyzedAt: "2026-10-25T15:00:00+00:00", stats: AnalysisStats())
        return String(decoding: try JSONEncoder().encode(manifest), as: UTF8.self)
    }

    // MARK: The agent (DK12)

    func testAnAgentSeesAndRaisesAPanelOfThisTab() async throws {
        let first = try store(0x90, name: "CpuPei"), second = try store(0x91, name: "PeiCore")
        let (tab, _) = makeTab()
        let a = try await openPanel(first, in: tab)
        let b = try await openPanel(second, in: tab)
        let desk = AgentDesk(controllers: { [tab] }, keyController: { tab })
        let host = AgentHostTools(desk: desk)
        guard case .array(let listed)? = host.documents()["documents"] else { return XCTFail("no documents") }
        XCTAssertEqual(listed.compactMap { $0["name"]?.stringValue }, ["CpuPei", "PeiCore"])
        XCTAssertEqual(listed.compactMap { $0["slot"]?.stringValue }, ["part", "part"])
        XCTAssertNil(listed.first?["part_of"])
        XCTAssertEqual(try host.focus()["name"]?.stringValue, "PeiCore")

        let place = try XCTUnwrap(desk.places().first)
        XCTAssertNotNil(place.controller?.codeScreen(for: place.pane), "open_code and code_query read its analysis")
        desk.bringForward(place)
        XCTAssertEqual(tab.fragments.expanded, a)
        XCTAssertNotEqual(a, b)
    }

    /// With no panel up the tab holds no document: the reader is in the dump
    /// behind it.
    func testTheTabWithNoPanelUpIsPassedOverForTheDump() throws {
        let (tab, _) = makeTab()
        let dump = MainViewController()
        let window = makeTestWindow(width: 900, height: 600)
        window.contentViewController = dump
        dump.windowModel.pane1.openBytes([UInt8](bytes(0x55)), named: "bios.bin")
        let desk = AgentDesk(controllers: { [tab, dump] }, keyController: { tab })
        XCTAssertEqual(desk.focused()?.pane.status.fileName, "bios.bin")
        XCTAssertEqual(desk.places().map(\.slot), ["A"])
    }

    /// Closed, the tab's controller stays and is no tab of the reader's: a
    /// file an agent opens then finds no tab to stand beside.
    func testTheClosedAnalysisServerTabIsNoTabToAnAgent() throws {
        let app = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        try offerTheServer()
        app.showAnalysisServerWindow(nil)
        let window = try XCTUnwrap(app.analysisServerWindowIfMade)
        let isListed = { app.tabsFrontmostFirst().contains { $0.viewIfLoaded?.window === window } }
        XCTAssertTrue(isListed())
        window.close()
        XCTAssertFalse(isListed())
    }

    /// A token for a server that never answers: the app offers the tab.
    private func offerTheServer() throws {
        NSToolbar.analysisLocation = location
        addTeardownBlock { @MainActor [location] in
            try? location?.removeToken()
            NSToolbar.analysisLocation = .shared
            for key in ["CodeAnalysisServer", "CodeAnalysisServerStore", "CodeAnalysisAgentTools",
                        "CodeAnalysisServerChoice", "CodeAnalysisByteRipperStore"] {
                AppDefaults.store.removeObject(forKey: key)
            }
        }
        try location.connect(server: "http://127.0.0.1:9", token: "secret")
    }

    /// Without a token neither the command nor the tab is there, and a tab
    /// that is open goes with the token.
    func testWithoutATokenThereIsNoAnalysisServerTab() throws {
        let app = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        let item = NSMenuItem(title: "", action: #selector(AppDelegate.showAnalysisServerWindow(_:)), keyEquivalent: "")
        item.target = app
        let menu = NSMenu()
        menu.addItem(item)
        let isUp = { app.analysisServerWindowIfMade?.isVisible == true }
        NSToolbar.analysisLocation = location
        menu.update()
        XCTAssertTrue(item.isHidden)
        XCTAssertFalse(item.isEnabled)
        app.showAnalysisServerWindow(nil)
        XCTAssertFalse(isUp())

        try offerTheServer()
        menu.update()
        XCTAssertFalse(item.isHidden, "a hidden command is asked again")
        XCTAssertTrue(item.isEnabled)
        app.showAnalysisServerWindow(nil)
        XCTAssertTrue(isUp())

        try location.removeToken()
        XCTAssertFalse(isUp())
        menu.update()
        XCTAssertTrue(item.isHidden)
        XCTAssertTrue(app.restoreAppTabs([AppTabState(kind: "analysisServer", position: 0, isSelected: false)], into: nil).isEmpty,
                      "a session's tab is passed over")
        XCTAssertFalse(isUp())
    }

    /// An edit in a panel is asked about before the tab goes with the token.
    func testTheTokensGoingAsksAboutAnEditedPanel() async throws {
        let app = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        let module = try store(0x90, name: "CpuPei")
        try offerTheServer()
        app.showAnalysisServerWindow(nil)
        let window = try XCTUnwrap(app.analysisServerWindowIfMade)
        let tab = try XCTUnwrap(window.contentViewController as? AnalysisServerViewController)
        let id = try await openPanel(module, in: tab)
        try XCTUnwrap(tab.fragments.pane(id)).applyToolWrites([(offset: 0, bytes: [0x01])], named: "Patch")
        var asked = 0
        AppModal.responder = { _ in asked += 1; return .alertThirdButtonReturn }
        defer { AppModal.responder = nil }
        try location.removeToken()
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(window.isVisible, "Cancel keeps the tab")
        XCTAssertEqual(tab.unsavedDocumentCount(keeping: { _ in false }), 1)

        try location.connect(server: "http://127.0.0.1:9", token: "secret")
        AppModal.responder = { _ in .alertSecondButtonReturn }
        try location.removeToken()
        XCTAssertFalse(window.isVisible, "Don't Save lets it go")
        XCTAssertTrue(tab.fragments.isEmpty)
    }
}
