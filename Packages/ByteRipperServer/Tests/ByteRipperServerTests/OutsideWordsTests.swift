import CASService
import Foundation
import GhidraHost
import HTTPService
@testable import ServerAuth
import XCTest
@testable import ByteRipperServer
@testable import CodeAnalysis

/// What the public entrance's answers do not say (`Design/SERVER_ACCOUNTS.md`
/// §9): who else there is, what files people had, and where the server keeps
/// things. A store where everything was written by "mallory", asked over every
/// route of the table, whole and then with its files damaged.
final class OutsideWordsTests: XCTestCase {
    private var directory: URL!
    private var store: ContentStore!
    private var host: GhidraHost!
    private var authorizer: ServerAuthorizer!
    private var all: HTTPRouter!
    private var entrance: HTTPRouter!
    private var reader: HTTPPrincipal!
    private let module = SHA256Digest(data: Data("module".utf8)), dump = SHA256Digest(data: Data("dump".utf8))
    private let mallory = "mallory"
    private var artifact: SHA256Digest!
    private var report = ""

    private final class Lines: @unchecked Sendable { var all: [String] = [] }
    private let lines = Lines()

    override func setUp() async throws {
        directory = URL(fileURLWithPath: "/tmp/words-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try ServerSchema.open(in: directory)
        authorizer = ServerAuthorizer(tokens: TokenStore(database: database), accounts: try AccountStore(database: database, rounds: 10),
                                      sessions: ConsoleSessions(database: database))
        store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("GhidraProjects"),
                                                   ghidraHome: directory.appendingPathComponent("none"), holder: "local",
                                                   books: try ReviewBooks(database: database)), writer: store)
        let ada = try authorizer.accounts.add(login: "ada", name: "", role: .user, level: .analyse, temporaryPassword: "correct horse")
        let other = try authorizer.accounts.add(login: mallory, name: "Mallory", role: .user, level: .review, temporaryPassword: "correct horse")
        _ = try authorizer.tokens.add(name: "mac", rights: [.casRead], account: other)
        reader = try authorizer.tokens.principal(for: authorizer.tokens.add(name: "mac", rights: [.casRead], account: ada).secret)
        try fill()
        let issues = try XCTUnwrap(host.issues)
        report = try await issues.report(.init(tool: "t", expected: "e"), by: "token ada/mac").id
        _ = try await issues.setStatus(report, .awaitingConfirmation, by: mallory, note: "as token mallory/mac saw in /data/support/x.log")

        let cas = try CASService(store: store), book = EntranceBook(database: database)
        all = cas.routes()
        all.merge(GhidraRoutes.routes(host: host, published: {}))
        entrance = try PublicEntrance.router(cas: cas, all: all, ghidra: host, tokens: authorizer.tokens, book: book,
                                             log: { [lines] in lines.all.append($0) })
    }

    override func tearDown() {
        (all, entrance, host, authorizer, store, reader) = (nil, nil, nil, nil, nil, nil)
        try? FileManager.default.removeItem(at: directory)
    }

    private func fill() throws {
        let name = mallory, at = "2026-12-28T10:00:00Z"
        let review = try store.putObject(Data("{}".utf8))
        let body = try JSONSerialization.data(withJSONObject: ["script_version": 14, "ghidra": "12.2", "functions": [["entry": "0x10", "name": "F", "c": "void F(void) {}"]]])
        let manifest = try store.putAnalysis(
            module: ModuleIdentity(sha256: module, size: 6, name: "Module"),
            recipe: AnalysisRecipe(id: "code-v10-test", exporter: 10, ghidra: "12.2", script: "ExportCode.java"), artifact: body,
            source: SourceIdentity(path: "/Users/\(name)/dump.bin", document: "\(name).bin", node: "0.1"),
            reading: AnalysisReading(rev: 1, review: review))
        artifact = manifest.artifact.sha256
        func write<T: Encodable>(_ value: T, _ url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try store.encoder.encode(value).write(to: url)
        }
        let publishers: [(String, RevisionPublisher?)] = [(name, .agent(of: name, token: "x")), ("republish run by \(name)", nil),
                                                          ("agent", .agent(of: nil, token: name))]
        try write(ReviewHistory(module: module, revisions: publishers.enumerated().map { rev, who in
            ReviewRevision(rev: rev + 1, review: review, artifact: artifact, recordedAt: at, by: who.0, publisher: who.1)
        }), store.reviewHistoryURL(module))
        let source = GuidSource(kind: .edk2, tag: "t", file: "MdePkg/MdePkg.dec:1"), path = "seen in /Volumes/HDD 10Tb/\(name).bin"
        try write(GuidRegistry(entries: ["0AE8CE5D-E448-4437-A8D7-EBF5F194F731": GuidEntry(
            name: "gOneGuid", kind: .protocol, source: source, note: path, version: 2, reason: path, by: name, at: at,
            history: [GuidVersion(version: 1, name: "gOldGuid", kind: .protocol, source: source, note: path, reason: path, by: name, at: at)])]), store.guidRegistryURL)
        let state = ECRegisterState(name: "GPCRA0", status: .published, evidence: ECRegisterEvidence(text: path), by: name, at: at, reason: path, changedIn: 1)
        let entry = ECRegisterEntry(current: state, history: [state])
        try write(ECRegisterFile(chip: "it8227e", version: 1, registers: ["0x00F01C00": entry], irqs: ["160": entry]), store.registerFileURL("it8227e"))
        let made = LibrarySource(module: module, address: "0x10", rev: 1, by: name)
        let variant = LibraryVariant(body: LibraryBody(size: 2, full: "aa", specific: "bb"), module: module)
        var cited = LibraryCitation(file: "a.c", line: 1, note: path, by: name, at: at, also: nil)
        cited.also = [cited]
        var index = LibraryIndex()
        index.entries = ["2-aa-bb": LibraryIndexEntry(version: 1, entry: review, name: "Lib", kind: "edk2", source: made, variants: [variant])]
        index.bodies = [variant.body.key: "2-aa-bb"]
        index.takenOut = ["2-cc-dd": LibraryTakenOut(id: "2-cc-dd", name: "Out", kind: "edk2", role: nil, language: nil, version: 1, entry: review,
                                                      variant: variant, source: made, reason: path, by: name, at: at)]
        index.sources = ["2-aa-bb": cited]
        index.sourceChanges = ["2-aa-bb": [LibraryCitationChange(action: "removed", old: cited, by: name, at: at)]]
        try write(index, store.libraryIndexURL)
        try write(LibraryHistory(id: "2-aa-bb", versions: [LibraryVersion(version: 1, entry: review, source: made, reason: path, recordedAt: at)]),
                  store.libraryHistoryURL("2-aa-bb"))
        try store.changeCatalog { book in
            let word = CatalogWord(by: .console, quote: "\(name) said", account: name, at: at)
            book.devices = [CatalogDevice(id: "d1", board: "NM-1", note: name)]
            book.firmware = [CatalogFirmware(id: "f1", version: "1", profile: .uefi, devices: ["d1"])]
            book.dumps = [CatalogDump(sha256: dump, file: "\(name).bin")]
            book.sources = [CatalogSource(module: module, dump: dump, isEC: false, firmware: "f1", word: word)]
        }
    }

    private struct Call {
        var name: String, request: HTTPRequest

        /// The router drops empty parts of a path: these are one route.
        var spelled: [Call] {
            let path = request.path, at = path.index(after: path.dropFirst().firstIndex(of: "/") ?? path.startIndex)
            return [path, "/" + path, path + "/", path[..<at] + "/" + path[at...]].map {
                var call = self
                (call.request.path, call.name) = ($0, "\($0) for \(name)")
                return call
            }
        }
    }

    /// Every route of the table with what the store holds; the heartbeat is a
    /// stream of numbers.
    private func calls() throws -> [Call] {
        try PublicEntrance.routes.filter { !$0.pattern.hasSuffix("/heartbeat") }.flatMap { route -> [Call] in
            var bodies = [Data()]
            if route.pattern.hasSuffix("/parts") { bodies = [try JSONEncoder().encode(ServedStoreProtocol.Parts(sha256: [artifact]))] }
            if route.pattern.hasSuffix("/catalog") { bodies = ["{}", #"{"module": "\#(module.hex)"}"#, #"{"board": "board:nm-1"}"#].map { Data($0.utf8) } }
            if route.pattern.hasSuffix("/issues") { bodies = [Data(#"{"tool": "t", "expected": "e"}"#.utf8)] }
            if route.pattern.hasSuffix("/confirm") { bodies = [Data(#"{"works": false, "note": "no"}"#.utf8)] }
            let id = route.pattern.contains("/issues/") ? report : "2-aa-bb"
            let path = route.pattern.replacingOccurrences(of: ":sha", with: artifact.hex).replacingOccurrences(of: ":module", with: module.hex)
                .replacingOccurrences(of: ":chip", with: "it8227e").replacingOccurrences(of: ":id", with: id)
            return bodies.map { body in
                var request = HTTPRequest(method: route.method, path: path, query: ["module": module.hex, "wait": "0"], body: body)
                request.principal = reader
                return Call(name: "\(route.pattern) \(String(decoding: body, as: UTF8.self))", request: request)
            }
        }
    }

    func testNobodyIsNamed() async throws {
        var named = 0
        for call in try calls() {
            let inside = await all.handle(call.request)
            named += String(decoding: inside.body, as: UTF8.self).contains(mallory) ? 1 : 0
        }
        XCTAssertGreaterThanOrEqual(named, 9, "the store names somebody, or the rest shows nothing")
        for call in try calls().flatMap(\.spelled) {
            // A confirm takes the report up again.
            _ = try await host.issues?.setStatus(report, .awaitingConfirmation, by: mallory, note: "as token mallory/mac saw in /data/support/x.log")
            let answer = await entrance.handle(call.request), text = String(decoding: answer.body, as: UTF8.self)
            XCTAssertEqual(answer.status.code, 200, "\(call.name): \(text) \(lines.all)")
            for word in [mallory, "Mallory", directory.path, "/data/", ".bin"] { XCTAssertFalse(text.contains(word), "\(call.name): \(word) in \(text)") }
        }
        // What is no name stays.
        var request = HTTPRequest(method: "GET", path: "/cas/v1/reviews/\(module.hex)")
        request.principal = reader
        let history = try JSONDecoder().decode(ReviewHistory.self, from: await entrance.handle(request).body)
        XCTAssertEqual(history.revisions.map(\.isJobs), [false, true, false])
        XCTAssertEqual(history.revisions.map(\.by), [nil, nil, "agent"])
    }

    /// Every file of the store is damaged: what the server says of it is in
    /// its log.
    func testADamagedStoreIsNotDescribed() async throws {
        let files = try FileManager.default.subpathsOfDirectory(atPath: store.root.path).map { store.root.appendingPathComponent($0) }
        for file in files where file.pathExtension == "json" || file.path.contains("/objects/") {
            var folder: ObjCBool = false
            if FileManager.default.fileExists(atPath: file.path, isDirectory: &folder), !folder.boolValue { try Data("{".utf8).write(to: file) }
        }
        var broken = 0
        for call in try calls() {
            let answer = await entrance.handle(call.request), text = String(decoding: answer.body, as: UTF8.self)
            for word in [directory.path, "/tmp/", "store/", mallory] { XCTAssertFalse(text.contains(word), "\(call.name): \(text)") }
            broken += answer.status.code >= 500 ? 1 : 0
        }
        XCTAssertGreaterThanOrEqual(broken, 5)
        XCTAssertEqual(lines.all.count, broken)
        XCTAssertTrue(lines.all.contains { $0.contains(directory.path) }, "\(lines.all)")
    }

    /// A person's other token is not somebody else, and a name inside a word
    /// is no name.
    func testWhoIsSomebody() throws {
        _ = try authorizer.tokens.add(name: "mac", rights: [.casRead])
        let words = try OutsideWords(for: reader.account, in: authorizer.tokens)
        XCTAssertEqual(words.text("token mac, token machine, mallory/mac, mallory/machine"), "somebody, token machine, somebody, mallory/machine")
        let own: Set<String> = ["token ada/mac", "token ada/bench"]
        let told = try words.reports(Data(#"[{"by":"token ada/bench"},{"by":"max"}]"#.utf8), own: own)
        XCTAssertEqual(try JSONDecoder().decode([[String: String]].self, from: told).map { $0["by"] }, ["token ada/bench", "maintainer"])
    }

    func testPaths() {
        for (text, told) in [("cannot open /data/support/x.db: no", "cannot open <path>"), ("(/etc/x/a.b)", "(<path>)"), ("from /Volumes/HDD 10Tb/Dump Samples/Ivan Petrov.bin", "from <path>"),
                             ("no body at /cas/v1/objects/parts", "no body at /cas/v1/objects/parts"), ("MdePkg/Library/a.c:12", "MdePkg/Library/a.c:12"),
                             ("https://example.org/a/b", "https://example.org/a/b"), ("https://example.org/home/b c", "https://example.org/home/b c"),
                             ("read \"/Users/x/My dumps/a.bin\" twice", "read \"<path>\" twice"), ("~/Desktop/My dump.bin", "<path>"),
                             ("see file:///Users/x/a b.bin\nthen", "see <path>\nthen"), ("C:\\Users\\x y\\a.bin", "<path>"),
                             ("«/data/a b» и", "«<path>» и"), ("read/write 1/2", "read/write 1/2"),
                             ("~CS/WR low, /RESET/PWRGD", "~CS/WR low, /RESET/PWRGD"), ("see ~ada/x y", "see <path>"), ("cc -I/Users/ada/x y", "cc -I<path>")] {
            XCTAssertEqual(text.withoutPaths, told)
        }
    }
}
