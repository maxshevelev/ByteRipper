import CodeAnalysis
import DumpHost
import Foundation
import GhidraHost
import HTTPService
import ServerAuth
import XCTest
@testable import ByteRipperServer
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ServerCommandTests: XCTestCase {
    /// The route reads the reasons for the entries a publish moves from the
    /// body: all a publish carries for the registry.
    func testAPublishRouteReadsTheEntryReasons() throws {
        func request(_ query: [String: String], _ body: [String: Any]?) throws -> HTTPRequest {
            var request = HTTPRequest(method: "POST", path: "/x", query: query, headers: [:],
                                      body: try body.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data())
            request.parameters = [:]
            return request
        }
        let reasons = ["a": "why a"]
        XCTAssertEqual(GhidraRoutes.entryReasons(try request([:], nil)), [:])
        XCTAssertEqual(GhidraRoutes.entryReasons(try request([:], ["entry_reasons": reasons])), reasons)
    }

    /// A home no configuration file is in, so the defaults are the defaults.
    private func emptyHome() -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("byteripper-home-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    /// The line parsed as on a Mac with no configuration file.
    private func parse(_ arguments: [String]) throws -> ServerCommand {
        try ServerCommand.parse(arguments, home: emptyHome())
    }

    func testTheDefaultsServeTheStoreOnLoopback() throws {
        guard case .serve(let configuration) = try parse([]) else { return XCTFail() }
        XCTAssertEqual(configuration.roles, [.cas, .ghidra])
        XCTAssertEqual(configuration.host, "127.0.0.1")
        XCTAssertEqual(configuration.port, 8765)
        XCTAssertEqual(configuration.store, ServerPaths.store, "the server's own store, not the app's")
        XCTAssertNotEqual(configuration.store, CodeAnalysisPaths.defaultRoot)
        XCTAssertEqual(configuration.projects, ServerPaths.projects)
        XCTAssertNotEqual(configuration.projects, GhidraHost.defaultProjectsRoot)
        XCTAssertEqual(configuration.tokensFile, ServerPaths.defaultTokensFile)
    }

    /// Packing reads the store and the projects the server is set up with, and
    /// writes only when told to.
    func testPackingProjectsTakesTheServersFoldersAndAppliesOnlyWhenTold() throws {
        guard case .packProjects(let listed, let listOnly) = try parse(["pack-projects"]) else { return XCTFail() }
        XCTAssertFalse(listOnly)
        XCTAssertEqual(listed.store, ServerPaths.store)
        guard case .packProjects(let named, let apply) = try parse(["pack-projects", "--apply", "--store", "/tmp/s",
                                                                    "--projects", "/tmp/p"]) else { return XCTFail() }
        XCTAssertTrue(apply)
        XCTAssertEqual(named.store.path, "/tmp/s")
        XCTAssertEqual(named.projects.path, "/tmp/p")
        XCTAssertThrowsError(try parse(["pack-projects", "--listen", "127.0.0.1:1"]))
    }

    func testAnAddressAStoreAndATokensFile() throws {
        let parsed = try parse(["serve", "--cas", "--listen", "100.64.1.2:9000",
                                              "--store", "/tmp/s", "--tokens", "/tmp/t.json"])
        guard case .serve(let configuration) = parsed else { return XCTFail() }
        XCTAssertEqual(configuration.host, "100.64.1.2")
        XCTAssertEqual(configuration.port, 9000)
        XCTAssertEqual(configuration.store.path, "/tmp/s")
        XCTAssertEqual(configuration.tokensFile.path, "/tmp/t.json")
        guard case .serve(let ipv6) = try parse(["--listen", "[::1]:8765"]) else { return XCTFail() }
        XCTAssertEqual(ipv6.host, "::1")
        guard case .serve(let both) = try parse(["--listen", "127.0.0.1:8765",
                                                               "--listen", "admins-imac:8765"]) else { return XCTFail() }
        XCTAssertEqual(both.listens, [.init(host: "127.0.0.1", port: 8765), .init(host: "admins-imac", port: 8765)])

        guard case .serve(let named) = try parse(["--server-name", "studio.local",
                                                                "--server-name", "studio.tail.ts.net"]) else { return XCTFail() }
        XCTAssertEqual(named.serverNames, ["studio.local", "studio.tail.ts.net"], "the console's names, repeatable")
    }

    /// The store is always served (`Design/SERVER_HEADLESS_PLAN.md` decision
    /// 17): `--ghidra` alone is every role, and `--cas` alone turns Ghidra off.
    func testTheStoreIsServedWhateverTheRolesNamed() throws {
        guard case .serve(let ghidra) = try parse(["--ghidra"]) else { return XCTFail() }
        XCTAssertEqual(ghidra.roles, [.cas, .ghidra])
        guard case .serve(let cas) = try parse(["--cas"]) else { return XCTFail() }
        XCTAssertEqual(cas.roles, [.cas])
    }

    func testWhatIsRefused() {
        XCTAssertThrowsError(try parse(["--idle", "-1"]))
        XCTAssertThrowsError(try parse(["--listen", "nowhere"]))
        XCTAssertThrowsError(try parse(["--store"]))
        XCTAssertThrowsError(try parse(["--bogus"]))
        XCTAssertThrowsError(try parse(["--cas-url", "http://100.64.0.7:8765"]),
                             "--cas-url is gone: the store is this server's own")
        XCTAssertThrowsError(try parse(["frobnicate"]))
    }

    func testTheTokenCommands() throws {
        XCTAssertEqual(try parse(["token", "add", "--name", "admin", "--rights", "admin"]),
                       .token(.add(name: "admin", rights: [.admin], file: ServerPaths.defaultTokensFile)))
        XCTAssertEqual(try parse(["token", "list", "--tokens", "/tmp/t.json"]),
                       .token(.list(file: URL(fileURLWithPath: "/tmp/t.json"))))
        XCTAssertEqual(try parse(["token", "revoke", "laptop"]),
                       .token(.revoke(id: "laptop", file: ServerPaths.defaultTokensFile)))
        XCTAssertThrowsError(try parse(["token", "add"]))
    }

    /// `~/.byteripper-server.json` fills what the line does not say; a flag
    /// still wins, and `--no-config` reads none.
    func testTheConfigurationFileFillsWhatTheFlagsDoNot() throws {
        let home = emptyHome()
        let support = home.appendingPathComponent("var/support", isDirectory: true)
        try """
        {
          "support": "\(support.path)",
          "store": "\(home.path)/store",
          "idle": 60,
          "maxOpenBytes": "64 MiB",
          "listen": ["127.0.0.1:18765"]
        }
        """.write(to: ServerConfiguration.defaultFile(in: home), atomically: true, encoding: .utf8)

        guard case .serve(let configuration) = try ServerCommand.parse([], home: home) else { return XCTFail() }
        XCTAssertEqual(configuration.support?.path, support.path)
        XCTAssertEqual(configuration.tokensFile, support.appendingPathComponent("tokens.json"))
        XCTAssertEqual(configuration.mcpSocket, support.appendingPathComponent("mcp.sock"))
        XCTAssertEqual(configuration.documentsFile, support.appendingPathComponent("documents.json"))
        XCTAssertEqual(configuration.uploads.path, support.appendingPathComponent("Uploads").path)
        XCTAssertEqual(configuration.store, home.appendingPathComponent("store"))
        XCTAssertEqual(configuration.idle, 60)
        XCTAssertEqual(configuration.limits.openBytes, UInt64(64 << 20))
        XCTAssertEqual(configuration.port, 18765)

        // The token commands keep the file's tokens, and a flag beats the file.
        XCTAssertEqual(try ServerCommand.parse(["token", "list"], home: home),
                       .token(.list(file: support.appendingPathComponent("tokens.json"))))
        guard case .serve(let overridden) = try ServerCommand.parse(["--store", "/tmp/other",
                                                                     "--support", "/tmp/sup"],
                                                                    home: home) else { return XCTFail() }
        XCTAssertEqual(overridden.store.path, "/tmp/other")
        XCTAssertEqual(overridden.tokensFile.path, "/tmp/sup/tokens.json")

        guard case .serve(let none) = try ServerCommand.parse(["--no-config"], home: home) else { return XCTFail() }
        XCTAssertNil(none.support)
        XCTAssertEqual(none.tokensFile, ServerPaths.defaultTokensFile)
    }

    func testAConfigurationFileTheServerDoesNotKnowIsRefused() throws {
        let home = emptyHome()
        let file = ServerConfiguration.defaultFile(in: home)
        try #"{"stroe": "/tmp/s"}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ServerCommand.parse([], home: home)) { error in
            XCTAssertTrue("\(error)".contains("stroe"), "the key is named: \(error)")
            XCTAssertTrue("\(error)".contains("did you mean \"store\""), "and the one meant: \(error)")
        }
        try #"{"idle": "soon"}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ServerCommand.parse([], home: home)) { error in
            XCTAssertTrue("\(error)".contains("idle"), "the key is named: \(error)")
        }
        try "not json".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ServerCommand.parse([], home: home))
        try #"{"support": "/tmp/s"}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ServerCommand.parse(["--config", home.path + "/nothing.json"], home: home),
                             "a named file that is not there is refused")
    }

    /// A file that does not parse says where the parser stopped, and a file
    /// that parses to something else says what it is.
    func testABrokenConfigurationFileSaysWhere() throws {
        let home = emptyHome()
        let file = ServerConfiguration.defaultFile(in: home)
        try "{\n  \"store\": /tmp/x\n}\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ServerCommand.parse([], home: home)) { error in
            let text = "\(error)"
            XCTAssertTrue(text.contains(file.path), "the file is named: \(text)")
            // "line 2" on macOS, "character 13" on Linux.
            XCTAssertTrue(text.range(of: "(line|character) [0-9]+", options: [.regularExpression, .caseInsensitive]) != nil, "the parser's place is kept: \(text)")
        }
        try #"[1, 2]"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ServerCommand.parse([], home: home)) { error in
            XCTAssertTrue("\(error)".contains("a list"), "what it is instead: \(error)")
        }
    }

    /// A `listen` list in the file is kept and a flag adds to it; without the
    /// file, the flags are the whole list.
    func testAFlagListenAddsToTheFilesList() throws {
        let home = emptyHome()
        try #"{"listen": ["100.64.1.2:9000"]}"#
            .write(to: ServerConfiguration.defaultFile(in: home), atomically: true, encoding: .utf8)
        guard case .serve(let both) = try ServerCommand.parse(["--listen", "127.0.0.1:18765"],
                                                              home: home) else { return XCTFail() }
        XCTAssertEqual(both.listens, [.init(host: "100.64.1.2", port: 9000),
                                      .init(host: "127.0.0.1", port: 18765)])
        guard case .serve(let alone) = try ServerCommand.parse(["--listen", "127.0.0.1:18765"],
                                                              home: emptyHome()) else { return XCTFail() }
        XCTAssertEqual(alone.listens, [.init(host: "127.0.0.1", port: 18765)])
        guard case .serve(let repeated) = try ServerCommand.parse(
            ["--listen", "127.0.0.1:18765", "--listen", "127.0.0.1:18765"], home: emptyHome()) else { return XCTFail() }
        XCTAssertEqual(repeated.listens.count, 1, "one address is bound once")
    }

    /// `serverName` is the flag's own spelling and takes a string or a list;
    /// `serverNames` is still read, and a misspelt key suggests the one meant.
    func testTheNamesTheConsoleAnswersUnder() throws {
        let home = emptyHome()
        let file = ServerConfiguration.defaultFile(in: home)
        try #"{"serverName": "admins-imac"}"#.write(to: file, atomically: true, encoding: .utf8)
        guard case .serve(let one) = try ServerCommand.parse([], home: home) else { return XCTFail() }
        XCTAssertEqual(one.serverNames, ["admins-imac"])
        try #"{"serverNames": ["a.local", "b.local"]}"#.write(to: file, atomically: true, encoding: .utf8)
        guard case .serve(let list) = try ServerCommand.parse([], home: home) else { return XCTFail() }
        XCTAssertEqual(list.serverNames, ["a.local", "b.local"])
        try #"{"serverName": ["a.local"]}"#.write(to: file, atomically: true, encoding: .utf8)
        guard case .serve(let listed) = try ServerCommand.parse([], home: home) else { return XCTFail() }
        XCTAssertEqual(listed.serverNames, ["a.local"], "the flag's key takes a list too")
    }

    /// A `tokens` or `mcpSocket` in the file survives the launchers'
    /// `--support`; `--tokens` on the line still wins over both.
    func testAFileTokenOutlivesASupportOnTheLine() throws {
        let home = emptyHome()
        let file = ServerConfiguration.defaultFile(in: home)
        try #"{"tokens": "/tmp/shared/tokens.json"}"#.write(to: file, atomically: true, encoding: .utf8)
        guard case .serve(let kept) = try ServerCommand.parse(["--support", "/tmp/sup"],
                                                              home: home) else { return XCTFail() }
        XCTAssertEqual(kept.tokensFile.path, "/tmp/shared/tokens.json")
        XCTAssertEqual(kept.clientTokenFile.path, "/tmp/shared/token",
                       "the client token is checked beside the tokens it is checked against")
        XCTAssertEqual(kept.mcpSocket.path, "/tmp/sup/mcp.sock", "the socket still follows the folder")
        guard case .serve(let line) = try ServerCommand.parse(["--support", "/tmp/sup",
                                                              "--tokens", "/tmp/line.json"],
                                                             home: home) else { return XCTFail() }
        XCTAssertEqual(line.tokensFile.path, "/tmp/line.json")

        try #"{"mcpSocket": "/tmp/there.sock"}"#.write(to: file, atomically: true, encoding: .utf8)
        guard case .serve(let socket) = try ServerCommand.parse(["--support", "/tmp/sup"],
                                                               home: home) else { return XCTFail() }
        XCTAssertEqual(socket.mcpSocket.path, "/tmp/there.sock")
        XCTAssertEqual(socket.tokensFile.path, "/tmp/sup/tokens.json", "the tokens follow the folder")
    }

    /// A relative path in the file is read from the file's folder, a count is
    /// a whole number, and a repeated listen is bound once.
    func testTheFilesPathsNumbersAndLists() throws {
        let home = emptyHome()
        let file = ServerConfiguration.defaultFile(in: home)
        try #"{"store": "store", "listen": ["127.0.0.1:9000", "127.0.0.1:9000"]}"#
            .write(to: file, atomically: true, encoding: .utf8)
        guard case .serve(let relative) = try ServerCommand.parse([], home: home) else { return XCTFail() }
        XCTAssertEqual(relative.store.path, home.appendingPathComponent("store").standardizedFileURL.path)
        XCTAssertEqual(relative.listens, [.init(host: "127.0.0.1", port: 9000)], "one address is bound once")

        for broken in [#"{"idle": true}"#, #"{"idle": -5}"#, #"{"idle": 1.5}"#, #"{"maxDocuments": 0}"#] {
            try broken.write(to: file, atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try ServerCommand.parse([], home: home), broken)
        }
    }

    /// A setting that named folders of dumps is refused with what to do: a
    /// dump is uploaded in the console.
    func testTheMCPIsOpenedToTheNetworkOnlyByName() throws {
        let home = emptyHome()
        guard case .serve(let plain) = try ServerCommand.parse(["--no-config"], home: home) else { return XCTFail() }
        XCTAssertFalse(plain.remoteMCP)
        guard case .serve(let flagged) = try ServerCommand.parse(["--no-config", "--remote-mcp"], home: home) else {
            return XCTFail()
        }
        XCTAssertTrue(flagged.remoteMCP)
        let file = ServerConfiguration.defaultFile(in: home)
        try #"{"remoteMCP": true}"#.write(to: file, atomically: true, encoding: .utf8)
        guard case .serve(let configured) = try ServerCommand.parse([], home: home) else { return XCTFail() }
        XCTAssertTrue(configured.remoteMCP)
        try #"{"remoteMCP": "yes"}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ServerCommand.parse([], home: home))
    }

    func testFoldersOfDumpsAreNoSetting() throws {
        let home = emptyHome()
        try #"{"dumpRoots": ["dumps"]}"#.write(to: ServerConfiguration.defaultFile(in: home),
                                              atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ServerCommand.parse([], home: home)) { error in
            XCTAssertTrue("\(error)".contains("uploaded in the console"), "\(error)")
        }
        XCTAssertThrowsError(try ServerCommand.parse(["--no-config", "--dump-roots", "/x"], home: home)) { error in
            XCTAssertTrue("\(error)".contains("uploaded in the console"), "\(error)")
        }
    }

    /// `--support` reaches the token and relay verbs too, which take their
    /// file and socket from it.
    func testSupportReachesEveryVerb() throws {
        let home = emptyHome()
        let support = home.appendingPathComponent("sup", isDirectory: true)
        XCTAssertEqual(try ServerCommand.parse(["token", "list", "--support", support.path], home: home),
                       .token(.list(file: support.appendingPathComponent("tokens.json"))))
        guard case .relay(let path) = try ServerCommand.parse(["relay", "--support", support.path],
                                                              home: home) else { return XCTFail() }
        XCTAssertEqual(path, support.appendingPathComponent("mcp.sock").path)
    }

    /// The token and relay verbs take `--config` too, and it is not refused.
    func testTheOtherVerbsTakeTheConfigurationFile() throws {
        let home = emptyHome()
        let support = home.appendingPathComponent("support", isDirectory: true)
        try #"{"support": "\#(support.path)"}"#.write(to: ServerConfiguration.defaultFile(in: home),
                                                     atomically: true, encoding: .utf8)
        XCTAssertEqual(try ServerCommand.parse(["token", "list"], home: home),
                       .token(.list(file: support.appendingPathComponent("tokens.json"))))
        guard case .relay(let path) = try ServerCommand.parse(["relay"], home: home) else { return XCTFail() }
        XCTAssertEqual(path, support.appendingPathComponent("mcp.sock").path)
    }
}

@MainActor
final class ServerTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ServerTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testTheServerServesItsStoreBehindItsToken() async throws {
        let tokens = try TokenStore.open(at: directory.appendingPathComponent("tokens.json"))
        // The console's admin token is what lets the server start at all.
        try tokens.add(name: "admin", rights: TokenPreset.admin.rights)
        let (_, secret) = try tokens.add(name: "app", rights: TokenPreset.app.rights)
        var configuration = ServerConfiguration()
        configuration.roles = [.cas]
        configuration.port = 0
        configuration.store = directory.appendingPathComponent("store")
        configuration.tokensFile = directory.appendingPathComponent("tokens.json")
        configuration.uploads = directory.appendingPathComponent("Uploads")
        configuration.documentsFile = directory.appendingPathComponent("documents.json")
        // `sun_path` holds 104 bytes: a socket in /tmp, not under the test folder.
        configuration.mcpSocket = URL(fileURLWithPath: "/tmp/br-\(UUID().uuidString.prefix(8)).sock")
        configuration.clientTokenFile = directory.appendingPathComponent("token")
        // What the public entrance wrote while it was open.
        let addresses = tokens.database.url.deletingLastPathComponent().appendingPathComponent("public-entrance/2020-01-01.log")
        try FileManager.default.createDirectory(at: addresses.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("192.0.2.7".utf8).write(to: addresses)
        let lines = Lines()
        let server = Server(configuration: configuration, log: { lines.add($0) })
        let port = try await server.start()
        defer { server.stop() }
        for _ in 0..<100 where FileManager.default.fileExists(atPath: addresses.path) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: addresses.path), "addresses run out with the entrance closed as well")

        let remote = RemoteStore(base: URL(string: "http://127.0.0.1:\(port)")!, token: secret)
        let hello = try await remote.hello()
        XCTAssertEqual(hello.store, try ContentStore(root: configuration.store).identity())
        XCTAssertTrue(lines.all.contains { $0.contains("GET /cas/v1/hello 200") }, "\(lines.all)")
        do {
            _ = try await RemoteStore(base: remote.base, token: "wrong").hello()
            XCTFail("answered a wrong token")
        } catch RemoteStore.Failure.refused(let status, _, _) {
            XCTAssertEqual(status, 401)
        }
    }

    /// A store of an earlier form is not served, and stays as it was
    /// (`Design/TOOL_CONTRACTS.md` §7.7, S6).
    func testAServerDoesNotStartOnAStoreOfAnEarlierForm() async throws {
        let tokens = try TokenStore.open(at: directory.appendingPathComponent("tokens.json"))
        try tokens.add(name: "admin", rights: TokenPreset.admin.rights)
        var configuration = ServerConfiguration()
        configuration.roles = [.cas]
        configuration.port = 0
        configuration.store = directory.appendingPathComponent("store")
        configuration.tokensFile = directory.appendingPathComponent("tokens.json")
        configuration.uploads = directory.appendingPathComponent("Uploads")
        configuration.documentsFile = directory.appendingPathComponent("documents.json")
        configuration.mcpSocket = URL(fileURLWithPath: "/tmp/br-\(UUID().uuidString.prefix(8)).sock")
        configuration.clientTokenFile = directory.appendingPathComponent("token")
        // As an earlier build left one: an analysis, its number, and no form.
        let form = configuration.store.appendingPathComponent("store.json")
        let earlier = Data(#"{"id":"6F9619FF-8B86-4011-B42D-00C04FC964FF"}"#.utf8)
        let analysis = configuration.store.appendingPathComponent("analyses/" + String(repeating: "a", count: 64))
        try FileManager.default.createDirectory(at: analysis, withIntermediateDirectories: true)
        try earlier.write(to: form)
        let server = Server(configuration: configuration, log: { _ in })
        defer { server.stop() }
        do {
            _ = try await server.start()
            XCTFail("served a store of an earlier form")
        } catch {
            XCTAssertTrue("\(error)".contains("raise-store"), "\(error)")
        }
        XCTAssertEqual(try Data(contentsOf: form), earlier)
    }

    /// A saved document whose read does not return keeps nobody from the
    /// server: here a FIFO no one writes, as a macOS permission prompt nobody
    /// has answered holds a read of a cloud drive's file.
    func testAServerAnswersWhileASavedDocumentCannotBeRead() async throws {
        let tokens = try TokenStore.open(at: directory.appendingPathComponent("tokens.json"))
        try tokens.add(name: "admin", rights: TokenPreset.admin.rights)
        let (_, secret) = try tokens.add(name: "app", rights: TokenPreset.app.rights)
        var configuration = ServerConfiguration()
        configuration.roles = [.cas]
        configuration.port = 0
        configuration.store = directory.appendingPathComponent("store")
        configuration.tokensFile = directory.appendingPathComponent("tokens.json")
        configuration.uploads = directory.appendingPathComponent("Uploads")
        configuration.documentsFile = directory.appendingPathComponent("documents.json")
        configuration.mcpSocket = URL(fileURLWithPath: "/tmp/br-\(UUID().uuidString.prefix(8)).sock")
        configuration.clientTokenFile = directory.appendingPathComponent("token")
        let saved = DocumentRegistry(uploads: configuration.uploads, file: configuration.documentsFile)
        try await saved.upload(SyntheticDump.image(), name: "held.bin")
        let dump = try XCTUnwrap(saved.rows.first?.path)
        try FileManager.default.removeItem(at: dump)
        XCTAssertEqual(mkfifo(dump.path, 0o600), 0)

        let lines = Lines()
        let server = Server(configuration: configuration, log: { lines.add($0) })
        let port = try await server.start()
        defer { server.stop() }
        let remote = RemoteStore(base: URL(string: "http://127.0.0.1:\(port)")!, token: secret)
        _ = try await remote.hello()
        XCTAssertTrue(lines.all.contains("documents: opening 1"), "\(lines.all)")
        XCTAssertEqual(server.documents?.rows.count, 1)
        XCTAssertEqual(server.documents?.documents().count, 0)

        // A writer that opens and closes ends the read.
        let writer = open(dump.path, O_WRONLY | O_NONBLOCK)
        close(writer)
        await server.documentsOpened()
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("documents: ") && $0.contains(" of 1") }, "\(lines.all)")
    }

    /// The rights matrix over the wire (`Design/SERVER_HEADLESS_PLAN.md`
    /// decision 4): every token reads the store, `cas.write` sets its
    /// references and publishes through Ghidra, only `admin` writes the store
    /// past a publish (stage 2.5), `ghidra.use` reaches Ghidra, and a refusal
    /// names the right it lacks.
    /// A report about a tool: any client that may use Ghidra sends one, under
    /// its token's name; only an administrator lists them and resolves one,
    /// on the route and on the console's API.
    func testAReportAboutAToolIsKeptForAnAdministrator() async throws {
        let tokens = try TokenStore.open(at: directory.appendingPathComponent("tokens.json"))
        let (_, admin) = try tokens.add(name: "admin", rights: TokenPreset.admin.rights)
        let (_, app) = try tokens.add(name: "bench-mac", rights: TokenPreset.app.rights)
        var configuration = ServerConfiguration()
        configuration.roles = [.cas, .ghidra]
        configuration.port = 0
        configuration.store = directory.appendingPathComponent("store")
        configuration.projects = directory.appendingPathComponent("projects")
        configuration.tokensFile = directory.appendingPathComponent("tokens.json")
        configuration.uploads = directory.appendingPathComponent("Uploads")
        configuration.documentsFile = directory.appendingPathComponent("documents.json")
        configuration.mcpSocket = URL(fileURLWithPath: "/tmp/br-\(UUID().uuidString.prefix(8)).sock")
        configuration.clientTokenFile = directory.appendingPathComponent("token")
        // A shared-type proposal already on the board: making one needs a
        // module in work whose publish would replace a shared type, which is
        // GhidraHostTypeProposalTests' — here, the votes and the console.
        let seeded = String(repeating: "ef", count: 32)
        let proposalID = try await TypeProposalBook(database: ServerSchema.open(in: directory))
            .propose(.init(module: seeded, name: "Proposer", bits: "Ia32", names: ["VOTE_PPI"],
                           moduleC: ["VOTE_PPI": "ours"], sharedC: ["VOTE_PPI": "theirs"], origins: [:]),
                     reason: "Run is called through +0x08", by: .init(author: "Reviewer", holder: "local MCP")).id
        let server = Server(configuration: configuration, log: { _ in })
        let port = try await server.start()
        defer { server.stop() }
        let base = URL(string: "http://127.0.0.1:\(port)")!
        func call(_ method: String, _ path: String, _ token: String, body: Data? = nil) async throws -> (Int, Data) {
            // `appendingPathComponent` would escape a query's `?`.
            var request = URLRequest(url: URL(string: path, relativeTo: base)!)
            request.httpMethod = method
            request.httpBody = body
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (data, response) = try await URLSession.shared.data(for: request)
            return ((response as! HTTPURLResponse).statusCode, data)
        }

        // `live`: a module no owner has open is not live, and asking opens none.
        let closed = SHA256Digest(data: Data("no project".utf8))
        let (liveStatus, liveBody) = try await call("GET", "ghidra/v1/live/\(closed.hex)", app)
        XCTAssertEqual(liveStatus, 200)
        XCTAssertEqual(try JSONDecoder().decode(GhidraLive.self, from: liveBody), GhidraLive(live: false, unpublishedWrites: nil))
        let remoteLive = try await GhidraRemote(base: base, token: app).ownerHasUnpublishedWrites(closed)
        XCTAssertNil(remoteLive)
        let (badStatus, _) = try await call("GET", "ghidra/v1/live/not-a-digest", app)
        XCTAssertEqual(badStatus, 400)

        // The republish job is by firmware (CATALOG C10): a `document`, as an
        // earlier console sent, is refused, not run as an empty job.
        let (byDocument, refusal) = try await call("POST", "ghidra/v1/republish", admin,
                                                   body: Data(#"{"document":"d1"}"#.utf8))
        XCTAssertEqual(byDocument, 400)
        XCTAssertTrue(String(decoding: refusal, as: UTF8.self).contains("firmware"))
        // The catalogue's composition route answers; an empty body is refused.
        let (noComposition, _) = try await call("POST", "ghidra/v1/catalog/composition", app, body: Data("{}".utf8))
        XCTAssertEqual(noComposition, 400)

        let sent = try await GhidraRemote(base: base, token: app).reportIssue(
            .init(tool: "ghidra_equate", answer: "not_in_c", expected: "the name in the C", module: "a4cc4a55"))
        let kept = try JSONSerialization.jsonObject(with: sent) as? [String: Any]
        XCTAssertEqual(kept?["reporter"] as? String, "token bench-mac")
        let id = try XCTUnwrap(kept?["id"] as? String)

        let (refused, _) = try await call("GET", "ghidra/v1/issues", app)
        XCTAssertEqual(refused, 403, "only an administrator reads the reports")
        let (listed, body) = try await call("GET", "ghidra/v1/issues", admin)
        XCTAssertEqual(listed, 200)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: body) as? [[String: Any]])?.first?["id"] as? String, id)

        let (resolved, _) = try await call("POST", "admin/api/issues/\(id)/resolve", admin,
                                           body: Data(#"{"note":"fixed in 476"}"#.utf8))
        XCTAssertEqual(resolved, 200)
        // The reporter reads its own reports, with the answer.
        let own = try await GhidraRemote(base: base, token: app).myIssues(.init(statuses: [.awaitingConfirmation], limit: 10))
        let ownList = (try JSONSerialization.jsonObject(with: own) as? [String: Any])?["issues"] as? [[String: Any]]
        XCTAssertEqual(ownList?.first?["id"] as? String, id)
        XCTAssertEqual((ownList?.first?["resolved"] as? [String: Any])?["note"] as? String, "fixed in 476")
        let (_, adminsOwn) = try await call("GET", "ghidra/v1/issues/mine", admin)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: adminsOwn) as? [String: Any])?["total"] as? Int, 0, "only the reporter's")

        // Answered, it waits on its reporter: still open until confirmed.
        let (_, waiting) = try await call("GET", "admin/api/issues", admin)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: waiting) as? [[String: Any]])?.first?["status"] as? String,
                       "awaiting_confirmation")
        let (strangers, _) = try await call("POST", "ghidra/v1/issues/\(id)/confirm", admin,
                                            body: Data(#"{"works":true}"#.utf8))
        XCTAssertEqual(strangers, 403, "only the reporter confirms")
        let confirmed = try await GhidraRemote(base: base, token: app).confirmIssue(id, works: true, note: nil)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: confirmed) as? [String: Any])?["status"] as? String, "resolved")
        let (_, open) = try await call("GET", "admin/api/issues", admin)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: open) as? [Any])?.count, 0)
        // An administrator's step, with its build; an unknown status is refused.
        let (moved, movedBody) = try await call("POST", "admin/api/issues/\(id)/status", admin,
                                                body: Data(#"{"status":"deployed","build":"v0.10-706"}"#.utf8))
        XCTAssertEqual(moved, 200)
        let step = ((try JSONSerialization.jsonObject(with: movedBody) as? [String: Any])?["history"] as? [[String: Any]])?.last
        XCTAssertEqual(step?["build"] as? String, "v0.10-706")
        XCTAssertEqual(step?["by"] as? String, "admin")
        let (unknownStatus, _) = try await call("POST", "admin/api/issues/\(id)/status", admin,
                                          body: Data(#"{"status":"done"}"#.utf8))
        XCTAssertEqual(unknownStatus, 400)
        _ = try await call("POST", "admin/api/issues/\(id)/status", admin,
                           body: Data(#"{"status":"resolved","note":"fixed in 476"}"#.utf8))
        let (_, all) = try await call("GET", "admin/api/issues?all=1", admin)
        let first = (try JSONSerialization.jsonObject(with: all) as? [[String: Any]])?.first
        XCTAssertEqual((first?["resolved"] as? [String: Any])?["note"] as? String, "fixed in 476")
        let (page, _) = try await call("GET", "admin/issues", admin)
        XCTAssertEqual(page, 200, "the console's page")

        // A person reads what their own agents reported, and nothing else;
        // a token given to them brings its earlier reports.
        let database = try ServerSchema.open(in: directory)
        let accounts = try AccountStore(database: database)
        let ada = try accounts.addFirstAdministrator(login: "ada", name: "", password: "correct horse")
        _ = try accounts.add(login: "max", name: "", role: .admin, temporaryPassword: "correct horse")
        _ = try accounts.update(ada.id, role: .user, level: .review)
        func asAda() async throws -> [String] {
            let session = try ServerAuthorizer(database: database).startSession(of: ada.id)
            var request = URLRequest(url: URL(string: "admin/api/issues", relativeTo: base)!)
            request.setValue("\(AdminCookie.session)=\(session.id)", forHTTPHeaderField: "Cookie")
            request.httpShouldHandleCookies = false
            let (data, _) = try await URLSession.shared.data(for: request)
            return (try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        }
        let (_, earlier) = try tokens.add(name: "old-mac", rights: TokenPreset.app.rights)
        let old = try await GhidraRemote(base: base, token: earlier).reportIssue(
            .init(tool: "ghidra_data", answer: "none", expected: "one", module: nil))
        let oldID = try XCTUnwrap((try JSONSerialization.jsonObject(with: old) as? [String: Any])?["id"] as? String)
        let none = try await asAda()
        XCTAssertEqual(none, [])
        let (_, mac) = try tokens.add(name: "mac", rights: TokenPreset.app.rights,
                                      account: try XCTUnwrap(accounts.account(ada.id)))
        let hers = try await GhidraRemote(base: base, token: mac).reportIssue(
            .init(tool: "ghidra_xrefs", answer: "none", expected: "two", module: nil))
        let hersID = try XCTUnwrap((try JSONSerialization.jsonObject(with: hers) as? [String: Any])?["id"] as? String)
        let one = try await asAda()
        XCTAssertEqual(one, [hersID])
        // An agent over `/mcp` is the account's too.
        let (_, agent) = try tokens.add(name: "agent", rights: TokenPreset.agent.rights,
                                        account: try XCTUnwrap(accounts.account(ada.id)))
        var asked = URLRequest(url: URL(string: "mcp", relativeTo: base)!)
        asked.httpMethod = "POST"
        asked.setValue("Bearer \(agent)", forHTTPHeaderField: "Authorization")
        asked.setValue("application/json", forHTTPHeaderField: "Content-Type")
        asked.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ghidra_report_issue","arguments":{"tool":"ghidra_data","expected":"over mcp"}}}"#.utf8)
        let (said, _) = try await URLSession.shared.data(for: asked)
        let told = String(decoding: said, as: UTF8.self)
        let withAgent = try await asAda()
        XCTAssertEqual(withAgent.count, 2, told)
        let byAgent = try XCTUnwrap(withAgent.first)
        try tokens.give("old-mac", to: ada.id)
        let both = try await asAda()
        XCTAssertEqual(both, [byAgent, hersID, oldID])
        try tokens.revoke("old-mac")
        let still = try await asAda()
        XCTAssertEqual(still, [byAgent, hersID, oldID], "a revoked token's reports stay its account's")

        // A shared definition is replaced by a proposal alone: the console's
        // routes that published replacing them are gone.
        for (method, path) in [("GET", "conflicts"), ("POST", "publish-taking-conflicts")] {
            let (gone, _) = try await call(method, "admin/api/leases/\(closed.hex)/\(path)", admin)
            XCTAssertEqual(gone, 404, path)
        }

        // The review board over HTTP: a verifier's remark, the reviewer's fix,
        // the reviewer refused the closing, another agent closes; the console
        // lists the ticket and overrules it.
        let remote = GhidraRemote(base: base, token: app)
        let board = String(repeating: "ab", count: 32)
        // A module the server holds no project or revision of takes no ticket:
        // a mistyped SHA-256 made a closed ticket with no name and no reviewer.
        do {
            _ = try await remote.tickets(.init(action: .reviewer, agent: "Reviewer · bench-mac", module: board))
            XCTFail("a ticket for no module")
        } catch {
            XCTAssertTrue("\(error)".contains("no module this server holds"), "\(error)")
        }
        let boardProject = configuration.projects.appendingPathComponent(board)
        try FileManager.default.createDirectory(at: boardProject, withIntermediateDirectories: true)
        try Data().write(to: boardProject.appendingPathComponent("module.gpr"))
        try Data("""
            {"schema": 1, "project": "p", "module": {"sha256": "\(board)", "size": 1, "name": "Board", "kind": "PE32"},
             "program": "module.efi", "made_with": {"ghidra": "12.2", "passes": []},
             "created_at": "2026-11-18T00:00:00+00:00", "reviewed": true}
            """.utf8).write(to: boardProject.appendingPathComponent("state.json"))
        func ticket(_ data: Data) throws -> [String: Any] { try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any]) }
        _ = try await remote.tickets(.init(action: .reviewer, agent: "Reviewer · bench-mac", module: board))
        let raised = try ticket(try await remote.tickets(.init(
            action: .add, agent: "Verifier · bench-mac", module: board,
            remark: .init(severity: .wrong, text: "the plate names the wrong status", function: "Entry"))))
        XCTAssertEqual(raised["state"] as? String, "open")
        XCTAssertEqual(raised["reviewer"] as? String, "Reviewer · bench-mac")
        let remark = try XCTUnwrap((raised["remarks"] as? [[String: Any]])?.first)
        XCTAssertEqual(remark["holder"] as? String, "token bench-mac")
        let remarkID = try XCTUnwrap(remark["id"] as? String)
        _ = try await remote.tickets(.init(action: .reply, agent: "Reviewer · bench-mac", module: board, id: remarkID,
                                           text: "renamed", status: .fixed, revision: 2))
        do {
            _ = try await remote.tickets(.init(action: .close, agent: "Reviewer · bench-mac", module: board))
            XCTFail("the reviewer closed its own ticket")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 409)
        }
        _ = try await remote.tickets(.init(action: .reply, agent: "Review Manager", module: board, id: remarkID,
                                           status: .verified))
        let closedTicket = try ticket(try await remote.tickets(.init(action: .close, agent: "Review Manager", module: board)))
        XCTAssertEqual(closedTicket["state"] as? String, "closed")
        let mine = try JSONSerialization.jsonObject(with: try await remote.tickets(
            .init(action: .list, author: "reviewer · bench-mac"))) as? [[String: Any]]
        XCTAssertEqual(mine?.map { $0["module"] as? String }, [board])

        let (_, consoleList) = try await call("GET", "admin/api/tickets", admin)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: consoleList) as? [[String: Any]])?.first?["state"] as? String, "closed")
        let (forced, forcedBody) = try await call("POST", "admin/api/tickets/\(board)/force", admin,
                                                  body: Data(#"{"close":false,"note":"look again"}"#.utf8))
        XCTAssertEqual(forced, 200)
        XCTAssertEqual(try ticket(forcedBody)["state"] as? String, "settled")
        // Only a ticket for no module comes off the board, and only by an administrator.
        let (heldStays, _) = try await call("DELETE", "admin/api/tickets/\(board)", admin)
        XCTAssertEqual(heldStays, 409, "a held module's ticket stays")
        try FileManager.default.removeItem(at: boardProject)
        let (strayRefused, _) = try await call("DELETE", "admin/api/tickets/\(board)", app)
        XCTAssertEqual(strayRefused, 403)
        let (stray, _) = try await call("DELETE", "admin/api/tickets/\(board)", admin)
        XCTAssertEqual(stray, 200, "the ticket of a module no longer held comes off")
        let (_, afterStray) = try await call("GET", "admin/api/tickets", admin)
        XCTAssertFalse(String(decoding: afterStray, as: UTF8.self).contains(board))
        let (consoleRefused, _) = try await call("GET", "admin/api/tickets", app)
        XCTAssertEqual(consoleRefused, 403)
        let (ticketsPage, _) = try await call("GET", "admin/tickets", admin)
        XCTAssertEqual(ticketsPage, 200, "the console's page")

        // Shared-type proposals over HTTP: a vote under the token's name, the
        // holder's proposal refused for a module not in work, the console
        // lists them and decides one, a client token is refused the console.
        let openProposals = try JSONSerialization.jsonObject(with: try await remote.typeProposals(.init(action: .list, state: "open")))
            as? [[String: Any]]
        XCTAssertEqual(openProposals?.map { $0["id"] as? String }, [proposalID])
        let voted = try ticket(try await remote.typeProposals(.init(action: .vote, agent: "Verifier · bench-mac",
                                                                    id: proposalID, choice: .agree)))
        XCTAssertEqual(voted["agrees"] as? [String], ["Verifier · bench-mac"])
        XCTAssertEqual(voted["state"] as? String, "open")
        do {
            _ = try await remote.typeProposals(.init(action: .propose, agent: "Reviewer · bench-mac", module: seeded,
                                                     reason: "evidence"))
            XCTFail("a module not in work proposed")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 409, "\(error)")
        }
        let (proposalsRefused, _) = try await call("GET", "admin/api/type-proposals", app)
        XCTAssertEqual(proposalsRefused, 403)
        let (_, consoleProposals) = try await call("GET", "admin/api/type-proposals", admin)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: consoleProposals) as? [[String: Any]])?.first?["id"] as? String,
                       proposalID)
        let (decided, decidedBody) = try await call("POST", "admin/api/type-proposals/\(proposalID)/decide", admin,
                                                    body: Data(#"{"agree":false,"note":"the shared one is right"}"#.utf8))
        XCTAssertEqual(decided, 200, String(decoding: decidedBody, as: UTF8.self))
        XCTAssertEqual(try ticket(decidedBody)["state"] as? String, "rejected")
        let (unknown, _) = try await call("POST", "admin/api/type-proposals/nope/decide", admin,
                                          body: Data(#"{"agree":true}"#.utf8))
        XCTAssertEqual(unknown, 404)
    }

    /// The review kit goes to a client that may use Ghidra, as the app's cache
    /// fetches it: the manifest, each file matching its sum, nothing else.
    func testTheReviewKitIsServedToAClientThatMayUseGhidra() async throws {
        let tokens = try TokenStore.open(at: directory.appendingPathComponent("tokens.json"))
        _ = try tokens.add(name: "admin", rights: TokenPreset.admin.rights)
        let (_, reader) = try tokens.add(name: "reader", rights: TokenPreset.reader.rights)
        let (_, app) = try tokens.add(name: "app", rights: TokenPreset.app.rights)
        var configuration = ServerConfiguration()
        configuration.roles = [.cas, .ghidra]
        configuration.port = 0
        configuration.store = directory.appendingPathComponent("store")
        configuration.projects = directory.appendingPathComponent("projects")
        configuration.tokensFile = directory.appendingPathComponent("tokens.json")
        configuration.uploads = directory.appendingPathComponent("Uploads")
        configuration.documentsFile = directory.appendingPathComponent("documents.json")
        configuration.mcpSocket = URL(fileURLWithPath: "/tmp/br-\(UUID().uuidString.prefix(8)).sock")
        configuration.clientTokenFile = directory.appendingPathComponent("token")
        let server = Server(configuration: configuration, log: { _ in })
        let port = try await server.start()
        defer { server.stop() }
        let base = URL(string: "http://127.0.0.1:\(port)")!

        let refused = GhidraRemote(base: base, token: reader)
        do {
            _ = try await refused.kitManifest()
            XCTFail("a token without ghidra.use")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 403)
        }
        let remote = GhidraRemote(base: base, token: app)
        let manifest = try JSONDecoder().decode(ReviewKit.Manifest.self, from: try await remote.kitManifest())
        let expected = try ReviewKit.read(skills: ReviewKit.resolvedSkills())
        XCTAssertEqual(manifest, expected.manifest)
        do {
            _ = try await remote.kitFile("ghidra-uefi/scripts/cas.py")
            XCTFail("not a file of the kit")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 404)
        }
        let cache = ReviewKitCache(folder: directory.appendingPathComponent("kit"), source: { remote.kitSource })
        let kit = await cache.current()
        XCTAssertEqual(kit, expected)
        XCTAssertTrue(kit?.prompt(named: "review", mac: "Bench")?.text.contains("Review · Bench") ?? false)
    }

    func testEachRouteAsksForItsRight() async throws {
        let tokens = try TokenStore.open(at: directory.appendingPathComponent("tokens.json"))
        let (_, admin) = try tokens.add(name: "admin", rights: TokenPreset.admin.rights)
        let (_, reader) = try tokens.add(name: "reader", rights: TokenPreset.reader.rights)
        let (_, app) = try tokens.add(name: "app", rights: TokenPreset.app.rights)
        let (_, ghidraReader) = try tokens.add(name: "ghidra-reader", rights: [.ghidraUse])
        // A module in work by `app`, as a server before this one left it.
        let inWork = SHA256Digest(data: Data("in work".utf8)).hex
        let leasesFile = directory.appendingPathComponent("store/private/leases.json")
        try FileManager.default.createDirectory(at: leasesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"leases":{"\#(inWork)":{"holder":"token app","since":"2026-12-24T10:00:00Z","writes":0,"publishes":0}},"closed":{}}"#.utf8)
            .write(to: leasesFile)
        var configuration = ServerConfiguration()
        configuration.roles = [.cas, .ghidra]
        configuration.port = 0
        configuration.store = directory.appendingPathComponent("store")
        configuration.projects = directory.appendingPathComponent("projects")
        configuration.tokensFile = directory.appendingPathComponent("tokens.json")
        configuration.uploads = directory.appendingPathComponent("Uploads")
        configuration.documentsFile = directory.appendingPathComponent("documents.json")
        // `sun_path` holds 104 bytes: a socket in /tmp, not under the test folder.
        configuration.mcpSocket = URL(fileURLWithPath: "/tmp/br-\(UUID().uuidString.prefix(8)).sock")
        configuration.clientTokenFile = directory.appendingPathComponent("token")
        let server = Server(configuration: configuration, log: { _ in })
        let port = try await server.start()
        defer { server.stop() }
        let base = URL(string: "http://127.0.0.1:\(port)")!

        func call(_ method: String, _ path: String, _ token: String, body: Data? = nil) async throws -> (Int, String) {
            // A query is a query, not part of the path.
            var request = URLRequest(url: URL(string: path, relativeTo: base)!)
            request.httpMethod = method
            request.httpBody = body
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            return ((response as! HTTPURLResponse).statusCode, String(decoding: data, as: UTF8.self))
        }
        let object = Data("bytes".utf8)
        let objectPath = "cas/v1/objects/\(SHA256Digest(data: object).hex)"

        let status1 = try await call("GET", "cas/v1/hello", reader).0
        XCTAssertEqual(status1, 200)
        let (written, refusal) = try await call("PUT", objectPath, reader, body: object)
        XCTAssertEqual(written, 403)
        XCTAssertTrue(refusal.contains("admin"), refusal)
        let (ghidra, why) = try await call("GET", "ghidra/v1/modules", reader)
        XCTAssertEqual(ghidra, 403)
        XCTAssertTrue(why.contains("ghidra.use"), why)
        // The MCP over HTTP asks for the `agent` right, which no reader has.
        let (status2, mcpWhy) = try await call("POST", "mcp", reader, body: Data("{}".utf8))
        XCTAssertEqual(status2, 403)
        XCTAssertTrue(mcpWhy.contains("agent"), mcpWhy)
        // A change of the registry itself — a rename, a take-out, a split, a
        // restore — is a proposal's: no route makes one, the administrator's
        // token included.
        let someModule = SHA256Digest(data: object).hex
        for body in [#"{"action":"rename","id":"a","name":"B","reason":"why"}"#,
                     #"{"action":"change","change":{"action":"take_out","id":"a","reason":"why"}}"#] {
            let (status, words) = try await call("POST", "ghidra/v1/modules/\(someModule)/library", admin,
                                                 body: Data(body.utf8))
            XCTAssertEqual(status, 400, words)
        }
        // Every write past a publish is an administrator's, a bundle among
        // them: the app's token, which may write, publishes through Ghidra and
        // sets references, and no more. The registry has no route that writes it.
        let registry = try await call("POST", "cas/v1/library", admin, body: Data("{}".utf8)).0
        XCTAssertTrue([404, 405].contains(registry), "\(registry)")
        let artifact = SHA256Digest(data: object)
        let past: [(String, String, Data)] = [
            ("PUT", objectPath, object),
            ("POST", "cas/v1/analyses", Data(#"{"module":"\#(someModule)","recipe":"r","artifact":"\#(artifact.hex)"}"#.utf8)),
            ("POST", "cas/v1/reviews/\(someModule)", Data(#"{"reading":{"rev":1},"artifact":"\#(artifact.hex)","by":"test"}"#.utf8)),
            ("POST", "cas/v1/import", Data("not a zip".utf8)),
            ("PUT", "cas/v1/refs/project-test", Data(#"{"analyses":[]}"#.utf8)),
            ("DELETE", "cas/v1/refs/project-test", Data()),
            // Reads of the whole store.
            ("POST", "cas/v1/export", Data(#"{"keys":[]}"#.utf8)),
            ("GET", "cas/v1/verify", Data())
        ]
        for (method, path, body) in past {
            let (refused, words) = try await call(method, path, app, body: body)
            XCTAssertEqual(refused, 403, "\(method) \(path): \(words)")
            XCTAssertTrue(words.contains("admin"), words)
            let reached = try await call(method, path, admin, body: body).0
            XCTAssertNotEqual(reached, 403, "\(method) \(path)")
        }
        // A draft of a translation is for the accounts that review: a reader
        // is refused the list as well, and an agent gets it through the
        // client the app relays with.
        do {
            _ = try await GhidraRemote(base: base, token: reader).translations(.init(.list, language: "ru"))
            XCTFail("a reader listed the drafts")
        } catch let error as GhidraHostError { XCTAssertEqual(error.status, 403) }
        let translations = try await GhidraRemote(base: base, token: app).translations(.init(.list, language: "ru"))
        XCTAssertNotNil((try JSONSerialization.jsonObject(with: translations) as? [String: Any])?["states"])
        do {
            _ = try await GhidraRemote(base: base, token: app).translations(.init(.read, language: "ru", module: someModule))
            XCTFail("a module nobody has was read")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 404)
            XCTAssertEqual(error.code, "no_module")
        }
        // A publish lacks two rights, and one refusal names both — through
        // the client the app relays Ghidra calls with, as values.
        do {
            _ = try await GhidraRemote(base: base, token: reader).publishModule(SHA256Digest(data: object), by: "test")
            XCTFail("a reader token published")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 403)
            XCTAssertEqual(error.rights, ["cas.write", "ghidra.use"])
        }

        let status3 = try await call("PUT", objectPath, admin, body: object).0
        XCTAssertEqual(status3, 204)
        let status4 = try await call("GET", "ghidra/v1/modules", app).0
        XCTAssertEqual(status4, 200)

        // The modules in work are anyone's to read who may use Ghidra; closing
        // a lease is an administrator's, who hears there is none to close.
        let leases = try await call("GET", "ghidra/v1/leases", app)
        XCTAssertEqual(leases.0, 200, leases.1)
        XCTAssertTrue(leases.1.contains(inWork), leases.1)
        // Its Ghidra is stopped by its holder or an administrator.
        let (stop, stopWords) = try await call("POST", "ghidra/v1/modules/\(inWork)/stop", ghidraReader)
        XCTAssertEqual(stop, 409)
        XCTAssertTrue(stopWords.contains("in work by token app"), stopWords)
        for token in [app, admin] {
            let (stopped, words) = try await call("POST", "ghidra/v1/modules/\(inWork)/stop", token)
            XCTAssertEqual(stopped, 200, words)
        }
        // Letting a project go changes the store: `ghidra.use` alone is not enough.
        let (forget, forgetWords) = try await call("DELETE", "ghidra/v1/modules/\(someModule)", ghidraReader)
        XCTAssertEqual(forget, 403)
        XCTAssertTrue(forgetWords.contains("cas.write"), forgetWords)
        let nothing = try await call("DELETE", "ghidra/v1/modules/\(someModule)", app).0
        XCTAssertEqual(nothing, 404, "no project to let go")
        let free = try await call("POST", "ghidra/v1/modules/\(someModule)/stop", ghidraReader).0
        XCTAssertEqual(free, 200, "nobody's")
        let (close, closeWords) = try await call("DELETE", "ghidra/v1/leases/\(someModule)", app)
        XCTAssertEqual(close, 403, closeWords)
        XCTAssertTrue(closeWords.contains("admin"), closeWords)
        let (none, noneWords) = try await call("DELETE", "ghidra/v1/leases/\(someModule)", admin)
        XCTAssertEqual(none, 404, noneWords)
        XCTAssertTrue(noneWords.contains("not in work"), noneWords)
        let taken = try await call("POST", "ghidra/v1/modules/\(someModule)/lease", reader).0
        XCTAssertEqual(taken, 403, "taking a module into work needs ghidra.use")
        let wait = try await call("GET", "ghidra/v1/leases/\(someModule)/wait", app)
        XCTAssertEqual(wait.0, 200, wait.1)
        XCTAssertTrue(wait.1.contains("not_held"), wait.1)
        // A match kept as a file writes on the server: a token that may write.
        let match = "ghidra/v1/modules/\(someModule)/similar/match?source=\(someModule)"
        let kept = try await call("GET", match + "&pairs_file=a.json", ghidraReader)
        XCTAssertEqual(kept.0, 403, kept.1)
        XCTAssertTrue(kept.1.contains("cas.write"), kept.1)
        let plain = try await call("GET", match, ghidraReader)
        XCTAssertNotEqual(plain.0, 403, "a match alone is a read: \(plain.1)")
        let byApp = try await call("GET", match + "&pairs_file=a.json", app)
        XCTAssertNotEqual(byApp.0, 403, byApp.1)
    }

    /// This Mac's client token is said nothing about when it is one of the
    /// server's, and named — never as a file to delete — when it is not.
    func testTheClientTokenIsCheckedNotDeleted() async throws {
        let tokens = try TokenStore.open(at: directory.appendingPathComponent("tokens.json"))
        let (_, app) = try tokens.add(name: "app", rights: TokenPreset.app.rights)
        let client = directory.appendingPathComponent("token")
        XCTAssertNil(Server.clientTokenWarning(client, tokens: tokens), "no file, nothing to say")

        try Data((app + "\n").utf8).write(to: client)
        XCTAssertNil(Server.clientTokenWarning(client, tokens: tokens))
        XCTAssertNil(try TokenStore.open(at: directory.appendingPathComponent("tokens.json")).all()
            .first?.lastUsed, "the check is not a use")

        try Data("an-earlier-builds-token\n".utf8).write(to: client)
        let warning = try XCTUnwrap(Server.clientTokenWarning(client, tokens: tokens))
        XCTAssertTrue(warning.contains("token add"), warning)
        XCTAssertTrue(warning.contains("do not delete it"), warning)
        try tokens.revoke("app")
        try Data((app + "\n").utf8).write(to: client)
        XCTAssertNotNil(Server.clientTokenWarning(client, tokens: tokens), "a revoked token is not one of the server's")
    }

    /// Without an admin token the console cannot be opened and the file cannot
    /// be corrected through it, so the server names the command instead of
    /// starting (`Design/SERVER_HEADLESS_PLAN.md` decision 16).
    func testAServerWithoutAnAdminTokenRefusesToStart() async throws {
        var configuration = ServerConfiguration()
        configuration.roles = [.cas]
        configuration.port = 0
        configuration.store = directory.appendingPathComponent("store")
        configuration.tokensFile = directory.appendingPathComponent("tokens.json")
        configuration.uploads = directory.appendingPathComponent("Uploads")
        configuration.documentsFile = directory.appendingPathComponent("documents.json")
        // `sun_path` holds 104 bytes: a socket in /tmp, not under the test folder.
        configuration.mcpSocket = URL(fileURLWithPath: "/tmp/br-\(UUID().uuidString.prefix(8)).sock")
        configuration.clientTokenFile = directory.appendingPathComponent("token")
        do {
            try await Server(configuration: configuration, log: { _ in }).start()
            XCTFail("started without an admin token")
        } catch {
            XCTAssertTrue("\(error)".contains("no admin token"), "\(error)")
            XCTAssertTrue("\(error)".contains("token add --name admin --rights admin"), "\(error)")
        }
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }

}
