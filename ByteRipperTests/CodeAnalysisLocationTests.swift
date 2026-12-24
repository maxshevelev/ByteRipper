import AppPalette
import CASService
import CodeAnalysis
import CodeView
import GhidraHost
import HTTPService
import Localization
import ToolModuleKit
import UEFIToolUI
import XCTest
@testable import ByteRipper

/// The app reading its code analyses from a served store: the setting points
/// the store root at a mirror, the mirror follows the server, a project's
/// bundle goes to the server, and switching back reads this Mac again.
@MainActor
final class CodeAnalysisLocationTests: XCTestCase {
    /// A revision changed the description when it holds another one than the
    /// revision before it; the first revision with one changed it.
    func testARevisionChangedTheDescriptionWhenItHoldsAnotherOne() {
        let module = SHA256Digest(data: Data("module".utf8))
        let first = SHA256Digest(data: Data("first".utf8))
        let second = SHA256Digest(data: Data("second".utf8))
        func revision(_ rev: Int, _ description: SHA256Digest?) -> ReviewRevision {
            ReviewRevision(rev: rev, review: SHA256Digest(data: Data("review \(rev)".utf8)),
                           description: description, recordedAt: "2026-11-0\(rev)T00:00:00Z")
        }
        let history = ReviewHistory(module: module, revisions: [
            revision(3, second), revision(1, nil), revision(2, first), revision(4, second), revision(5, nil),
        ])
        XCTAssertEqual(CodeAnalysisStore.descriptionChanges(history),
                       [1: false, 2: true, 3: true, 4: false, 5: true])
    }

    /// The picker names whose agent published a revision; one without a
    /// publisher is shown by its `by`, as before.
    func testAPickedRevisionSaysWhoPublishedIt() {
        func said(_ by: String?, _ publisher: RevisionPublisher?) -> String? {
            CodeAnalysisStore.publisher(of: ReviewRevision(
                rev: 7, review: SHA256Digest(data: Data("review".utf8)), recordedAt: "2026-12-24T00:00:00Z",
                by: by, publisher: publisher))
        }
        XCTAssertEqual(said("agent", .agent(of: "maxim", token: "t")), L("agent of %1$@", "maxim"))
        XCTAssertEqual(said("person", .agent(of: "maxim", token: "t")), "maxim")
        XCTAssertEqual(said("agent", .agent(of: nil, token: "studio")), L("token %1$@", "studio"))
        XCTAssertEqual(said("republish run by ops", .republish), L("the server"))
        XCTAssertEqual(said("agent", nil), "agent")
        XCTAssertNil(said("", nil))
        XCTAssertNil(said(nil, nil))
    }

    private var directory: URL!
    private var served: ContentStore!
    private var service: CASService!
    private var server: HTTPServer!
    private var address = ""
    private var location: CodeAnalysisLocation!
    private var previousRoot: URL?

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodeAnalysisLocationTests-\(UUID().uuidString)", isDirectory: true)
        served = try ContentStore(root: directory.appendingPathComponent("served"))
        service = try CASService(store: served)
        server = HTTPServer(configuration: .init(port: 0, token: "secret"), router: service.routes())
        address = "http://127.0.0.1:\(try await server.start())"
        location = CodeAnalysisLocation(localRoot: directory.appendingPathComponent("local"),
                                        mirrorsRoot: directory.appendingPathComponent("mirrors"),
                                        tokenFile: directory.appendingPathComponent("Server/token"))
        previousRoot = UEFIToolModule.codeAnalysisRoot
    }

    override func tearDown() async throws {
        try? location?.removeToken()
        for key in ["CodeAnalysisServer", "CodeAnalysisServerStore"] {
            AppDefaults.store.removeObject(forKey: key)
        }
        UEFIToolModule.codeAnalysisRoot = previousRoot
        server?.stop()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func artifact(_ functions: Int) -> Data {
        let functions = (0..<functions).map { index in
            ["entry": String(format: "0x%X", index), "name": "FUN_\(index)",
             "instructions": [["address": String(format: "0x%X", index), "text": "RET"]]] as [String: Any]
        }
        let document: [String: Any] = ["script_version": 4, "ghidra": "12.1.2", "functions": functions,
                                       "strings": [], "post_codes": [], "status_code_calls": []]
        return try! JSONSerialization.data(withJSONObject: document, options: .sortedKeys)
    }

    private func module(_ label: String) -> ModuleIdentity {
        let data = Data(label.utf8)
        return ModuleIdentity(sha256: SHA256Digest(data: data), size: data.count, name: label, kind: "TE",
                              language: "x86:LE:32:default", imageBase: "0x0")
    }

    private let recipe = AnalysisRecipe(id: "code-v4-ghidra-12.1.2", exporter: 4, ghidra: "12.1.2",
                                        script: "ExportCode.java")

    /// Waits on the main actor, so the location's own tasks run meanwhile.
    private func wait(_ what: String, timeout: TimeInterval = 10,
                      until condition: () throws -> Bool) async rethrows {
        let deadline = Date().addingTimeInterval(timeout)
        while try !condition() {
            if Date() > deadline { XCTFail("timed out waiting for \(what)"); return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    func testOnAServerTheAppReadsTheMirrorAndFollowsTheServer() async throws {
        try served.putAnalysis(module: module("first"), recipe: recipe, artifact: artifact(1))
        var rootChanges = 0
        let observer = NotificationCenter.default.addObserver(
            forName: CodeAnalysisPaths.rootDidChange, object: nil, queue: .main) { _ in rootChanges += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        try location.connect(server: address, token: "secret")
        try await wait("the connection") { location.state == .connected(store: try served.identity()) }
        let mirrorRoot = StoreMirror.root(of: try served.identity(), in: directory.appendingPathComponent("mirrors"))
        XCTAssertEqual(UEFIToolModule.codeAnalysisRoot, mirrorRoot)
        XCTAssertGreaterThan(rootChanges, 0)
        XCTAssertEqual(try location.readToken(), "secret")

        // What any reader opens by the root fetches the objects it lacks.
        let store = try ContentStore(root: mirrorRoot, create: false)
        let first = try XCTUnwrap(store.analysis(module: module("first").sha256))
        let code = try await Task.detached { try ContentStore(root: mirrorRoot, create: false).artifact(for: first) }.value
        XCTAssertEqual(code.functions.count, 1)

        // A module stored on the server later reaches the mirror by itself.
        // Written straight into the served directory, as byteripper-cas on the
        // server would; the server's FSEvents stream would find it, and the
        // test, which runs none, asks the feed to look.
        try served.putAnalysis(module: module("second"), recipe: recipe, artifact: artifact(2))
        await service.feed.rescan()
        try await wait("the second module") { try store.analysis(module: module("second").sha256) != nil }

        try location.removeToken()
        XCTAssertEqual(location.state, .local)
        XCTAssertFalse(location.hasToken)
        XCTAssertNil(location.server)
        XCTAssertEqual(location.serverAddress, address, "the address stays, to connect again")
        let copy = StoreMirror.root(of: try served.identity(), in: directory.appendingPathComponent("mirrors"))
        XCTAssertEqual(UEFIToolModule.codeAnalysisRoot, copy, "what was read stays readable")
        let copied = try ContentStore(root: copy, create: false)
        XCTAssertNotNil(copied.partSource, "a copy makes nothing of its own")
    }

    /// The mirror is a mirror from the moment the choice is applied, the
    /// server not yet asked or off: a panel restored at launch must not take
    /// it for a store of this Mac's own and make an index in it.
    func testTheMirrorIsAMirrorBeforeTheServerIsConnected() throws {
        let storeID = try served.identity()
        AppDefaults.store.set(storeID, forKey: "CodeAnalysisServerStore")
        try location.connect(server: "http://127.0.0.1:1", token: "secret")
        XCTAssertEqual(location.state, .connecting)
        let root = StoreMirror.root(of: storeID, in: directory.appendingPathComponent("mirrors"))
        XCTAssertEqual(UEFIToolModule.codeAnalysisRoot, root)
        let store = try ContentStore(root: root, create: false)
        XCTAssertNotNil(store.partSource)
        XCTAssertNotNil(store.objectSource)
    }

    /// A token the server refuses is not a server out of reach: the line says
    /// the token is refused, and the analyses already read stay readable
    /// (`Design/SERVER_HEADLESS_PLAN.md` decision 4).
    func testAWrongTokenSaysSoAndKeepsTryingWithoutTheLocalStore() async throws {
        try location.connect(server: address, token: "wrong")
        await wait("the refusal") { if case .refused = location.state { return true } else { return false } }
        XCTAssertEqual(location.state, .refused(reason: L("The server does not accept the token.")))
        XCTAssertNotEqual(UEFIToolModule.codeAnalysisRoot, directory.appendingPathComponent("local"))
        XCTAssertThrowsError(try location.connect(server: "not an address", token: nil))
    }

    /// No token, no connection: a Mac that never had a server reads its own
    /// store, and Connect asks for the token instead of trying without one.
    func testWithoutATokenNoServerIsAsked() async throws {
        location.apply()
        XCTAssertEqual(location.state, .local)
        XCTAssertEqual(UEFIToolModule.codeAnalysisRoot, directory.appendingPathComponent("local"))
        XCTAssertThrowsError(try location.connect(server: address, token: ""))
        XCTAssertEqual(location.state, .local)

        try location.connect(server: address, token: "secret")
        await wait("the connection") { if case .connected = location.state { return true } else { return false } }
        try location.connect(server: address, token: "")
        XCTAssertEqual(location.server?.token, "secret", "the kept token is used")
    }

    /// The tab shows that a token is kept, never its text, and the field again
    /// once it is removed.
    func testTheTabShowsTheKeptTokenAndRemovesIt() throws {
        let settings = CodeAnalysisSettingsViewController()
        settings.location = location
        let window = NSWindow(contentViewController: settings)
        defer { window.close() }
        settings.refresh()
        XCTAssertFalse(settings.showsKeptToken)
        try location.connect(server: address, token: "secret")
        settings.refresh()
        XCTAssertTrue(settings.showsKeptToken)
        XCTAssertFalse(Self.labels(in: settings.view).contains { $0.stringValue.contains("secret") })
        settings.removeToken()
        XCTAssertFalse(settings.showsKeptToken)
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.tokenFile.path))
    }

    /// The line under the fields wraps: an unreachable server's line carries
    /// the system's words and the address, longer than the tab is wide.
    func testTheStatusLineWrapsRatherThanCuttingOff() async throws {
        try location.connect(server: "http://127.0.0.1:1", token: "secret")
        await wait("the failure") { if case .unreachable = location.state { return true } else { return false } }
        let settings = CodeAnalysisSettingsViewController()
        settings.location = location
        let window = NSWindow(contentViewController: settings)
        defer { window.close() }
        settings.refresh()
        settings.view.layoutSubtreeIfNeeded()
        let label = try XCTUnwrap(Self.labels(in: settings.view).first {
            $0.stringValue.hasPrefix(L("The server cannot be reached; what this Mac has read is shown. %1$@", ""))
        })
        let needed = label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.frame.width,
                                                            height: .greatestFiniteMagnitude)).height
        XCTAssertGreaterThan(needed, label.font!.pointSize * 2, "the line is longer than the tab: \(label.stringValue)")
        XCTAssertGreaterThanOrEqual(label.frame.height + 1, needed, "the label is as tall as its lines")
    }

    /// The two display switches start on, write the setting the tree's badge
    /// and the Code panel read, and say so to the panels on screen.
    func testTheDisplaySwitchesWriteTheSettingsThePanelsRead() {
        defer {
            ToolPanelFont.defaults.removeObject(forKey: CodeReadinessDisplay.showsReadinessKey)
            CodePaneView.defaults.removeObject(forKey: CodeRevisionSeen.tracksNewMarksKey)
        }
        let settings = CodeAnalysisSettingsViewController()
        settings.location = location
        let window = NSWindow(contentViewController: settings)
        defer { window.close() }
        settings.refresh()
        XCTAssertTrue(settings.showsReadinessShown)
        XCTAssertTrue(settings.tracksNewMarksShown)

        var readinessTold = 0, marksTold = 0
        let readiness = CodeReadinessDisplay.observe { readinessTold += 1 }
        let marks = CodeRevisionSeen.observeTracking { marksTold += 1 }
        defer {
            NotificationCenter.default.removeObserver(readiness)
            NotificationCenter.default.removeObserver(marks)
        }
        settings.toggleReadinessForTesting()
        settings.toggleNewMarksForTesting()
        XCTAssertFalse(CodeReadinessDisplay.showsReadiness)
        XCTAssertFalse(CodeRevisionSeen.tracksNewMarks)
        XCTAssertEqual(AppDefaults.store.object(forKey: CodeReadinessDisplay.showsReadinessKey) as? Bool, false,
                       "kept where the app keeps its settings")
        XCTAssertEqual(readinessTold, 1)
        XCTAssertEqual(marksTold, 1)

        settings.toggleReadinessForTesting()
        settings.toggleNewMarksForTesting()
        XCTAssertTrue(CodeReadinessDisplay.showsReadiness)
        XCTAssertTrue(CodeRevisionSeen.tracksNewMarks)
    }

    /// The commands that start a review show while the server is
    /// connected and gives this token its kit, and only then: a token the
    /// kit is refused to, and the analyses on this Mac, show none.
    func testTheReviewAgentsShowWhenTheServerGivesTheirRoles() async throws {
        try location.connect(server: address, token: "secret")
        await wait("the connection") { if case .connected = location.state { return true } else { return false } }
        let kit = ReviewKit(texts: ["review-roles/roles/review.md": "Review · {{mac}}",
                                    "ghidra-review/SKILL.md": "# Rules"])
        let manifest = try JSONEncoder().encode(kit.manifest)
        func cache(refused: Bool) -> ReviewKitCache {
            ReviewKitCache(folder: directory.appendingPathComponent("kit-\(refused)"), source: {
                ReviewKitCache.Source(manifest: {
                    if refused { throw GhidraHostError(.refused, "The token lacks the ghidra.use right.", status: 403) }
                    return manifest
                }, file: { Data((kit.texts[$0] ?? "").utf8) })
            })
        }
        let settings = CodeAnalysisSettingsViewController()
        settings.location = location
        let window = NSWindow(contentViewController: settings)
        defer { window.close() }

        settings.reviewKit = cache(refused: false)
        await wait("the commands") { !settings.reviewAgents.isHidden }
        if !settings.reviewAgentsExpanded { settings.toggleReviewAgentsForTesting() }
        let texts = Self.labels(in: settings.reviewAgents).map(\.stringValue)
        XCTAssertTrue(texts.contains(CodeAnalysisSettingsViewController.startCommand), "\(texts)")
        XCTAssertTrue(texts.contains(CodeAnalysisSettingsViewController.reviewCommand), "\(texts)")
        XCTAssertFalse(texts.contains { $0.hasPrefix("claude \"/") },
                       "a prompt is typed in the session, never given to claude at the start: \(texts)")
        settings.view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(settings.reviewAgents.frame.height, 60, "the block is laid out, not collapsed")
        if let path = ProcessInfo.processInfo.environment["BR_SNAPSHOT_DIR"] {
            let view = settings.view
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: path).appendingPathComponent("code-analysis-settings.png"))
            }
        }

        settings.reviewKit = cache(refused: true)
        await wait("the commands hidden") { settings.reviewAgents.isHidden }

        settings.reviewKit = cache(refused: false)
        await wait("the commands again") { !settings.reviewAgents.isHidden }
        try location.removeToken()
        settings.refresh()
        XCTAssertTrue(settings.reviewAgents.isHidden, "no review with the analyses on this Mac")
    }

    /// The tab fits a laptop's screen in its fullest state — a connected
    /// server that gives the review kit, with the commands unfolded — and
    /// the commands start folded, open with a click and stay as left.
    func testTheTabFitsTheScreenWithTheReviewAgentsUnfolded() async throws {
        let key = CodeAnalysisSettingsViewController.reviewAgentsExpandedKey
        AppDefaults.store.removeObject(forKey: key)
        defer { AppDefaults.store.removeObject(forKey: key) }
        try location.connect(server: address, token: "secret")
        await wait("the connection") { if case .connected = location.state { return true } else { return false } }
        let kit = ReviewKit(texts: ["review-roles/roles/review.md": "Review · {{mac}}",
                                    "ghidra-review/SKILL.md": "# Rules"])
        let manifest = try JSONEncoder().encode(kit.manifest)
        let settings = CodeAnalysisSettingsViewController()
        settings.location = location
        let window = NSWindow(contentViewController: settings)
        defer { window.close() }
        settings.reviewKit = ReviewKitCache(folder: directory.appendingPathComponent("kit-fit"), source: {
            ReviewKitCache.Source(manifest: { manifest }, file: { Data((kit.texts[$0] ?? "").utf8) })
        })
        await wait("the block") { !settings.reviewAgents.isHidden }
        XCTAssertFalse(settings.reviewAgentsExpanded, "the commands start folded")
        let folded = settings.view.fittingSize.height

        settings.toggleReviewAgentsForTesting()
        XCTAssertTrue(settings.reviewAgentsExpanded)
        XCTAssertEqual(AppDefaults.store.object(forKey: key) as? Bool, true, "the choice is kept")
        let full = settings.view.fittingSize.height
        XCTAssertGreaterThan(full, folded + 60, "unfolded, the commands take room")
        XCTAssertLessThanOrEqual(full, 560, "the fullest tab fits a laptop's screen: \(full)")
        if let path = ProcessInfo.processInfo.environment["BR_MEASURE_FILE"] {
            try? "folded \(folded) full \(full)".write(toFile: path, atomically: true, encoding: .utf8)
        }

        let again = CodeAnalysisSettingsViewController()
        _ = again.view
        XCTAssertTrue(again.reviewAgentsExpanded, "a new tab opens as the last one was left")
        settings.toggleReviewAgentsForTesting()
        XCTAssertFalse(settings.reviewAgentsExpanded)
    }

    func testWhenTheReviewAgentsShow() {
        typealias Settings = CodeAnalysisSettingsViewController
        XCTAssertTrue(Settings.showsReviewAgents(state: .connected(store: "s"), kitFetched: true, hasRole: true))
        XCTAssertFalse(Settings.showsReviewAgents(state: .connected(store: "s"), kitFetched: false, hasRole: true),
                       "a kept copy is not a right the token has now")
        XCTAssertFalse(Settings.showsReviewAgents(state: .connected(store: "s"), kitFetched: true, hasRole: false),
                       "an older server's kit has no such role")
        XCTAssertFalse(Settings.showsReviewAgents(state: .connected(store: "s"), kitFetched: nil, hasRole: false))
        XCTAssertFalse(Settings.showsReviewAgents(state: .unreachable(reason: "x"), kitFetched: true, hasRole: true))
        XCTAssertFalse(Settings.showsReviewAgents(state: .local, kitFetched: true, hasRole: true))
    }

    private static func labels(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? [] + labels(in: $0) }
    }

    /// A 403 names the rights the token lacks, in the tab's words and in the
    /// send button's line.
    func testTheCloudFollowsTheServer() async throws {
        let cloud = CodeServerIndicator(location: location)
        XCTAssertTrue(cloud.isHidden, "on this Mac there is no server to speak of")

        try location.connect(server: address, token: "secret")
        XCTAssertTrue(cloud.isPulsing, "connecting")
        XCTAssertEqual(cloud.symbolName, "icloud")
        await wait("the connection") { if case .connected = location.state { return true } else { return false } }
        XCTAssertFalse(cloud.isHidden)
        XCTAssertEqual(cloud.symbolName, "icloud")
        XCTAssertNotNil(cloud.image)
        XCTAssertEqual(cloud.contentTintColor, SemanticColors.quiet)
        XCTAssertEqual(cloud.toolTip, L("The analysis server is available: %1$@", address))
        XCTAssertFalse(cloud.isPulsing)

        server.stop()
        await wait("the loss", timeout: 40) {
            if case .unreachable = location.state { return true } else { return false }
        }
        XCTAssertEqual(cloud.symbolName, "xmark.icloud.fill")
        XCTAssertNotNil(cloud.image, "a symbol the system has: a name it lacks draws nothing")
        XCTAssertEqual(cloud.contentTintColor, SemanticColors.bad)
        guard case .unreachable(let reason) = location.state else { return XCTFail("the state changed") }
        XCTAssertEqual(cloud.toolTip, L("The analysis server is not available. %1$@", reason))
        XCTAssertEqual(cloud.accessibilityLabel(), cloud.toolTip)

        try location.removeToken()
        XCTAssertTrue(cloud.isHidden)
    }

    /// The cloud stands in the toolbar between the help book and the Agent
    /// button while the analyses are kept on a server, whichever of the two
    /// came first, and goes with the server: on a dump's window and on the
    /// Annotations window.
    func testTheCloudStandsBetweenHelpAndTheAgentButton() throws {
        NSToolbar.analysisLocation = location
        NotesWindowController.discardForTesting()
        defer {
            NotesWindowController.discardForTesting()
            NSToolbar.analysisLocation = .shared
        }
        let notes = NotesWindowController.instance
        let toolbar = try XCTUnwrap(notes.window?.toolbar)
        func right() -> [NSToolbarItem.Identifier] {
            Array(toolbar.items.map(\.itemIdentifier).drop { $0 != .help })
        }
        notes.syncAgentItem(enabled: true, connected: false)
        XCTAssertEqual(right(), [.help, .space, .agentWindow], "on this Mac there is no server to speak of")
        try location.connect(server: address, token: "secret")
        XCTAssertEqual(right(), [.help, .space, .analysisServer, .space, .agentWindow])
        notes.syncAgentItem(enabled: false)
        XCTAssertEqual(right(), [.help, .space, .analysisServer])
        notes.syncAgentItem(enabled: true, connected: false)
        XCTAssertEqual(right(), [.help, .space, .analysisServer, .space, .agentWindow])
        let cloud = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == .analysisServer }?.view as? CodeServerIndicator)
        XCTAssertFalse(cloud.isHidden)
        try location.removeToken()
        XCTAssertEqual(right(), [.help, .space, .agentWindow])

        let main = MainWindowController()
        main.showWindow(nil)
        defer { main.close() }
        let bar = try XCTUnwrap(main.window?.toolbar)
        func clouds() -> Int { bar.items.filter { $0.itemIdentifier == .analysisServer }.count }
        _ = pumpUntil(2) { !bar.items.contains { $0.itemIdentifier == .diffNavigation } }
        XCTAssertEqual(clouds(), 0)
        try location.connect(server: address, token: "secret")
        XCTAssertTrue(pumpUntil(2) { clouds() == 1 })
        let ids = bar.items.map(\.itemIdentifier)
        let help = try XCTUnwrap(ids.firstIndex(of: .help))
        XCTAssertEqual(Array(ids[help...].prefix(5)), [.help, .space, .analysisServer, .space, .paneLayout])
        main.window?.setFrame(NSRect(x: 100, y: 100, width: MainViewController.launchContentWidth(), height: 600),
                              display: true)
        main.window?.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(bar.items.filter { !$0.isVisible }.map(\.itemIdentifier.rawValue), [],
                       "every item is on screen at the width the window opens at")
        try location.removeToken()
        XCTAssertTrue(pumpUntil(2) { clouds() == 0 })
    }

    /// A heartbeat that stops: a doubt first, then a lost connection, and the
    /// feed connecting again brings the cloud back.
    func testALateHeartbeatIsADoubtThenALostConnection() async throws {
        service.heartbeatInterval = 0.1
        server.stop()
        server = HTTPServer(configuration: .init(port: 0, token: "secret"), router: service.routes())
        address = "http://127.0.0.1:\(try await server.start())"
        let cloud = CodeServerIndicator(location: location)
        try location.connect(server: address, token: "secret")
        await wait("the connection") { if case .connected = location.state { return true } else { return false } }
        // A beat has been heard: nothing says so but what silence then means.
        await wait("the doubt") {
            location.checkHeartbeat(at: Date().addingTimeInterval(HeartbeatWatch.doubtfulAfter + 1))
            return location.isServerDoubtful
        }
        XCTAssertEqual(cloud.symbolName, "exclamationmark.icloud")
        XCTAssertEqual(cloud.contentTintColor, SemanticColors.caution)
        XCTAssertNotNil(cloud.image)
        XCTAssertEqual(cloud.toolTip, L("The analysis server's heartbeat is late: %1$@", address))
        XCTAssertEqual(cloud.symbolConfiguration, NSImage.SymbolConfiguration(pointSize: CodeServerIndicator.pointSize, weight: .bold))

        await wait("the next beat") { !location.isServerDoubtful }
        XCTAssertEqual(cloud.symbolName, "icloud")
        XCTAssertEqual(cloud.symbolConfiguration, NSImage.SymbolConfiguration(pointSize: CodeServerIndicator.pointSize, weight: .regular))

        location.checkHeartbeat(at: Date().addingTimeInterval(HeartbeatWatch.lostAfter + 1))
        XCTAssertEqual(cloud.symbolName, "xmark.icloud.fill", "the server is up, and the heartbeat says otherwise")
        XCTAssertEqual(location.state, .unreachable(reason: L("The server's heartbeat has stopped.")))
        await wait("connecting again") { if case .connected = location.state { return true } else { return false } }
        XCTAssertEqual(cloud.symbolName, "icloud")
    }

    /// The cloud is a button: a press opens Settings on the Code Analysis
    /// tab, where the server is chosen.
    func testTheCloudOpensTheCodeAnalysisSettings() throws {
        let cloud = CodeServerIndicator(location: location)
        XCTAssertEqual(cloud.accessibilityRole(), .button)
        func settings() -> NSWindow? {
            NSApp.windows.first { $0.windowController is SettingsWindowController && $0.isVisible }
        }
        settings()?.close()
        XCTAssertTrue(cloud.accessibilityPerformPress())
        let window = try XCTUnwrap(settings())
        defer { window.close() }
        XCTAssertEqual(window.toolbar?.selectedItemIdentifier, NSToolbarItem.Identifier("CodeAnalysis"))
    }

    /// The Mac's own network going is known at once, and its return reconnects.
    func testTheMacsNetworkGoingIsALostConnection() async throws {
        let cloud = CodeServerIndicator(location: location)
        try location.connect(server: address, token: "secret")
        await wait("the connection") { if case .connected = location.state { return true } else { return false } }
        location.networkChanged(satisfied: false)
        XCTAssertEqual(cloud.symbolName, "xmark.icloud.fill")
        XCTAssertEqual(cloud.contentTintColor, SemanticColors.bad)
        location.networkChanged(satisfied: true)
        await wait("connecting again") { if case .connected = location.state { return true } else { return false } }
        XCTAssertEqual(cloud.symbolName, "icloud")
    }

    /// A server from before the heartbeat: the cloud is brown while it stays
    /// connected, and says why. It is not called lost for that.
    func testAServerWithNoHeartbeatKeepsTheCloudBrown() async throws {
        server.stop()
        server = HTTPServer(configuration: .init(port: 0, authorizer: StaticAuthorizer(token: "secret"), screen: { request in
            request.path.hasSuffix("/heartbeat") ? HTTPError(.notFound, "no such route") : nil
        }), router: service.routes())
        address = "http://127.0.0.1:\(try await server.start())"
        let cloud = CodeServerIndicator(location: location)
        try location.connect(server: address, token: "secret")
        await wait("the doubt") {
            if case .connected = location.state { return location.isServerDoubtful } else { return false }
        }
        XCTAssertEqual(cloud.symbolName, "exclamationmark.icloud")
        XCTAssertEqual(cloud.contentTintColor, SemanticColors.caution)
        XCTAssertEqual(cloud.toolTip,
                       L("This analysis server sends no heartbeat, so a lost connection shows late: %1$@", address))
        location.checkHeartbeat(at: Date().addingTimeInterval(HeartbeatWatch.lostAfter * 10))
        XCTAssertEqual(cloud.symbolName, "exclamationmark.icloud")
    }

    func testWhatSilenceMeans() {
        var watch = HeartbeatWatch()
        let now = Date()
        XCTAssertEqual(watch.verdict(at: now.addingTimeInterval(1000)), .alive, "nothing is connected yet")
        watch.connected(at: now)
        XCTAssertEqual(watch.verdict(at: now.addingTimeInterval(HeartbeatWatch.doubtfulAfter)), .doubtful,
                       "no beat since connecting")
        watch.beat(at: now)
        XCTAssertEqual(watch.verdict(at: now.addingTimeInterval(HeartbeatWatch.interval)), .alive)
        XCTAssertEqual(watch.verdict(at: now.addingTimeInterval(HeartbeatWatch.doubtfulAfter)), .doubtful)
        XCTAssertEqual(watch.verdict(at: now.addingTimeInterval(HeartbeatWatch.lostAfter)), .lost)
        watch.serverHasNoHeartbeat()
        XCTAssertEqual(watch.verdict(at: now), .doubtful)
        XCTAssertEqual(watch.verdict(at: now.addingTimeInterval(1000)), .doubtful)
        watch.beat(at: now)
        XCTAssertEqual(watch.verdict(at: now), .alive, "the server was updated")
    }

    /// A connection that failed answered nothing, and says nothing in the bar;
    /// the rest is told alike wherever the analyses are kept.
    func testWhatTheDumpBarSaysOfCodeThatDidNotCome() {
        let gone = RemoteStore.Failure.unreachable("gone")
        let refused = RemoteStore.Failure.refused(status: 500, message: "no", rights: [])
        let absent = RemoteStore.Failure.refused(status: 404, message: "", rights: [])
        let corrupt = CodeAnalysisError.objectCorrupt("ab"), missing = CodeAnalysisError.objectMissing("ab")
        func revision(_ error: Error, onServer: Bool = true) -> String? {
            CodeAnalysisLocation.revisionProblem(54, error, onServer: onServer)
        }
        XCTAssertNil(revision(gone))
        XCTAssertEqual(revision(corrupt), L("The code of revision r%1$@ on the server is damaged.", "54"))
        XCTAssertEqual(revision(absent), L("The server does not hold the code of revision r%1$@.", "54"))
        XCTAssertEqual(revision(missing), L("The server does not hold the code of revision r%1$@.", "54"))
        XCTAssertEqual(revision(refused), L("The server refused the code of revision r%1$@: %2$@", "54", "no"))
        XCTAssertEqual(revision(corrupt, onServer: false),
                       L("The code of revision r%1$@ in the analysis store on this Mac is damaged.", "54"))
        XCTAssertEqual(revision(missing, onServer: false),
                       L("The analysis store on this Mac does not hold the code of revision r%1$@.", "54"))

        func analysis(_ error: Error, onServer: Bool = true) -> String? {
            CodeAnalysisLocation.analysisProblem(error, onServer: onServer)
        }
        XCTAssertNil(analysis(gone))
        XCTAssertEqual(analysis(corrupt), L("The code of this analysis on the server is damaged."))
        XCTAssertEqual(analysis(absent), L("The server does not hold the code of this analysis."))
        XCTAssertEqual(analysis(refused), L("The server refused the code of this analysis: %1$@", "no"))
        XCTAssertEqual(analysis(corrupt, onServer: false),
                       L("The code of this analysis in the analysis store on this Mac is damaged."))
        XCTAssertEqual(analysis(missing, onServer: false),
                       L("The analysis store on this Mac does not hold the code of this analysis."))
    }

    func testAWrongTokenStrikesTheCloudThrough() async throws {
        let cloud = CodeServerIndicator(location: location)
        try location.connect(server: address, token: "wrong")
        await wait("the refusal") { if case .refused = location.state { return true } else { return false } }
        XCTAssertEqual(cloud.symbolName, "xmark.icloud.fill")
        XCTAssertNotNil(cloud.image, "a symbol the system has: a name it lacks draws nothing")
        XCTAssertEqual(cloud.contentTintColor, SemanticColors.bad)
    }

    func testAMissingRightIsNamed() {
        let refusal = RemoteStore.Failure.refused(status: 403, message: "this token has no cas.write right",
                                                  rights: ["cas.write"])
        XCTAssertEqual(CodeAnalysisLocation.describe(refusal), L("The token lacks the %1$@ right.", "cas.write"))
        XCTAssertEqual(CodeAnalysisLocation.state(for: refusal),
                       .refused(reason: L("The token lacks the %1$@ right.", "cas.write")))
        XCTAssertEqual(CodeAnalysisLocation.describe(RemoteStore.Failure.refused(
            status: 403, message: "this token has none of the rights cas.write, ghidra.use",
            rights: ["cas.write", "ghidra.use"])),
            L("The token lacks the rights %1$@.", "cas.write, ghidra.use"))
        XCTAssertEqual(CodeAnalysisLocation.describe(RemoteStore.Failure.refused(
            status: 401, message: "a bearer token is required", rights: [])),
            L("The server does not accept the token."))
        XCTAssertEqual(CodeAnalysisLocation.state(for: RemoteStore.Failure.unreachable("nothing listens")),
                       .unreachable(reason: CodeAnalysisLocation.describe(RemoteStore.Failure.unreachable("nothing listens"))))
    }
}
