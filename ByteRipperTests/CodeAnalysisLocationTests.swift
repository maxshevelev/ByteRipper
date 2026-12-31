import AgentKit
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
                                        tokenFile: directory.appendingPathComponent("Server/token"), byteRipperServer: nil)
        previousRoot = UEFIToolModule.codeAnalysisRoot
    }

    override func tearDown() async throws {
        try? location?.removeToken()
        for key in ["CodeAnalysisServer", "CodeAnalysisServerStore", "CodeAnalysisAgentTools",
                    "CodeAnalysisServerChoice", "CodeAnalysisByteRipperStore"] {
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

    /// What came back on a socket.
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        func append(_ data: Data) { lock.withLock { buffer.append(data) } }
        /// The whole lines: the last piece may still be on its way.
        var lines: [String] {
            lock.withLock { String(decoding: buffer, as: UTF8.self).components(separatedBy: "\n").dropLast().filter { !$0.isEmpty } }
        }
    }

    /// A server whose account is given another level, or disabled, in the middle.
    private final class Account: HTTPAuthorizer, @unchecked Sendable {
        private let lock = NSLock()
        private var given: HTTPPrincipal?
        func give(_ principal: HTTPPrincipal?) { lock.withLock { given = principal } }
        func principal(for request: HTTPRequest) throws -> HTTPPrincipal {
            guard let principal = lock.withLock({ given }) else { throw HTTPError(.unauthorized, "no such token") }
            return principal
        }
    }

    /// The tools an agent is given follow the account's level on the server, in a
    /// session that is open on the service's socket; the last word is kept without the token, and goes
    /// with it.
    func testTheAgentsToolsFollowTheAccountsLevel() async throws {
        let account = Account(), rights: Set<HTTPRight> = [.casRead, .casWrite, .ghidraUse]
        func level(analyse: Bool, rights: Set<HTTPRight>) -> HTTPPrincipal {
            HTTPPrincipal(id: "t", name: "mac", rights: rights, account: "ada", mayAnalyse: analyse)
        }
        account.give(level(analyse: true, rights: rights))
        let other = HTTPServer(configuration: .init(port: 0, authorizer: account), router: service.routes())
        defer { other.stop() }
        let url = "http://127.0.0.1:\(try await other.start())"
        let agent = AgentService(desk: AgentDesk(controllers: { [] }, keyController: { nil }),
                                 socketPath: "/tmp/br-\(UUID().uuidString.prefix(8)).sock", location: location)
        func lists(_ name: String) -> Bool { agent.server.tools.contains { $0.name == name } }
        agent.isEnabled = true
        defer { agent.isEnabled = false }
        let fd = try UnixSocket.connect(to: agent.socketPath)
        defer { close(fd) }
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let heard = Heard()
        Thread.detachNewThread { while let chunk = UnixSocket.readSome(fd) { heard.append(chunk) } }
        func say(_ line: String) { XCTAssertTrue(UnixSocket.writeAll(fd, Data((line + "\n").utf8))) }
        func told() -> Int { heard.lines.filter { $0.contains("notifications/tools/list_changed") }.count }
        /// What `tools/list` answers in the open session.
        func session(_ id: Int) async throws -> Set<String> {
            say(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/list"}"#)
            var names: Set<String>?
            try await wait("the list \(id)") {
                for line in heard.lines {
                    let reply = try JSONValue.parse(Data(line.utf8))
                    guard reply["id"] == .int(Int64(id)) else { continue }
                    names = Set(reply["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? [])
                }
                return names != nil
            }
            return names ?? []
        }
        say(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        say(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        let first = try await session(1)
        XCTAssertTrue(first.contains("code_query"))
        XCTAssertFalse(first.contains("ghidra_publish"))
        XCTAssertEqual(location.agentAccess, .local)
        XCTAssertTrue(lists("code_query") && lists("documents"))
        XCTAssertFalse(lists("ghidra_publish"))

        try location.connect(server: url, token: "secret-token")
        XCTAssertEqual(location.agentAccess, .unknown, "never told")
        XCTAssertFalse(lists("code_query"))
        try await wait("the word") { location.agentAccess == .told(.review) }
        XCTAssertTrue(lists("ghidra_publish"))
        try await wait("the session to be told twice") { told() >= 2 }
        let reviewing = try await session(2)
        XCTAssertTrue(reviewing.contains("ghidra_publish"))
        let every = Set(agent.server.tools.map(\.name))
        XCTAssertEqual(agent.catalogue.map(\.tool.name), agent.server.tools.map(\.name))
        let kept = try XCTUnwrap(AppDefaults.store.dictionary(forKey: "CodeAnalysisAgentTools") as? [String: String])
        XCTAssertEqual(kept["word"], "review")
        XCTAssertFalse(kept.values.contains { $0.contains("secret-token") })

        // Lowered: the feed's next answer says so.
        account.give(level(analyse: true, rights: [.casRead]))
        try served.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(1))
        await service.feed.rescan()
        // The wait that was open was asked at the higher level: the next one tells.
        try served.putAnalysis(module: module("b"), recipe: recipe, artifact: artifact(1))
        try await wait("the lower word") {
            Task { await service.feed.rescan() }
            return location.agentAccess != .told(.review)
                || (try? served.putAnalysis(module: module(UUID().uuidString), recipe: recipe, artifact: artifact(1))) == nil
        }
        XCTAssertEqual(location.agentAccess, .told(.reading))
        XCTAssertTrue(lists("code_query"))
        XCTAssertFalse(lists("ghidra_publish"))
        try await wait("the session to be told again") { told() >= 3 }
        let readingOnly = try await session(3)
        XCTAssertFalse(readingOnly.contains("ghidra_publish"))
        // With the app's own tools too, no text names one that is left out.
        let gone = every.subtracting(agent.server.tools.map(\.name))
        for tool in agent.server.tools {
            let words = (tool.description + " " + tool.inputSchema.jsonText)
                .split { !$0.isLetter && $0 != "_" }.map(String.init)
            XCTAssertEqual(words.filter { gone.contains($0) || $0 == "ghidra_" }, [], tool.name)
        }

        // The server away: the last word stands, for this token alone.
        other.stop()
        location.apply()
        XCTAssertEqual(location.agentAccess, .told(.reading))
        try location.connect(server: url, token: "another")
        XCTAssertEqual(location.agentAccess, .unknown)
        XCTAssertNil(AppDefaults.store.dictionary(forKey: "CodeAnalysisAgentTools"))

        // A server that does not know the token is not away.
        account.give(nil)
        let refusing = HTTPServer(configuration: .init(port: 0, authorizer: account), router: service.routes())
        defer { refusing.stop() }
        try location.connect(server: "http://127.0.0.1:\(try await refusing.start())", token: "another")
        try await wait("the refusal") { location.agentAccess == .told(.none) }
        XCTAssertFalse(lists("code_query"))
        try location.removeToken()
        XCTAssertEqual(location.agentAccess, .local)
        XCTAssertTrue(lists("code_query"))
    }

    func testOnAServerTheAppReadsTheMirrorAndFollowsTheServer() async throws {
        try served.putAnalysis(module: module("first"), recipe: recipe, artifact: artifact(1))
        var rootChanges = 0
        let observer = NotificationCenter.default.addObserver(
            forName: CodeAnalysisPaths.rootDidChange, object: nil, queue: .main) { _ in rootChanges += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        try location.connect(server: address, token: "secret")
        try await wait("the connection") { try location.state == .connected(store: try served.identity()) && !location.isCopyingList }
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

    /// The kept token is not sent to another address, neither by Connect nor
    /// after the address was changed behind the app's back; the tab asks for
    /// the other server's.
    func testTheTokenGoesToItsOwnServerAlone() async throws {
        final class Asked: HTTPAuthorizer, @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            var total: Int { lock.withLock { count } }
            func principal(for request: HTTPRequest) throws -> HTTPPrincipal {
                lock.withLock { count += 1 }
                throw HTTPError(.unauthorized, "no such token")
            }
        }
        let asked = Asked()
        let other = HTTPServer(configuration: .init(port: 0, authorizer: asked), router: service.routes())
        let elsewhere = "http://127.0.0.1:\(try await other.start())"
        defer { other.stop() }
        try location.connect(server: address, token: "secret")
        try await wait("the connection") { try location.state == .connected(store: try served.identity()) && !location.isCopyingList }

        let tab = CodeAnalysisSettingsViewController()
        tab.location = location
        tab.loadViewIfNeeded()
        XCTAssertTrue(tab.showsKeptToken)
        tab.typeAddressForTesting(elsewhere)
        XCTAssertFalse(tab.showsKeptToken)
        tab.typeTokenForTesting("the other's")
        tab.typeAddressForTesting(address + "/")
        XCTAssertTrue(tab.showsKeptToken)
        tab.connectForTesting()
        XCTAssertEqual(try location.readToken(), "secret", "what was typed for the other server is not kept for this one")
        tab.typeAddressForTesting(address)
        tab.connectForTesting()
        try await wait("the connection") { try location.state == .connected(store: try served.identity()) && !location.isCopyingList }

        XCTAssertThrowsError(try location.connect(server: elsewhere, token: ""))
        XCTAssertEqual(location.serverAddress, address, "a refusal changes nothing")
        XCTAssertEqual(location.state, .connected(store: try served.identity()))

        AppDefaults.store.set(elsewhere, forKey: "CodeAnalysisServer")
        location.apply()
        XCTAssertNil(location.server)
        guard case .refused = location.state else { return XCTFail("\(location.state)") }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(asked.total, 0)
        try location.connect(server: elsewhere, token: "its own")
        try await wait("the other server") { asked.total > 0 }
    }

    /// Neither Connect nor an address already in the settings sends the token
    /// over plain http to a public name, and what was kept stays.
    func testNoTokenGoesInTheClearToAPublicName() throws {
        try location.connect(server: address, token: "secret")
        for name in ["http://example.invalid:8780", "http://bserver.local"] {
            XCTAssertThrowsError(try location.connect(server: name, token: "another")) {
                guard case RemoteStore.Failure.unexpected(let words) = $0 else { return XCTFail("\($0)") }
                XCTAssertTrue(words.contains("https://"), words)
            }
            XCTAssertEqual(try location.readToken(), "secret")
            XCTAssertEqual(location.serverAddress, address)
        }
        try KeptServerToken(file: location.tokenFile).write("secret", for: XCTUnwrap(URL(string: "http://example.invalid")))
        AppDefaults.store.set("http://example.invalid", forKey: "CodeAnalysisServer")
        location.apply()
        XCTAssertNil(location.server)
        XCTAssertNil(location.remote)
        guard case .refused(let reason) = location.state else { return XCTFail("\(location.state)") }
        XCTAssertTrue(reason.contains("https://"), reason)
    }

    /// Connected as soon as the server has taken the token; its list is copied
    /// behind that, and the tab says so.
    func testTheConnectionDoesNotWaitForTheList() async throws {
        var told: [String] = []
        let watch = NotificationCenter.default.addObserver(forName: CodeAnalysisLocation.didChange, object: location, queue: nil) { [location] _ in
            MainActor.assumeIsolated {
                guard let location, case .connected = location.state else { return }
                told.append(CodeAnalysisSettingsViewController.statusText(of: location.state, copyingList: location.isCopyingList))
            }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        try location.connect(server: address, token: "secret")
        await wait("the list") { if case .connected = location.state { return !location.isCopyingList } else { return false } }
        XCTAssertEqual(told, [L("Connected. The list of analyses is being loaded…"),
                              L("Connected. Analyses are read from the server and follow it.")])
        try location.removeToken()
        XCTAssertFalse(location.isCopyingList)
    }

    /// The server's word alone decides whether a module's code is offered, and
    /// it goes with the connection it came on.
    func testWhetherModulesAreGivenIsTheServersWord() async throws {
        try location.connect(server: address, token: "secret")
        await wait("the connection") { if case .connected = location.state { return !location.isCopyingList } else { return false } }
        XCTAssertTrue(location.givesModules)

        let entrance = HTTPServer(configuration: .init(port: 0, token: "secret"), router: service.routes(outside: true))
        let port = try await entrance.start()
        defer { entrance.stop() }
        try location.connect(server: "http://127.0.0.1:\(port)", token: "secret")
        await wait("the entrance") { if case .connected = location.state { return !location.isCopyingList } else { return false } }
        XCTAssertFalse(location.givesModules)
        let tab = AnalysisServerViewController(location: location)
        tab.loadViewIfNeeded()
        XCTAssertFalse(tab.offersCode)
        XCTAssertFalse(tab.card.offersCode)

        var toldAsConnected = 0
        let watch = NotificationCenter.default.addObserver(forName: CodeAnalysisLocation.didChange, object: location, queue: nil) { [location] _ in
            MainActor.assumeIsolated { if case .connected = location?.state { toldAsConnected += 1 } }
        }
        try location.connect(server: address, token: "secret")
        NotificationCenter.default.removeObserver(watch)
        XCTAssertTrue(location.givesModules, "the last server's word is not this one's")
        XCTAssertEqual(toldAsConnected, 0, "not connected to this one yet")
        try location.removeToken()
    }

    // MARK: - The ByteRipper server and the person's own

    /// A location of a build that comes with a server, on the files and
    /// settings of `location`.
    private func withByteRipperServer(_ url: String) throws -> CodeAnalysisLocation {
        CodeAnalysisLocation(localRoot: location.localRoot, mirrorsRoot: location.mirrorsRoot,
                             tokenFile: location.tokenFile, byteRipperServer: try XCTUnwrap(URL(string: url)))
    }

    /// The address and the token an earlier build kept stay the server in use,
    /// connected and shown as the person's own.
    func testAnUpdateKeepsTheAddressAndTheToken() async throws {
        try location.connect(server: address, token: "secret")
        let updated = try withByteRipperServer("https://built-in.invalid")
        defer { updated.choose(.own); try? updated.removeToken() }
        XCTAssertEqual(updated.choice, .own)
        XCTAssertEqual(updated.server?.url.absoluteString, address)
        updated.apply()
        try await wait("the connection") { try updated.state == .connected(store: try served.identity()) && !updated.isCopyingList }
        let tab = CodeAnalysisSettingsViewController()
        tab.location = updated
        tab.loadViewIfNeeded()
        XCTAssertTrue(tab.showsChoice && tab.showsAddress && tab.showsKeptToken)
        XCTAssertFalse(tab.showsGetToken || tab.canConnect)
    }

    /// A new installation has the ByteRipper server chosen and asks it nothing
    /// without a token. Its address is in no text of the tab, connected or out
    /// of reach.
    func testANewInstallationHasTheByteRipperServerAndDoesNotShowItsAddress() async throws {
        let new = try withByteRipperServer(address)
        defer { try? new.removeToken() }
        new.apply()
        XCTAssertEqual(new.choice, .byteRipper)
        XCTAssertNil(new.server)
        XCTAssertEqual(new.state, .local)
        let tab = CodeAnalysisSettingsViewController()
        tab.location = new
        tab.loadViewIfNeeded()
        XCTAssertTrue(tab.showsChoice && tab.showsGetToken)
        XCTAssertFalse(tab.showsAddress || tab.canConnect)
        tab.typeTokenForTesting("secret")
        XCTAssertTrue(tab.canConnect)
        tab.connectForTesting()
        try await wait("the connection") { try new.state == .connected(store: try served.identity()) && !new.isCopyingList }
        XCTAssertFalse(new.serverName.contains("127.0.0.1"))
        XCTAssertTrue(tab.showsKeptToken)
        XCTAssertFalse(tab.showsGetToken || tab.canConnect)
        server.stop()
        new.apply()
        await wait("the failure") { if case .unreachable = new.state { return true } else { return false } }
        guard case .unreachable(let reason) = new.state else { return XCTFail("\(new.state)") }
        XCTAssertFalse(reason.contains("127.0.0.1"), reason)
        tab.refresh()
        XCTAssertFalse(Self.labels(in: tab.view).contains { $0.stringValue.contains("127.0.0.1") })
        XCTAssertTrue(tab.canConnect, "a server out of reach can be tried at once")
    }

    /// Each server keeps its token: going to the other and back asks for none,
    /// and neither server is sent the other's, typed or kept.
    func testEachServerKeepsItsOwnToken() async throws {
        try location.connect(server: address, token: "secret")
        let both = try withByteRipperServer("http://127.0.0.1:1")
        defer { for each in [CodeAnalysisLocation.Choice.byteRipper, .own] { both.choose(each); try? both.removeToken() } }
        let tab = CodeAnalysisSettingsViewController()
        tab.location = both
        tab.loadViewIfNeeded()
        tab.typeTokenForTesting("typed for the person's own")
        tab.chooseForTesting(.byteRipper)
        XCTAssertEqual(both.choice, .byteRipper)
        XCTAssertNil(both.server, "the own server's token is not this one's")
        XCTAssertFalse(tab.canConnect, "nor what was typed for it")
        try both.connectToByteRipper(token: "the built-in's")
        XCTAssertEqual(both.server?.token, "the built-in's")
        tab.chooseForTesting(.own)
        XCTAssertEqual(both.server?.url.absoluteString, address)
        XCTAssertEqual(both.server?.token, "secret")
        try await wait("the connection") { try both.state == .connected(store: try served.identity()) && !both.isCopyingList }
        tab.chooseForTesting(.byteRipper)
        XCTAssertEqual(both.server?.token, "the built-in's")
        try both.removeToken()
        XCTAssertNil(both.server)
        both.choose(.own)
        XCTAssertEqual(both.server?.token, "secret", "removing one server's token leaves the other's")
    }

    /// The ByteRipper server's token without its address is sent nowhere, and
    /// not taken for the address this build has.
    func testAByteRipperTokenWithoutItsAddressIsNotUsed() throws {
        let new = try withByteRipperServer("http://127.0.0.1:1")
        defer { try? new.removeToken() }
        try new.connectToByteRipper(token: "secret")
        XCTAssertNotNil(new.server)
        try FileManager.default.removeItem(at: KeptServerToken(file: new.byteRipperTokenFile).addressFile)
        new.apply()
        XCTAssertNil(new.server)
        XCTAssertFalse(new.hasByteRipperToken)
    }

    /// The mirror of one server is not shown as the other's before that has
    /// answered.
    func testTheOtherServersCopyIsNotShown() async throws {
        try location.connect(server: address, token: "secret")
        try await wait("the connection") { try location.state == .connected(store: try served.identity()) && !location.isCopyingList }
        let both = try withByteRipperServer("http://127.0.0.1:1")
        defer { try? both.removeToken() }
        both.choose(.byteRipper)
        XCTAssertEqual(UEFIToolModule.codeAnalysisRoot, both.localRoot)
        both.choose(.own)
        XCTAssertNotEqual(UEFIToolModule.codeAnalysisRoot, both.localRoot)
        // Nor where it has a token and has never answered.
        try both.connectToByteRipper(token: "the built-in's")
        XCTAssertEqual(UEFIToolModule.codeAnalysisRoot, both.localRoot)
        both.choose(.own)
        XCTAssertNotEqual(UEFIToolModule.codeAnalysisRoot, both.localRoot)
        both.choose(.byteRipper)
        XCTAssertNotNil(both.server)
        XCTAssertEqual(UEFIToolModule.codeAnalysisRoot, both.localRoot)
    }

    /// A build without a server of its own is as it was.
    func testWithoutAByteRipperServerThereIsNoChoice() {
        let tab = CodeAnalysisSettingsViewController()
        tab.location = location
        tab.loadViewIfNeeded()
        XCTAssertFalse(tab.showsChoice || tab.showsGetToken)
        XCTAssertTrue(tab.showsAddress)
        location.choose(.byteRipper)
        XCTAssertEqual(location.choice, .own)
    }

    /// A token an earlier build kept, without an address: the app goes on.
    func testAnEarlierBuildsTokenStaysConnected() async throws {
        try location.connect(server: address, token: "secret")
        try FileManager.default.removeItem(at: KeptServerToken(file: location.tokenFile).addressFile)
        location.apply()
        try await wait("the connection") { try location.state == .connected(store: try served.identity()) && !location.isCopyingList }
        XCTAssertTrue(location.hasToken(for: address))
    }

    /// A token the server refuses is not a server out of reach: the line says
    /// the token is refused, and the analyses already read stay readable
    /// (`Design/SERVER_HEADLESS_PLAN.md` decision 4).
    func testAWrongTokenSaysSoAndKeepsTrying() async throws {
        try location.connect(server: address, token: "wrong")
        await wait("the refusal") { if case .refused = location.state { return true } else { return false } }
        XCTAssertEqual(location.state, .refused(reason: L("The server does not accept the token.")))
        XCTAssertEqual(UEFIToolModule.codeAnalysisRoot, location.localRoot, "nothing has been copied from this server")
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
        await wait("the connection") { if case .connected = location.state { return !location.isCopyingList } else { return false } }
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
        await wait("the connection") { if case .connected = location.state { return !location.isCopyingList } else { return false } }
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
        XCTAssertTrue(texts.contains("/mcp__byteripper__review"), "\(texts)")
        defer { AppDefaults.store.removeObject(forKey: CodeAnalysisSettingsViewController.reviewClientKey) }
        settings.chooseReviewClientForTesting(.codex)
        let codex = Self.labels(in: settings.reviewAgents).map(\.stringValue)
        XCTAssertTrue(codex.contains { $0.contains(AgentClientConfiguration.Client.roleURI) }, "\(codex)")
        XCTAssertFalse(codex.contains { $0.hasPrefix("/") }, "Codex makes no commands of prompts: \(codex)")
        XCTAssertNotNil(kit.resource(uri: AgentClientConfiguration.Client.roleURI, mac: "Bench"),
                        "the message names what the app serves")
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
        await wait("the connection") { if case .connected = location.state { return !location.isCopyingList } else { return false } }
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
        defer { AppDefaults.store.removeObject(forKey: CodeAnalysisSettingsViewController.reviewClientKey) }
        settings.chooseReviewClientForTesting(.codex)
        settings.view.layoutSubtreeIfNeeded()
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

    /// Every client offered says what to type, and those whose agents cannot
    /// read the rules are not offered.
    func testTheReviewIsStartedInEachClientsOwnWay() {
        typealias Client = AgentClientConfiguration.Client
        XCTAssertEqual(Client.claudeCode.reviewStart, .command("/mcp__byteripper__review"))
        XCTAssertEqual(Client.gemini.reviewStart, .command("/review"))
        XCTAssertEqual(Client.openCode.reviewStart, .command("/byteripper:review"))
        XCTAssertEqual(CodeAnalysisSettingsViewController.reviewClients,
                       [.claudeCode, .codex, .deepSeek, .gemini, .openCode, .other])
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
        await wait("the connection") { if case .connected = location.state { return !location.isCopyingList } else { return false } }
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
        await wait("the connection") { if case .connected = location.state { return !location.isCopyingList } else { return false } }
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
        await wait("connecting again") { if case .connected = location.state { return !location.isCopyingList } else { return false } }
        XCTAssertEqual(cloud.symbolName, "icloud")
    }

    /// What a server is told to refuse, counted down.
    private final class Refusals: @unchecked Sendable {
        private let lock = NSLock()
        private var left = 0
        func set(_ count: Int) { lock.withLock { left = count } }
        func take() -> Bool { lock.withLock { left > 0 ? { left -= 1; return true }() : false } }
        var isSpent: Bool { lock.withLock { left == 0 } }
    }

    /// A poll of the feed that fails while the heartbeat is heard is asked
    /// again: the server is not called lost, and what changed still arrives.
    func testAPollThatFailsInPassingIsNoLostServer() async throws {
        service.heartbeatInterval = 0.1
        server.stop()
        let refusals = Refusals()
        server = HTTPServer(configuration: .init(port: 0, authorizer: StaticAuthorizer(token: "secret"), screen: { request in
            request.path.hasSuffix("/changes") && refusals.take() ? HTTPError(.unavailable, "busy") : nil
        }), router: service.routes())
        address = "http://127.0.0.1:\(try await server.start())"
        refusals.set(1)
        var states: [CodeAnalysisLocation.State] = []
        let token = NotificationCenter.default.addObserver(forName: CodeAnalysisLocation.didChange, object: location, queue: nil) { _ in
            MainActor.assumeIsolated { states.append(self.location.state) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        try location.connect(server: address, token: "secret")
        await wait("the refused poll") { refusals.isSpent }
        // Published while no poll is under way: the repeated one brings it.
        try served.putAnalysis(module: module("later"), recipe: recipe, artifact: artifact(3))
        let mirror = try ContentStore(root: StoreMirror.root(of: try served.identity(), in: directory.appendingPathComponent("mirrors")), create: false)
        await service.feed.rescan()
        try await wait("the module in the mirror") { try mirror.analysis(module: module("later").sha256) != nil }
        guard case .connected = location.state else { return XCTFail("\(location.state)") }
        XCTAssertFalse(states.contains { if case .unreachable = $0 { return true } else { return false } }, "\(states)")
    }

    /// While the server is away for a moment, the tab keeps its tree with what
    /// is open and chosen, and the state line says what is wrong; once it is
    /// back, the catalogue is read again in place. A refused token takes the
    /// tree away.
    func testTheTreeStaysWhileTheServerIsAway() async throws {
        let tab = AnalysisServerViewController(location: location)
        tab.clientForTesting = CatalogClient(call: { _ in
            Data(#"{"catalogue_version":\#(CatalogBook.currentSchema),"next":null,"unknown":{"complete":0,"mechanical":0,"partial":0},"boards":[{"id":"b","board":"NM-D711","title":"NM-D711","model":null,"devices":[],"firmware":[{"id":"fw9","profile":"uefi","version":"H1CN56WW","chip":null,"devices":[],"counts":{"complete":0,"mechanical":0,"partial":1}}]}]}"#.utf8)
        })
        let window = makeTestWindow(width: 900, height: 500)
        window.contentViewController = tab
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try location.connect(server: address, token: "secret")
        await wait("the tree") { tab.outline.numberOfRows > 0 && !tab.outline.isHiddenOrHasHiddenAncestor }
        tab.outline.expandItem(tab.roots.first)
        tab.outline.selectRowIndexes([1], byExtendingSelection: false)
        XCTAssertEqual(tab.outline.numberOfRows, 2)

        location.networkChanged(satisfied: false)
        guard case .unreachable = location.state else { return XCTFail("\(location.state)") }
        XCTAssertFalse(tab.outline.isHiddenOrHasHiddenAncestor, "the tree stays")
        XCTAssertEqual(tab.outline.numberOfRows, 2)
        XCTAssertEqual(tab.outline.selectedRow, 1)
        let before = tab.roots.first
        location.networkChanged(satisfied: true)
        await wait("the catalogue read again") { tab.roots.first !== before }
        XCTAssertFalse(tab.outline.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(tab.outline.numberOfRows, 2, "the branch is still open")
        XCTAssertEqual(tab.outline.selectedRow, 1)

        try location.connect(server: address, token: "wrong")
        await wait("the refusal") { if case .refused = location.state { return true } else { return false } }
        XCTAssertTrue(tab.outline.isHiddenOrHasHiddenAncestor, "a refused token shows no tree")
    }

    /// The cloud is a button: a press opens the Analysis Server tab.
    func testTheCloudOpensTheAnalysisServerTab() throws {
        NSToolbar.analysisLocation = location
        defer { NSToolbar.analysisLocation = .shared }
        try location.connect(server: address, token: "secret")
        let cloud = CodeServerIndicator(location: location)
        XCTAssertEqual(cloud.accessibilityRole(), .button)
        func server() -> NSWindow? {
            NSApp.windows.first { $0.windowController is AnalysisServerWindowController && $0.isVisible }
        }
        server()?.close()
        XCTAssertTrue(cloud.accessibilityPerformPress())
        try XCTUnwrap(server()).close()
    }

    /// The Mac's own network going is known at once, and its return reconnects.
    func testTheMacsNetworkGoingIsALostConnection() async throws {
        let cloud = CodeServerIndicator(location: location)
        try location.connect(server: address, token: "secret")
        await wait("the connection") { if case .connected = location.state { return !location.isCopyingList } else { return false } }
        location.networkChanged(satisfied: false)
        XCTAssertEqual(cloud.symbolName, "xmark.icloud.fill")
        XCTAssertEqual(cloud.contentTintColor, SemanticColors.bad)
        location.networkChanged(satisfied: true)
        await wait("connecting again") { if case .connected = location.state { return !location.isCopyingList } else { return false } }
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
