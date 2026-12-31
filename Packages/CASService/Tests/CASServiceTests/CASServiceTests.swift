@testable import CodeAnalysis
import Foundation
import HTTPService
import XCTest
@testable import CASService
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The store served on a loopback port and used through `RemoteStore` and a
/// `StoreMirror` — the same calls the app and the skill make.
final class CASServiceTests: XCTestCase {
    private var directory: URL!
    private var served: ContentStore!
    private var service: CASService!
    private var server: HTTPServer!
    private var remote: RemoteStore!
    private var port = 0

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CASServiceTests-\(UUID().uuidString)", isDirectory: true)
        served = try ContentStore(root: directory.appendingPathComponent("served"))
        service = try CASService(store: served)
        server = HTTPServer(configuration: .init(port: 0, token: "token"), router: service.routes())
        port = Int(try await server.start())
        remote = RemoteStore(base: URL(string: "http://127.0.0.1:\(port)")!, token: "token")
    }

    override func tearDown() async throws {
        server?.stop()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - Helpers

    /// The server beats by itself, for as long as the client listens, and asks
    /// the same right as the feed.
    func testAClientHearsTheHeartbeat() async throws {
        service.heartbeatInterval = 0.05
        let beating = HTTPServer(configuration: .init(port: 0, token: "token"), router: service.routes())
        let port = try await beating.start()
        defer { beating.stop() }
        let client = RemoteStore(base: URL(string: "http://127.0.0.1:\(port)")!, token: "token")
        let (beats, heard) = AsyncStream.makeStream(of: Void.self)
        let listening = Task { try await client.listenToHeartbeat { heard.yield() } }
        defer { listening.cancel() }
        var count = 0
        for await _ in beats {
            count += 1
            if count == 3 { break }
        }
        XCTAssertEqual(count, 3)

        let stranger = RemoteStore(base: URL(string: "http://127.0.0.1:\(port)")!, token: "wrong")
        do {
            try await stranger.listenToHeartbeat {}
            XCTFail("a token it does not know hears nothing")
        } catch RemoteStore.Failure.refused(let status, _, _) {
            XCTAssertEqual(status, 401)
        }
    }

    /// A call given up ends, whether before it was sent or while the server
    /// thinks, and the next one is answered.
    func testACallThatIsGivenUpEnds() async throws {
        let digest = try await remote.putObject(Data("an object".utf8))
        let now = try await remote.changes(since: 0, epoch: "", wait: 0)
        let remote = self.remote!
        for pause in [UInt64(0), 100_000_000] {
            let call = Task {
                if pause == 0 { while !Task.isCancelled { await Task.yield() } }
                return try await remote.changes(since: now.seq, epoch: now.epoch, wait: 20)
            }
            try await Task.sleep(nanoseconds: pause)
            let start = Date()
            call.cancel()
            do { _ = try await call.value; XCTFail("answered") } catch {}
            XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        }
        let object = try await remote.object(digest)
        XCTAssertEqual(object, Data("an object".utf8))
    }

    /// A server that redirects gets the token, and where it points gets
    /// nothing: not by a call, nor by a blocking one, nor by the heartbeat.
    func testARedirectIsNotFollowed() async throws {
        final class Asked: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            func add() { lock.withLock { count += 1 } }
            var total: Int { lock.withLock { count } }
        }
        let there = Asked(), here = Asked()
        func server(_ asked: Asked, _ answer: @escaping @Sendable (HTTPRequest) -> HTTPResponse) -> HTTPServer {
            var router = HTTPRouter()
            router.add("GET", "/*path", access: .open) { asked.add(); return answer($0) }
            return HTTPServer(configuration: .init(port: 0, token: "token"), router: router)
        }
        let other = server(there) { _ in HTTPResponse(.ok, headers: [:], body: Data("{}".utf8)) }
        let target = try await other.start()
        defer { other.stop() }
        for status in [301, 302, 303, 307, 308] {
            let moved = server(here) { request in
                HTTPResponse(HTTPStatus(status, "Moved"), headers: ["location": "http://127.0.0.1:\(target)\(request.path)"], body: Data())
            }
            defer { moved.stop() }
            let client = RemoteStore(base: URL(string: "http://127.0.0.1:\(try await moved.start())")!, token: "token")
            let digest = SHA256Digest(data: Data("an object".utf8)), before = here.total
            func refused(_ call: () async throws -> Void, line: UInt = #line) async {
                do { try await call(); XCTFail("\(status) was followed", line: line) } catch {
                    XCTAssertEqual(error as? RemoteStore.Failure,
                                   .refused(status: status, message: ServerRedirect.message(status)!, rights: []), line: line)
                }
            }
            await refused { _ = try await client.object(digest) }
            await refused { _ = try await Task.detached { try client.objectBlocking(digest) }.value }
            await refused { try await client.listenToHeartbeat {} }
            XCTAssertEqual(here.total, before + 3)
        }
        XCTAssertEqual(there.total, 0)
    }

    private func artifact(_ functions: Int) -> Data {
        let functions = (0..<functions).map { index in
            ["entry": String(format: "0x%X", index), "name": "FUN_\(index)",
             "instructions": [["address": String(format: "0x%X", index), "text": "RET"]]] as [String: Any]
        }
        let document: [String: Any] = ["script_version": 2, "ghidra": "12.1.2", "functions": functions,
                                       "strings": [], "post_codes": [], "status_code_calls": []]
        return try! JSONSerialization.data(withJSONObject: document, options: .sortedKeys)
    }

    private func module(_ label: String = "module") -> ModuleIdentity {
        let data = Data(label.utf8)
        return ModuleIdentity(sha256: SHA256Digest(data: data), size: data.count, name: label, kind: "TE",
                              language: "x86:LE:32:default", imageBase: "0x0")
    }

    private let recipe = AnalysisRecipe(id: "code-v4-ghidra-12.1.2", exporter: 4, ghidra: "12.1.2",
                                        script: "ExportCode.java")

    // MARK: - The served store

    func testAPublishThroughTheServerFollowsTheStoresOrderAndRules() async throws {
        let document = Data(#"{"schema":1}"#.utf8)
        let review = try await remote.putObject(document)
        let first = AnalysisReading(project: "p", rev: 1, review: review)
        try await remote.recordRevision(module: module().sha256, reading: first, by: "agent")
        try await remote.putAnalysis(module: module(), recipe: recipe, artifact: artifact(1), reading: first)

        // A revision that changes nothing is not recorded: the second one
        // carries a review of its own.
        let secondReview = try await remote.putObject(Data(#"{"schema":1,"pass":2}"#.utf8))
        let second = AnalysisReading(project: "p", rev: 2, review: secondReview)
        try await remote.recordRevision(module: module().sha256, reading: second, by: "agent")
        let manifest = try await remote.putAnalysis(module: module(), recipe: recipe, artifact: artifact(2),
                                                    reading: second)
        XCTAssertEqual(manifest.reading?.rev, 2)
        XCTAssertEqual(try served.analysis(module: module().sha256, recipe: recipe.id)?.stats.functions, 2)
        let history = try await remote.reviewHistory(module: module().sha256)
        XCTAssertEqual(history?.revisions.map(\.rev), [1, 2])

        // An older revision is the server's ContentStore refusing it.
        do {
            try await remote.putAnalysis(module: module(), recipe: recipe, artifact: artifact(3), reading: first)
            XCTFail("an older revision replaced a newer one")
        } catch RemoteStore.Failure.refused(let status, let message, _) {
            XCTAssertEqual(status, 409)
            XCTAssertTrue(message.contains("revision 2"), message)
        }
        let problems = try await remote.verify()
        XCTAssertEqual(problems, [])
    }

    /// A client knows nothing of how the server keeps its objects: a publish,
    /// a read, a mirror and a bundle all see the whole bytes under the same name.
    func testAServerKeepingPartsLooksTheSameToItsClients() async throws {
        let before = artifact(3)
        let old = try await remote.putAnalysis(module: module("old"), recipe: recipe, artifact: before)
        XCTAssertNotEqual(try Data(contentsOf: served.objectURL(old.artifact.sha256)), before, "kept parted")

        let after = artifact(4)
        let new = try await remote.putAnalysis(module: module("new"), recipe: recipe, artifact: after)
        XCTAssertNotEqual(try Data(contentsOf: served.objectURL(new.artifact.sha256)), after, "kept parted")
        let overTheWire = try await remote.object(new.artifact.sha256)
        XCTAssertEqual(overTheWire, after)
        let oldOverTheWire = try await remote.object(old.artifact.sha256)
        XCTAssertEqual(oldOverTheWire, before)

        // A mirror is a store of its own, in the form it writes.
        let mirror = StoreMirror(remote: remote, mirrorsRoot: directory.appendingPathComponent("mirrors"))
        let store = try await mirror.connect()
        let digest = new.artifact.sha256
        let fetched = try await Task.detached { try store.object(digest) }.value
        XCTAssertEqual(fetched, after)

        let bundle = try await remote.exportBundle([try XCTUnwrap(new.key)])
        let elsewhere = try ContentStore(root: directory.appendingPathComponent("elsewhere"))
        let file = directory.appendingPathComponent("bundle.zip")
        try bundle.write(to: file)
        _ = try elsewhere.importBundle(from: file)
        XCTAssertEqual(try elsewhere.object(new.artifact.sha256), after)
        let problems = try await remote.verify()
        XCTAssertEqual(problems, [])
    }

    /// A client takes the root of a cut artifact and the parts it wants,
    /// instead of the whole.
    /// A client that takes gzip gets the root's own file and URLSession inflates
    /// it; one that does not, such as plain curl, gets the root inflated.
    func testARootGoesGzippedOnlyToWhoTakesIt() async throws {
        let manifest = try await remote.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(3))
        let digest = manifest.artifact.sha256
        let root = try XCTUnwrap(try served.objectRoot(digest))
        let path = "\(ServedStoreProtocol.prefix)/objects/\(digest.hex)/root"
        func answer(_ encoding: String?) async throws -> (Data, HTTPURLResponse) {
            var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(path)")))
            request.setValue("Bearer token", forHTTPHeaderField: "Authorization")
            if let encoding { request.setValue(encoding, forHTTPHeaderField: "Accept-Encoding") }
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            return (data, try XCTUnwrap(response as? HTTPURLResponse))
        }

        // The way RemoteStore's session asks: its own header, inflated by itself.
        let (data, response) = try await answer(nil)
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Encoding"), "gzip")
        XCTAssertEqual(data, root)

        for refusing in ["identity", "deflate, br", "gzip;q=0", "gzip; q=0.0"] {
            let (plain, response) = try await answer(refusing)
            XCTAssertNil(response.value(forHTTPHeaderField: "Content-Encoding"), refusing)
            XCTAssertEqual(plain, root, refusing)
        }
        XCTAssertFalse(CASService.acceptsGzip(nil))
        XCTAssertTrue(CASService.acceptsGzip("deflate, GZIP;q=0.5"))
        XCTAssertEqual(try served.gzippedObjectRoot(digest), try Data(contentsOf: served.objectURL(digest)))
        XCTAssertNil(try served.gzippedObjectRoot(try served.putObject(Data("not an artifact".utf8))))
    }

    /// The three lists: gzip for who takes it, 304 for who holds them, and
    /// made again only after the feed saw a change of that list.
    func testAListIsMadeOnceAfterAChange() async throws {
        let router = service.routes()
        func get(_ list: String, _ headers: [String: String] = [:]) async -> HTTPResponse {
            var request = HTTPRequest(method: "GET", path: "/cas/v1/\(list)", query: [:], headers: headers, body: Data())
            request.principal = HTTPPrincipal(id: "a", name: "a", rights: [.casRead])
            return await router.handle(request)
        }
        try served.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(1))
        await service.feed.rescan()
        var tags: [String: String] = [:]
        for list in ["analyses", "guids", "library"] {
            let plain = await get(list), packed = await get(list, ["accept-encoding": "br, gzip"])
            XCTAssertEqual(plain.status, .ok, list)
            XCTAssertNil(plain.headers["content-encoding"])
            XCTAssertEqual(packed.headers["content-encoding"], "gzip")
            XCTAssertEqual(Gzip.decompress(packed.body), plain.body, list)
            let tag = try XCTUnwrap(plain.headers["etag"])
            XCTAssertEqual(packed.headers["etag"], tag)
            for holding in [tag, "\"x\", \(tag)", String(tag.dropFirst(2)), "*"] {
                let same = await get(list, ["if-none-match": holding])
                XCTAssertEqual(same.status, .notModified, holding)
                XCTAssertTrue(same.body.isEmpty)
                XCTAssertEqual(same.headers["etag"], tag)
            }
            let other = await get(list, ["if-none-match": "W/\"x\""])
            XCTAssertEqual(other.status, .ok)
            tags[list] = tag
        }
        // As the app asks, over the wire: URLSession inflates it.
        let first = try await remote.modules()
        XCTAssertEqual(first, [served.served(module("a").sha256)])

        // A change is in the list once the feed has seen it, and only that list is new.
        try served.putAnalysis(module: module("b"), recipe: recipe, artifact: artifact(2))
        await service.feed.rescan()
        let both = try await remote.modules()
        XCTAssertEqual(both.count, 2)
        let changed = await get("analyses", ["if-none-match": tags["analyses"]!])
        XCTAssertEqual(changed.status, .ok)
        let guids = await get("guids", ["if-none-match": tags["guids"]!])
        XCTAssertEqual(guids.status, .notModified)

        // A registry written with no word to the feed is new at once.
        try served.putCodedEntries(module: module("czn").sha256, rev: 33, by: "agent",
                                   proposals: [try libraryProposal("SetMem")])
        let library = await get("library", ["if-none-match": tags["library"]!])
        XCTAssertEqual(library.status, .ok)
        XCTAssertEqual(library.body, try CASService.encoded(try served.libraryIndex()))
    }

    /// What cannot be read has not changed: no step, no module gone from a
    /// mirror, an error for who asks for it, and a step by itself once it can
    /// be read again.
    func testWhatCannotBeReadHasNotChanged() async throws {
        for name in ["a", "b"] { try served.putAnalysis(module: module(name), recipe: recipe, artifact: artifact(1)) }
        let words = Words()
        let feed = try ChangeFeed(store: served, firstRetry: 0.05) { words.add($0) }
        let a = module("a").sha256
        let manifest = served.analysesURL.appendingPathComponent("\(a.hex)/\(recipe.id)/manifest.json")
        let whole = try Data(contentsOf: manifest)

        // Damaged, and another written meanwhile: only that one is a step.
        try Data("{".utf8).write(to: manifest)
        try served.putAnalysis(module: module("c"), recipe: recipe, artifact: artifact(2))
        let changed = await feed.rescan()
        XCTAssertEqual(changed, [module("c").sha256])
        let nothing = await feed.rescan()
        XCTAssertEqual(nothing, [])
        XCTAssertEqual(words.all.count, 1, "\(words.all)")
        do {
            _ = try await remote.module(a)
            XCTFail("a module that cannot be read is no empty one")
        } catch RemoteStore.Failure.refused(let status, _, _) { XCTAssertEqual(status, 500) }
        let absent = try await remote.module(module("nowhere").sha256)
        XCTAssertTrue(absent.manifests.isEmpty)

        // The folder cannot be read and then can, the manifest still damaged.
        let aside = directory.appendingPathComponent("aside")
        let before = await feed.current
        try FileManager.default.moveItem(at: served.analysesURL, to: aside)
        try Data().write(to: served.analysesURL)
        await feed.rescan()
        try FileManager.default.removeItem(at: served.analysesURL)
        try FileManager.default.moveItem(at: aside, to: served.analysesURL)
        await feed.rescan()
        let unmoved = await feed.current
        XCTAssertEqual(unmoved, before)

        // Nobody asks: it is told of though it is as it was.
        try whole.write(to: manifest)
        let told = await feed.changes(since: before, epoch: feed.epoch, wait: 10)
        XCTAssertEqual(told.modules, [a])

        // The whole folder, and the registries' files.
        let still = await feed.current
        try FileManager.default.moveItem(at: served.analysesURL, to: aside)
        try Data().write(to: served.analysesURL)
        let registry = served.guidsURL.appendingPathComponent("registry.json")
        try? FileManager.default.removeItem(at: registry)
        try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
        await feed.rescan()
        let after = await feed.current
        XCTAssertEqual(after, still)
        try FileManager.default.removeItem(at: served.analysesURL)
        try FileManager.default.moveItem(at: aside, to: served.analysesURL)
        try FileManager.default.removeItem(at: registry)

        // Taken away is still a change.
        try FileManager.default.removeItem(at: served.analysesURL.appendingPathComponent(a.hex))
        let gone = await feed.rescan()
        XCTAssertEqual(gone, [a])
    }

    /// A list that went without a module has the feed tell of it, though the
    /// feed never saw the failure itself.
    func testAModuleAListWentWithoutIsToldOf() async throws {
        try served.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(1))
        await service.feed.rescan()
        let before = await service.feed.current, epoch = service.feed.epoch
        await service.feed.missed([module("a").sha256: "a test"])
        let told = await service.feed.changes(since: before, epoch: epoch, wait: 10)
        XCTAssertEqual(told.modules, [module("a").sha256])
    }

    /// A list made while something could not be read is not kept, though the
    /// feed saw no change; a folder that cannot be read is an error.
    func testAnIncompleteListIsNotKept() async throws {
        for name in ["a", "b"] { try served.putAnalysis(module: module(name), recipe: recipe, artifact: artifact(1)) }
        await service.feed.rescan()
        let manifest = served.analysesURL.appendingPathComponent("\(module("a").sha256.hex)/\(recipe.id)/manifest.json")
        let aside = directory.appendingPathComponent("aside")
        try FileManager.default.moveItem(at: manifest, to: aside)
        let without = try await remote.modules()
        XCTAssertEqual(without.flatMap(\.manifests).count, 1)
        try FileManager.default.moveItem(at: aside, to: manifest)
        let whole = try await remote.modules()
        XCTAssertEqual(whole.flatMap(\.manifests).count, 2)

        await service.feed.rescan()
        // A write is in a kept list once the feed has looked.
        try served.putAnalysis(module: module("c"), recipe: recipe, artifact: artifact(2))
        let kept = try await remote.modules()
        XCTAssertEqual(kept.count, 2, "the list of two was kept, and the feed has not looked yet")
        await service.feed.rescan()
        let three = try await remote.modules()
        XCTAssertEqual(three.count, 3)

        try served.putAnalysis(module: module("d"), recipe: recipe, artifact: artifact(3))
        await service.feed.rescan()
        try FileManager.default.moveItem(at: served.analysesURL, to: aside)
        try Data().write(to: served.analysesURL)
        do {
            _ = try await remote.modules()
            XCTFail("a folder that cannot be read is no empty list")
        } catch RemoteStore.Failure.refused(let status, _, _) { XCTAssertGreaterThanOrEqual(status, 400) }
        try FileManager.default.removeItem(at: served.analysesURL)
        try FileManager.default.moveItem(at: aside, to: served.analysesURL)
        let four = try await remote.modules()
        XCTAssertEqual(four.count, 4)
    }

    /// The app asks again for a list only when it changed, and a mirror whose
    /// server changed while it was away is brought up to it.
    func testAConnectionAgainReadsOnlyWhatIsNew() async throws {
        try served.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(1))
        await service.feed.rescan()
        let first: (value: ServedStoreProtocol.Modules?, tag: String?) = try await remote.list("analyses", unless: nil)
        XCTAssertEqual(first.value?.modules.count, 1)
        let same: (value: ServedStoreProtocol.Modules?, tag: String?) = try await remote.list("analyses", unless: first.tag)
        XCTAssertNotNil(first.tag)
        XCTAssertNil(same.value)
        XCTAssertEqual(same.tag, first.tag)

        let mirror = StoreMirror(remote: remote, mirrorsRoot: directory.appendingPathComponent("mirrors"))
        let store = try await mirror.connect()
        try await mirror.connect()
        XCTAssertEqual(store.modules(), served.modules())
        // Through the feed, then away and back: neither leaves an old tag behind.
        try served.putAnalysis(module: module("b"), recipe: recipe, artifact: artifact(1))
        await service.feed.rescan()
        try await mirror.follow(wait: 0)
        XCTAssertEqual(store.modules(), served.modules())
        try FileManager.default.removeItem(at: served.analysesURL.appendingPathComponent(module("b").sha256.hex))
        await service.feed.rescan()
        try await mirror.connect()
        XCTAssertNil(try store.analysis(module: module("b").sha256))
        XCTAssertNotNil(try store.analysis(module: module("a").sha256))
    }

    /// Those who ask while a list is made wait for it, and a failure is not kept.
    func testAListIsMadeOnceForAllWhoAsk() async throws {
        final class Count: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func next() -> Int { lock.withLock { value += 1; return value } }
            var now: Int { lock.withLock { value } }
        }
        let count = Count(), lists = ReadyLists()
        let request = HTTPRequest(method: "GET", path: "/", query: [:], headers: [:], body: Data())
        do {
            _ = try await lists.answer(request, .guids, version: "0") { throw HTTPError(.conflict, "no") }
            XCTFail("a list that cannot be made is an error")
        } catch let error as HTTPError { XCTAssertEqual(error.status, .conflict) }
        try await withThrowingTaskGroup(of: Data.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    try await lists.answer(request, .guids, version: "0") {
                        Thread.sleep(forTimeInterval: 0.05)
                        return .init(data: Data("made \(count.next())".utf8))
                    }.body
                }
            }
            for try await body in group { XCTAssertEqual(body, Data("made 1".utf8)) }
        }
        _ = try await lists.answer(request, .guids, version: "1") { .init(data: Data("made \(count.next())".utf8)) }
        XCTAssertEqual(count.now, 2)
    }

    func testAClientReadsARootAndOnlyThePartsItAsksFor() async throws {
        let whole = artifact(3)
        let manifest = try await remote.putAnalysis(module: module("a"), recipe: recipe, artifact: whole)
        let digest = manifest.artifact.sha256

        let root = try await remote.objectRoot(digest)
        XCTAssertEqual(root, try served.objectRoot(digest))
        let object = try JSONSerialization.jsonObject(with: try XCTUnwrap(root)) as? [String: Any]
        let functions = try XCTUnwrap(object?["functions"] as? [[String: Any]])
        XCTAssertEqual(functions.count, 3)

        let wanted = try XCTUnwrap(SHA256Digest(hex: try XCTUnwrap(functions[1]["part"] as? String)))
        let absent = SHA256Digest(data: Data("absent".utf8))
        let files = try await remote.gzippedObjects([wanted, absent, digest])
        XCTAssertEqual(Set(files.keys), [wanted, digest], "no entry for what the server lacks")
        XCTAssertEqual(files[wanted], try Data(contentsOf: served.objectURL(wanted)))
        XCTAssertEqual(try gunzipped(files[digest]), whole, "a root asked for comes whole")

        let notCut = try await remote.putObject(Data("not an artifact".utf8))
        let noRoot = try await remote.objectRoot(notCut)
        XCTAssertNil(noRoot)
        let missing = try await remote.objectRoot(absent)
        XCTAssertNil(missing)

        // More names than one request carries take more requests.
        let many = (0..<(ServedStoreProtocol.Parts.limit + 2)).map { SHA256Digest(data: Data("\($0)".utf8)) }
        let none = try await remote.gzippedObjects(many + [wanted])
        XCTAssertEqual(Array(none.keys), [wanted])
    }

    /// The code index is the server's: made when first asked for, for the
    /// module that names the artifact only, and a mirror reads it and its
    /// parts as the server keeps them.
    func testTheServerMakesTheCodeIndexAndAMirrorReadsIt() async throws {
        let manifest = try await remote.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(3))
        let digest = manifest.artifact.sha256
        let moduleDigest = manifest.module.sha256
        let record = try await remote.codeIndex(of: digest, module: moduleDigest)
        XCTAssertEqual(record?.functions.count, 3)
        XCTAssertEqual(record, served.storedCodeIndex(of: digest), "kept where the server keeps it")
        do {
            _ = try await remote.codeIndex(of: digest, module: module("b").sha256)
            XCTFail("another module does not name the artifact")
        } catch RemoteStore.Failure.refused(let status, _, _) {
            XCTAssertEqual(status, 409)
        }

        let mirror = StoreMirror(remote: remote, mirrorsRoot: directory.appendingPathComponent("mirrors"))
        let store = try await mirror.connect()
        let read = try await Task.detached { try store.codeIndex(of: digest, module: moduleDigest) }.value
        XCTAssertEqual(read, record)
        let contents = try await Task.detached { try store.codeIndexContents(read) }.value
        XCTAssertEqual(contents.nodes.nodes, try served.codeIndexContents(read).nodes.nodes)
    }

    /// What a function's diff costs a mirror: the root, the sections and that
    /// function; the next revision's read of it, what changed.
    func testAMirrorKeepsOnlyTheFunctionsAskedFor() async throws {
        let first = try await remote.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(4))
        let digest = first.artifact.sha256
        let whole = try served.object(digest)
        let mirror = StoreMirror(remote: remote, mirrorsRoot: directory.appendingPathComponent("mirrors"))
        let store = try await mirror.connect()

        let functions = try JSONDecoder().decode(CodeArtifact.self, from: whole).functions
        let entry = functions[1].entry
        let read = try await Task.detached { try store.artifact(digest, function: entry) }.value
        XCTAssertEqual(read, try CodeArtifact.decoding(whole, function: entry), "as read from the whole")
        let held = served.parts(of: digest).filter { store.hasObject($0) }
        XCTAssertEqual(held.count, 1, "the function asked for and nothing else")

        // The others come when the whole is asked for, and the whole is right.
        let again = try await Task.detached { try store.object(digest) }.value
        XCTAssertEqual(again, whole)
        XCTAssertEqual(served.parts(of: digest).filter { !store.hasObject($0) }, [])
        XCTAssertEqual(store.verify(), [])
    }

    /// A project saved from a mirror holds what the mirror holds; a store takes
    /// it only when the bundle and the store make the whole.
    func testAProjectBundleHoldsWhatTheMirrorHolds() async throws {
        let manifest = try await remote.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(3))
        let digest = manifest.artifact.sha256
        let key = try XCTUnwrap(manifest.key)
        let whole = try served.object(digest)
        let functions = try JSONDecoder().decode(CodeArtifact.self, from: whole).functions
        let mirror = StoreMirror(remote: remote, mirrorsRoot: directory.appendingPathComponent("mirrors"))
        let store = try await mirror.connect()
        let entry = functions[0].entry
        _ = try await Task.detached { try store.artifact(digest, function: entry) }.value

        let held = try FileManager.default.contentsOfDirectory(atPath: store.objectsURL.path).count
        let bundle = directory.appendingPathComponent("project.bundle")
        try store.exportBundle([key], to: bundle)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.objectsURL.path).count, held,
                       "saving fetches nothing")

        // A store with nothing to add to it: a part of an artifact decides no link.
        let strict = try ContentStore(root: directory.appendingPathComponent("strict"))
        let refused = try strict.importBundle(from: bundle)
        XCTAssertEqual(refused.skipped.map(\.kind), [.incomplete])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: strict.objectsURL.path), [],
                       "and nothing of it is written")

        // The server holds the rest: the whole is what stays.
        let answer = try await remote.importBundle(try Data(contentsOf: bundle))
        XCTAssertEqual(answer.unchanged.count, 1)
        XCTAssertEqual(try served.object(digest), whole)

        // The bundle holds every part it was given: taken whole wherever it goes.
        _ = try await Task.detached { try store.object(digest) }.value
        let full = directory.appendingPathComponent("full.bundle")
        try store.exportBundle([key], to: full)
        let other = try ContentStore(root: directory.appendingPathComponent("other"))
        XCTAssertEqual(try other.importBundle(from: full).imported.count, 1)
        XCTAssertEqual(try other.object(digest), whole)
    }

    private func gunzipped(_ file: Data?) throws -> Data {
        let name = directory.appendingPathComponent("file.gz")
        try XCTUnwrap(file).write(to: name)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-dc", name.path]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }

    func testAnObjectIsCheckedOnTheWayInAndOut() async throws {
        let digest = try await remote.putObject(Data("bytes".utf8))
        let fetched = try await remote.object(digest)
        XCTAssertEqual(fetched, Data("bytes".utf8))
        let absent = try await remote.hasObject(SHA256Digest(data: Data("other".utf8)))
        XCTAssertFalse(absent)

        var request = URLRequest(url: remote.base.appendingPathComponent(
            "cas/v1/objects/\(SHA256Digest(data: Data("a".utf8)).hex)"))
        request.httpMethod = "PUT"
        request.httpBody = Data("b".utf8)
        request.setValue("Bearer token", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as! HTTPURLResponse).statusCode, 422)
    }

    func testABundleImportedAndExportedOverTheWireKeepsItsReport() async throws {
        let local = try ContentStore(root: directory.appendingPathComponent("local"))
        try local.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(1))
        let bundleURL = directory.appendingPathComponent("a.zip")
        try local.exportBundle([AnalysisKey(module: module("a").sha256, recipe: recipe.id)!], to: bundleURL)

        let report = try await remote.importBundle(try Data(contentsOf: bundleURL))
        XCTAssertEqual(report.imported.count, 1)
        let again = try await remote.importBundle(try Data(contentsOf: bundleURL))
        XCTAssertEqual(again.unchanged.count, 1)

        let exported = try await remote.exportBundle([AnalysisKey(module: module("a").sha256, recipe: recipe.id)!])
        let other = try ContentStore(root: directory.appendingPathComponent("other"))
        let exportedURL = directory.appendingPathComponent("b.zip")
        try exported.write(to: exportedURL)
        XCTAssertEqual(try other.importBundle(from: exportedURL).imported.count, 1)
    }

    func testReferencesAreServed() async throws {
        try await remote.putAnalysis(module: module(), recipe: recipe, artifact: artifact(1))
        let key = AnalysisKey(module: module().sha256, recipe: recipe.id)!
        try await remote.setRef("laptop.project", analyses: [key])
        let refs = try await remote.refs()
        XCTAssertEqual(refs.map(\.name), ["laptop.project"])
        try await remote.removeRef("laptop.project")
        let none = try await remote.refs()
        XCTAssertEqual(none, [])
    }

    // MARK: - The change feed

    func testALongPollEndsOnAChangeAndNamesTheModule() async throws {
        let hello = try await remote.hello()
        let remote = self.remote!
        let waiting = Task { try await remote.changes(since: hello.seq, epoch: hello.epoch, wait: 20) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let started = Date()
        try await remote.putAnalysis(module: module(), recipe: recipe, artifact: artifact(1))
        let changes = try await waiting.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(changes.modules, [module().sha256])
        XCTAssertFalse(changes.resync)
        XCTAssertEqual(changes.seq, hello.seq + 1)
    }

    func testAWriteOnTheServersOwnDirectoryIsFoundByARescan() async throws {
        let hello = try await remote.hello()
        try served.putAnalysis(module: module("direct"), recipe: recipe, artifact: artifact(1))
        let found = await service.feed.rescan()
        XCTAssertEqual(found, [module("direct").sha256])
        let changes = try await remote.changes(since: hello.seq, epoch: hello.epoch, wait: 0)
        XCTAssertEqual(changes.modules, [module("direct").sha256])
        // A rescan that finds nothing makes no step.
        let nothing = await service.feed.rescan()
        XCTAssertEqual(nothing, [])
    }

    func testAnotherEpochOrAFutureSequenceAsksForAResync() async throws {
        let hello = try await remote.hello()
        let otherEpoch = try await remote.changes(since: hello.seq, epoch: "another", wait: 0)
        XCTAssertTrue(otherEpoch.resync)
        let future = try await remote.changes(since: hello.seq + 5, epoch: hello.epoch, wait: 0)
        XCTAssertTrue(future.resync)
        let quiet = try await remote.changes(since: hello.seq, epoch: hello.epoch, wait: 0)
        XCTAssertFalse(quiet.resync)
        XCTAssertEqual(quiet.modules, [])
    }

    /// The server's answer is told before its list is copied; the next run of
    /// the same build does not read an unchanged list again, another build does.
    func testAMirrorKeepsWhatItReadForTheNextRunOfItsBuild() async throws {
        try served.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(1))
        await service.feed.rescan()
        let mirrors = directory.appendingPathComponent("mirrors")
        let root = StoreMirror.root(of: try served.identity(), in: mirrors)
        let manifests = root.appendingPathComponent("analyses/\(module("a").sha256.hex)")
        func run(_ writer: String?) async throws -> Bool {
            let mirror = StoreMirror(remote: remote, mirrorsRoot: mirrors, writer: writer)
            _ = try await mirror.connect()
            return FileManager.default.fileExists(atPath: manifests.path)
        }
        actor Answered { var modules: Int?; func set(_ count: Int) { modules = count } }
        let answered = Answered()
        let first = StoreMirror(remote: remote, mirrorsRoot: mirrors, writer: "one")
        try await first.connect { id in
            await answered.set((try? ContentStore(root: StoreMirror.root(of: id, in: mirrors), create: false).modules().count) ?? 0)
        }
        let before = await answered.modules
        XCTAssertEqual(before, 0, "told before the copying")
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifests.path))

        // Taken away behind the mirror's back: only a whole read brings it back.
        try FileManager.default.removeItem(at: manifests)
        let same = try await run("one")
        XCTAssertFalse(same, "an unchanged list is not read again")
        let other = try await run("two")
        XCTAssertTrue(other, "another build reads it whole")
        try FileManager.default.removeItem(at: manifests)
        let changed = try await run("one")
        XCTAssertTrue(changed, "and what it wrote is not the first one's")

        // Changed on the server while the app was away.
        try served.putAnalysis(module: module("b"), recipe: recipe, artifact: artifact(1))
        await service.feed.rescan()
        _ = try await run("one")
        XCTAssertEqual(try ContentStore(root: root, create: false).modules(), served.modules())
        let file = root.appendingPathComponent(StoreMirror.tagsFile)
        try Data("not JSON".utf8).write(to: file)
        try FileManager.default.removeItem(at: manifests)
        let damaged = try await run("one")
        XCTAssertTrue(damaged, "a file that cannot be read says nothing")
    }

    /// Two builds on one mirror: neither's tags outlive what the other writes.
    func testATagDoesNotOutliveAnotherBuildsWriting() async throws {
        try served.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(1))
        await service.feed.rescan()
        let mirrors = directory.appendingPathComponent("mirrors")
        let root = StoreMirror.root(of: try served.identity(), in: mirrors)
        let file = root.appendingPathComponent(StoreMirror.tagsFile)
        func manifests(_ label: String) -> URL { root.appendingPathComponent("analyses/\(module(label).sha256.hex)") }
        func mirror(_ writer: String?) -> StoreMirror { StoreMirror(remote: remote, mirrorsRoot: mirrors, writer: writer) }
        func isThere(_ label: String) -> Bool { FileManager.default.fileExists(atPath: manifests(label).path) }

        // The other one is stopped after the server's answer, before it has copied anything.
        for other in ["two", nil] {
            try await mirror("one").connect()
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            let stopped = mirror(other)
            let task = Task { try await stopped.connect { _ in withUnsafeCurrentTask { $0?.cancel() } } }
            _ = await task.result
            XCTAssertFalse((try? String(contentsOf: file, encoding: .utf8))?.contains("\"one\"") ?? false, "\(other ?? "none")")
        }

        // Both alive: the first writes a change after the second took over.
        let one = mirror("one"), two = mirror("two")
        try await one.connect()
        try await two.connect()
        try served.putAnalysis(module: module("b"), recipe: recipe, artifact: artifact(1))
        await service.feed.rescan()
        try await one.follow(wait: 0)
        XCTAssertTrue(isThere("b"))
        let kept = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(kept["writer"] as? String, "one")
        XCTAssertEqual((kept["tags"] as? [String: String])?.count, 0, "not the tags it had before the other wrote")
        // And connecting again it goes by none of them.
        try await one.connect()
        try await two.connect()
        try FileManager.default.removeItem(at: manifests("a"))
        try await one.connect()
        XCTAssertTrue(isThere("a"))
    }

    /// The mirror hands on whether modules are given: at its connection, and
    /// again from a server started anew under a feed that goes on.
    func testAMirrorTellsWhetherModulesAreGiven() async throws {
        actor Said { var words: [Bool?] = []; func add(_ word: Bool?) { words.append(word) } }
        let said = Said()
        let mirror = StoreMirror(remote: remote, mirrorsRoot: directory.appendingPathComponent("mirrors"),
                                 givesModules: { await said.add($0) })
        try await mirror.connect()
        try await mirror.follow(wait: 0)
        var words = await said.words
        XCTAssertEqual(words, [true])

        server.stop()
        let again = try CASService(store: served)
        server = HTTPServer(configuration: .init(port: UInt16(port), token: "token"), router: again.routes(outside: true))
        _ = try await server.start()
        try await mirror.follow(wait: 0)
        words = await said.words
        XCTAssertEqual(words, [true, false])
        try await mirror.follow(wait: 0)
        words = await said.words
        XCTAssertEqual(words.count, 2)

        let older = Data(#"{"protocol":1,"store":"s","epoch":"e","seq":0}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(ServedStoreProtocol.Hello.self, from: older).givesModules)
    }

    // MARK: - The library registry

    private func libraryProposal(_ name: String) throws -> LibraryProposal {
        let entry = try JSONSerialization.data(withJSONObject: ["name": name], options: .sortedKeys)
        return LibraryProposal(body: LibraryBody(size: 0x20, full: "00112233445566aa", specific: "0000000000000001"),
                               name: name, kind: "edk2", address: "0x1000", entry: entry)
    }

    /// The registry is written inside the server, by a publish. It is served
    /// with its history, and the feed reports its change even with no module's.
    func testTheLibraryRegistryIsServedAndAChangeIsInTheFeed() async throws {
        let hello = try await remote.hello()
        let added = try served.putCodedEntries(module: module("czn").sha256, rev: 33, by: "agent",
                                                 proposals: [try libraryProposal("SetMem")])
        let id = try XCTUnwrap(added.added.first?.id)
        await service.feed.rescan()
        let index = try await remote.libraryIndex()
        XCTAssertEqual(index, try served.libraryIndex())
        let changes = try await remote.changes(since: hello.seq, epoch: hello.epoch, wait: 0)
        XCTAssertEqual(changes.library, true)
        XCTAssertEqual(changes.modules, [], "the registry changed, no module did")

        try served.putCodedEntries(module: module("rn").sha256, rev: 2, by: "agent",
                                     proposals: [try libraryProposal("FillBytes")],
                                     take: .these([id: "the Renoir review names it as EDK2 does"]))
        let history = try await remote.libraryHistory(id: id)
        XCTAssertEqual(history?.versions.map(\.version), [1, 2])
        XCTAssertEqual(history?.versions.last?.reason, "the Renoir review names it as EDK2 does")
        let missing = try await remote.libraryHistory(id: "0-0000000000000000-0000000000000000")
        XCTAssertNil(missing)
    }

    /// A mirror copies the index when it connects, and again when the feed
    /// says the registry changed.
    func testAMirrorFollowsTheLibraryRegistry() async throws {
        try served.putCodedEntries(module: module("czn").sha256, rev: 33, by: "agent",
                                     proposals: [try libraryProposal("SetMem")])
        await service.feed.rescan()
        let mirror = StoreMirror(remote: remote, mirrorsRoot: directory.appendingPathComponent("mirrors"))
        let store = try await mirror.connect()
        XCTAssertEqual(try store.libraryIndex(), try served.libraryIndex())

        let following = Task { try await mirror.follow(wait: 20) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let id = try XCTUnwrap(try served.libraryIndex().entries.keys.first)
        try served.changeLibrary(LibraryChange(action: .cite, id: id, file: "MdePkg/SetMem.c", line: 12), by: "agent")
        await service.feed.rescan()
        _ = try await following.value
        XCTAssertEqual(try store.libraryIndex(), try served.libraryIndex())
    }

    // MARK: - The GUID registry

    /// The server's own write of the GUID registry is served, found by a
    /// rescan as a step of its own, and copied by a mirror — when it connects
    /// and again when the feed says so.
    func testTheGUIDRegistryIsServedAndAMirrorFollowsIt() async throws {
        let guid = "9C98130A-8921-45EB-86F3-16041C6BB7AD"
        let empty = try await remote.guidRegistry()
        XCTAssertTrue(empty.entries.isEmpty, "a store never seeded serves an empty registry")
        let mirror = StoreMirror(remote: remote, mirrorsRoot: directory.appendingPathComponent("mirrors"))
        let store = try await mirror.connect()

        let hello = try await remote.hello()
        _ = try served.offerGuid(GuidOffer(guid: guid, name: "gAmdFactoryResetPpiGuid", kind: .ppi,
                                           source: .review(module: module("rn").sha256, address: "0x100")),
                                 by: "agent")
        let found = await service.feed.rescan()
        XCTAssertEqual(found, [], "the registry changed, no module did")
        let changes = try await remote.changes(since: hello.seq, epoch: hello.epoch, wait: 0)
        XCTAssertEqual(changes.guids, true)
        XCTAssertNil(changes.library)
        let served = try await remote.guidRegistry()
        XCTAssertEqual(served.entries[guid]?.name, "gAmdFactoryResetPpiGuid")

        _ = try await mirror.follow(wait: 0)
        XCTAssertEqual(try store.guidRegistry().entries[guid]?.name, "gAmdFactoryResetPpiGuid")
    }

    /// The register registry: every chip with its version and counts, one
    /// chip's file whole, a change found by a rescan as the chip's name in
    /// the feed, and a mirror that copies it on connect and on a step.
    func testTheRegisterRegistryIsServedAndAMirrorFollowsIt() async throws {
        let none = try await remote.registerChips()
        XCTAssertEqual(none, [], "a store never seeded serves no chip")
        let empty = try await remote.registerFile("it8227e")
        XCTAssertEqual(empty.version, 0)
        do {
            _ = try await remote.registerFile("it9999")
            XCTFail("an unknown chip is not served")
        } catch {}

        let offer = ECRegisterOffer(kind: .register, number: 0xF01C00, name: "SMB_HOSTA_A", width: 1, block: "SMB",
                                    status: .firmware,
                                    evidence: ECRegisterEvidence(module: module("ec").sha256, addresses: ["0x3C5A"]))
        _ = try served.offerRegister(chip: "it8227e", offer, by: "agent")
        let mirror = StoreMirror(remote: remote, mirrorsRoot: directory.appendingPathComponent("mirrors"))
        let store = try await mirror.connect()
        XCTAssertEqual(try store.registerFile("it8227e").version, 1, "a mirror copies every chip when it connects")

        let hello = try await remote.hello()
        _ = try served.offerRegister(chip: "it8227e", ECRegisterOffer(
            kind: .irq, number: 160, name: "SMB_E", status: .guess, evidence: ECRegisterEvidence(text: "IER20")), by: "agent")
        let found = await service.feed.rescan()
        XCTAssertEqual(found, [], "the registry changed, no module did")
        let changes = try await remote.changes(since: hello.seq, epoch: hello.epoch, wait: 0)
        XCTAssertEqual(changes.registers, ["it8227e"])
        XCTAssertNil(changes.guids)
        let chips = try await remote.registerChips()
        XCTAssertEqual(chips, [ECRegisterChipSummary(chip: "it8227e", version: 2, registers: 1, irqs: 1)])

        _ = try await mirror.follow(wait: 0)
        XCTAssertEqual(try store.registerFile("it8227e").irqs["160"]?.current.name, "SMB_E")
        XCTAssertEqual(try store.registerFile("it8227e"), try served.registerFile("it8227e"))
    }

    // MARK: - The catalogue book

    /// TOOL_CONTRACTS M14 rule 6: what reads the whole store runs one at a
    /// time, and a failed one frees the place too.
    func testWhatReadsTheWholeStoreRunsOneAtATime() async throws {
        let reading = service.wholeStore
        let first = Task { try await reading.read("an export") { Thread.sleep(forTimeInterval: 0.5); return 1 } }
        try await Task.sleep(nanoseconds: 100_000_000)
        do {
            _ = try await reading.read("the check of the store") { 2 }
            XCTFail("two at once")
        } catch let error as HTTPError {
            XCTAssertEqual(error.status.code, 503)
            XCTAssertTrue(error.message.hasPrefix("an export has been running since"), error.message)
        }
        let one = try await first.value
        XCTAssertEqual(one, 1)
        do {
            _ = try await reading.read("an export") { () throws -> Int in throw CocoaError(.fileNoSuchFile) }
            XCTFail("no failure")
        } catch is CocoaError {}
        let after = try await reading.read("the check of the store") { 3 }
        XCTAssertEqual(after, 3)
    }

    /// Writes the book straight into the store's catalogue folder, as a
    /// process outside the server does. The feed reads the file, whoever
    /// wrote it, so a write by any hand is a step.
    private func writeBookDirectly(_ change: (inout CatalogBook) throws -> Void = { _ in }) throws {
        var book = try served.catalogBook()
        try change(&book)
        try FileManager.default.createDirectory(at: served.catalogURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(book).write(to: served.catalogURL.appendingPathComponent("book.json"))
    }

    /// A book write makes a step of its own: the catalogue changed, no module did.
    func testABookWriteMakesAStepWithCatalogueTrueAndNoModules() async throws {
        let hello = try await remote.hello()
        try writeBookDirectly { book in
            book.made(module("catalog").sha256, isEC: false, from: module("dump").sha256, cut: false)
        }
        let found = await service.feed.rescan()
        XCTAssertEqual(found, [], "the book changed, no module did")
        let changes = try await remote.changes(since: hello.seq, epoch: hello.epoch, wait: 0)
        XCTAssertEqual(changes.catalogue, true)
        XCTAssertEqual(changes.modules, [], "the book changed, no module did")
    }

    /// A rescan with the book unchanged makes no step. The book's change is
    /// not a module's, so the step is watched in the feed's sequence: a second
    /// rescan of an unchanged book leaves it where the first left it.
    func testARescanWithTheBookUnchangedMakesNoStep() async throws {
        try writeBookDirectly { book in
            book.made(module("catalog").sha256, isEC: false, from: module("dump").sha256, cut: false)
        }
        await service.feed.rescan()
        let seq = await service.feed.current
        // Nothing changed since the step: a second rescan finds nothing.
        let nothing = await service.feed.rescan()
        XCTAssertEqual(nothing, [], "the book is unchanged, no module did")
        let still = await service.feed.current
        XCTAssertEqual(still, seq, "the book is unchanged, no step")
    }

    /// A module's own change is in `modules`, not the catalogue.
    func testAModuleChangeAloneLeavesCatalogueNil() async throws {
        let hello = try await remote.hello()
        try served.putAnalysis(module: module("direct"), recipe: recipe, artifact: artifact(1))
        let found = await service.feed.rescan()
        XCTAssertEqual(found, [module("direct").sha256])
        let changes = try await remote.changes(since: hello.seq, epoch: hello.epoch, wait: 0)
        XCTAssertNil(changes.catalogue, "a module's own change is in modules, not the book")
    }

    /// The store's own catalogue API writes the book, and the feed sees it.
    func testABookWriteThroughTheStoresCatalogAPIIsSeen() async throws {
        let hello = try await remote.hello()
        try served.changeCatalog { book in
            book.made(module("catalog").sha256, isEC: false, from: module("dump").sha256, cut: false)
        }
        let found = await service.feed.rescan()
        XCTAssertEqual(found, [], "the book changed, no module did")
        let changes = try await remote.changes(since: hello.seq, epoch: hello.epoch, wait: 0)
        XCTAssertEqual(changes.catalogue, true)
    }

    /// A mirror over the served store knows when its last follow may have
    /// changed the catalogue: a book change and a module publish say yes, an
    /// empty follow says no.
    func testAMirrorKnowsWhenTheCatalogueMayHaveChanged() async throws {
        let mirror = StoreMirror(remote: remote, mirrorsRoot: directory.appendingPathComponent("mirrors"))
        _ = try await mirror.connect()
        var changed = await mirror.catalogueMayHaveChanged
        XCTAssertFalse(changed, "connecting is not a change")

        // A module publish: the follow copies it, the catalogue may have changed.
        try served.putAnalysis(module: module("mirror"), recipe: recipe, artifact: artifact(1))
        await service.feed.rescan()
        _ = try await mirror.follow(wait: 0)
        changed = await mirror.catalogueMayHaveChanged
        XCTAssertTrue(changed, "a module publish may change the catalogue")

        // Nothing changed since: an empty follow says no.
        _ = try await mirror.follow(wait: 0)
        changed = await mirror.catalogueMayHaveChanged
        XCTAssertFalse(changed, "an empty follow changes nothing")

        // A book change: the follow sees the catalogue.
        try served.changeCatalog { book in
            book.made(module("catalog").sha256, isEC: false, from: module("dump").sha256, cut: false)
        }
        await service.feed.rescan()
        _ = try await mirror.follow(wait: 0)
        changed = await mirror.catalogueMayHaveChanged
        XCTAssertTrue(changed, "a book change may change the catalogue")
    }

    // MARK: - Translations

    private let translator = TranslationAuthor(name: "Writer-7", publisher: .agent(of: "zoe", token: "mac"), at: "1")
    private let reviewer = TranslationAuthor(name: "Reviewer-8", at: "2")

    /// A module with an English description, and `text` as its Russian draft.
    private func draft(_ text: String, of label: String = "module") throws -> SHA256Digest {
        let module = self.module(label)
        if try served.analysis(module: module.sha256) == nil {
            let english = try served.putObject(Data("# Fan\n\nDrives the fan.\n".utf8))
            try served.putAnalysis(module: module, recipe: recipe, artifact: artifact(1), reading: AnalysisReading(rev: 1, description: english))
        }
        _ = try served.changeTranslation(of: module.sha256, language: "ru") { translation, english in
            let source = try english()
            return try translation.write(section: "summary", text: text, source: source.sections["summary"]!.digest,
                                         base: (translation.draft?.textDigest ?? translation.confirmed?.textDigest), english: source, by: self.translator)
        }
        return module.sha256
    }

    private func decide(_ module: SHA256Digest, _ change: @escaping (inout DescriptionTranslation, TranslationSource) throws -> Void) throws {
        _ = try served.changeTranslation(of: module, language: "ru") { translation, english in try change(&translation, try english()) }
    }

    private func confirm(_ module: SHA256Digest) throws {
        try decide(module) { translation, english in
            _ = try translation.confirm(text: translation.draft!.textDigest, english: english.sections.digest, english: english, by: self.reviewer)
        }
    }

    /// Both routes' answers, as they come.
    private func translationAnswers(_ module: SHA256Digest) async throws -> [String] {
        var answers: [String] = []
        for path in ["translations", "translations/\(module.hex)"] {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/cas/v1/\(path)")!)
            request.setValue("Bearer token", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, path)
            answers.append(String(decoding: data, as: UTF8.self))
        }
        return answers
    }

    /// A draft is answered as nothing at all and makes no step; a confirmed
    /// text comes without a name, a note or the draft beside it (L10N-20 to
    /// L10N-23).
    func testReadersGetConfirmedTranslationsAndNoWordOfADraft() async throws {
        let module = try draft("# Fan\n\nЧерновик.\n"), nothing = self.module("nothing").sha256
        await service.feed.rescan()
        let before = await service.feed.current
        await service.feed.rescanTranslations()
        let still = await service.feed.current
        XCTAssertEqual(still, before, "a draft makes no step")
        let drafted = try await translationAnswers(module), empty = try await translationAnswers(nothing)
        XCTAssertEqual(drafted.map { $0.replacingOccurrences(of: module.hex, with: "X") },
                       empty.map { $0.replacingOccurrences(of: nothing.hex, with: "X") })

        try decide(module) { translation, _ in
            _ = try translation.sendBack(text: translation.draft!.textDigest, note: "Замечание.", by: self.reviewer)
        }
        try confirm(module)
        _ = try draft("# Fan\n\nДругой черновик.\n")
        await service.feed.rescanTranslations()
        let hello = try await remote.hello()
        XCTAssertEqual(hello.seq, before + 1)
        let changes = try await remote.changes(since: before, epoch: hello.epoch, wait: 0)
        XCTAssertEqual(changes.translations, true)
        XCTAssertEqual(changes.modules, [])
        let answers = try await translationAnswers(module)
        XCTAssertFalse(answers[0].contains("Черновик"), "the list has no texts")
        XCTAssertTrue(answers[1].contains("Черновик"))
        for answer in answers {
            for word in ["Writer-7", "Reviewer-8", "zoe", "mac", "Замечание", "Другой", "draft", "withdrawn", "english_object"] {
                XCTAssertFalse(answer.contains(word), "\(word) in \(answer)")
            }
        }
    }

    /// The copy has the list at once and a text when it is shown, keeps it
    /// for when the server is away, and drops one that was withdrawn.
    func testAMirrorFollowsTheTranslations() async throws {
        let module = try draft("# Fan\n\nКрутит вентилятор.\n")
        try confirm(module)
        await service.feed.rescan()
        let mirrors = directory.appendingPathComponent("mirrors")
        let mirror = StoreMirror(remote: remote, mirrorsRoot: mirrors)
        let copy = try await mirror.connect(), id = service.feed.storeID
        func shown(_ store: ContentStore) async throws -> String? {
            try await Task.detached {
                let texts = DescriptionTexts(english: "# Fan", translations: try store.confirmedTranslations(of: module))
                return texts.translations["ru"] == nil ? nil : texts.markdown(in: "ru")
            }.value
        }
        func away() async throws -> String? {
            let root = try XCTUnwrap(StoreMirror.copy(of: id, in: mirrors))
            defer { _ = try? mirror.register(storeID: id) }
            return try await shown(try ContentStore(root: root))
        }
        // Known of, and never opened here: without asking it is not there.
        XCTAssertThrowsError(try copy.confirmedTranslations(of: module, asking: false))
        do { _ = try await away(); XCTFail("nothing here has the text") } catch {}
        let text = try await shown(copy)
        XCTAssertEqual(text, "# Fan\n\nКрутит вентилятор.\n")
        let kept = try await away()
        XCTAssertEqual(kept, text)

        try decide(module) { translation, _ in
            _ = try translation.withdraw(text: translation.confirmed!.textDigest, note: "Ошибка.", by: self.reviewer)
        }
        await service.feed.rescanTranslations()
        _ = try await mirror.follow(wait: 0)
        let withdrawn = try await away()
        XCTAssertNil(withdrawn)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: copy.translationCopiesURL.path), ["list.json"])
    }

    /// The server goes back to a build without the route and then forward again,
    /// its translations the same: the copy has none meanwhile, and all after.
    func testAMirrorReadsTheTranslationsAgainAfterAnOlderServer() async throws {
        let module = try draft("# Fan\n\nКрутит.\n")
        try confirm(module)
        await service.feed.rescan()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NoTranslationsRoute.self]
        let older = RemoteStore(base: URL(string: "http://127.0.0.1:\(port)")!, token: "token",
                                session: URLSession(configuration: configuration))
        let mirror = StoreMirror(remote: older, mirrorsRoot: directory.appendingPathComponent("mirrors"))
        defer { NoTranslationsRoute.isOn.withLock { $0 = false } }
        for (isOlder, has) in [(false, true), (true, false), (false, true)] {
            NoTranslationsRoute.isOn.withLock { $0 = isOlder }
            let copy = try await mirror.connect()
            let found = try await Task.detached { try copy.confirmedTranslations(of: module)["ru"] != nil }.value
            XCTAssertEqual(found, has)
        }
    }

    /// A record that cannot be read leaves the others served, and its text
    /// comes back by itself.
    func testATranslationThatCannotBeReadIsToldOfWhenItCan() async throws {
        let module = try draft("# Fan\n\nКрутит.\n"), other = try draft("# Fan\n\nТоже крутит.\n", of: "other")
        try confirm(module); try confirm(other)
        await service.feed.rescan()
        let file = served.translationsURL.appendingPathComponent("\(module.hex).json"), whole = try Data(contentsOf: file)
        try Data("{".utf8).write(to: file, options: .atomic)
        await service.feed.rescanTranslations()
        var modules = await service.feed.translations.map(\.module)
        XCTAssertEqual(modules, [other])
        do {
            _ = try await Task.detached { [remote] in try remote!.translationsBlocking(of: module) }.value
            XCTFail("a broken record was answered")
        } catch { XCTAssertFalse("\(error)".contains(directory.path), "\(error)") }
        try whole.write(to: file, options: .atomic)
        await service.feed.rescanTranslations()
        modules = await service.feed.translations.map(\.module)
        XCTAssertEqual(Set(modules), [module, other])
    }

    /// The catalogue watch's own path: a write of the book makes a step of the
    /// catalogue alone, without walking the modules as `rescan` does.
    func testRescanCatalogueMakesAStepOfTheBookAlone() async throws {
        let hello = try await remote.hello()
        try writeBookDirectly { book in
            book.made(module("catalog").sha256, isEC: false, from: module("dump").sha256, cut: false)
        }
        await service.feed.rescanCatalogue()
        let changes = try await remote.changes(since: hello.seq, epoch: hello.epoch, wait: 0)
        XCTAssertEqual(changes.catalogue, true)
        XCTAssertEqual(changes.modules, [], "the book changed, no module did")
        XCTAssertEqual(changes.seq, hello.seq + 1, "one step")
    }

    /// A write of a composition, the book left alone, is no step: the
    /// catalogue watch's rescan reads the book, and nothing else.
    func testRescanCatalogueIgnoresACompositionWrite() async throws {
        try writeBookDirectly { book in
            book.made(module("catalog").sha256, isEC: false, from: module("dump").sha256, cut: false)
        }
        await service.feed.rescanCatalogue()
        let seq = await service.feed.current
        let compositions = served.catalogURL.appendingPathComponent("compositions", isDirectory: true)
        try FileManager.default.createDirectory(at: compositions, withIntermediateDirectories: true)
        try Data(#"{"schema":1}"#.utf8).write(to: compositions.appendingPathComponent("x.json"))
        await service.feed.rescanCatalogue()
        let still = await service.feed.current
        XCTAssertEqual(still, seq, "the book is unchanged, no step")
    }

    // MARK: - The mirror

    func testAMirrorCopiesManifestsAndFetchesObjectsOnRead() async throws {
        try await remote.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(1))
        let mirrors = directory.appendingPathComponent("mirrors")
        let mirror = StoreMirror(remote: remote, mirrorsRoot: mirrors)
        let store = try await mirror.connect()
        XCTAssertEqual(store.root.lastPathComponent, try served.identity())

        let manifest = try XCTUnwrap(store.analysis(module: module("a").sha256))
        XCTAssertFalse(store.hasObject(manifest.artifact.sha256), "an object is not copied before it is read")
        XCTAssertEqual(store.usableAnalyses().count, 1)
        let code = try await Task.detached { try store.artifact(for: manifest) }.value
        XCTAssertEqual(code.functions.count, 1)
        XCTAssertTrue(store.hasObject(manifest.artifact.sha256), "a fetched object is kept")

        // A change on the server reaches the mirror through the feed.
        let mirrorTask = Task { try await mirror.follow(wait: 20) }
        try await Task.sleep(nanoseconds: 200_000_000)
        try await remote.putAnalysis(module: module("b"), recipe: recipe, artifact: artifact(2))
        let copied = try await mirrorTask.value
        XCTAssertEqual(copied, [module("b").sha256])
        XCTAssertEqual(try store.analysis(module: module("b").sha256)?.stats.functions, 2)
    }

    func testAMirrorDropsWhatTheServerNoLongerHasAndRefusesADamagedObject() async throws {
        try await remote.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(1))
        let mirror = StoreMirror(remote: remote, mirrorsRoot: directory.appendingPathComponent("mirrors"))
        let store = try await mirror.connect()
        XCTAssertNotNil(try store.analysis(module: module("a").sha256))

        // The person collects analyses on the server; the mirror follows.
        try FileManager.default.removeItem(at: served.analysesURL.appendingPathComponent(module("a").sha256.hex))
        // Seen by the server's watch on its folder; there is none here.
        await service.feed.rescan()
        try await mirror.connect()
        XCTAssertNil(try store.analysis(module: module("a").sha256))

        // An object the server corrupted is refused, not kept.
        let manifest = try await remote.putAnalysis(module: module("c"), recipe: recipe, artifact: artifact(1))
        try Data("broken".utf8).write(to: served.objectURL(manifest.artifact.sha256))
        try await mirror.connect()
        let mirrored = try XCTUnwrap(store.analysis(module: module("c").sha256))
        let failure = await Task.detached { () -> Error? in
            do { _ = try store.object(mirrored.artifact.sha256); return nil } catch { return error }
        }.value
        XCTAssertNotNil(failure)
        XCTAssertFalse(store.hasObject(mirrored.artifact.sha256))
    }

    func testTheMirrorStaysReadableWithoutTheServer() async throws {
        try await remote.putAnalysis(module: module("a"), recipe: recipe, artifact: artifact(1))
        let mirrors = directory.appendingPathComponent("mirrors")
        let mirror = StoreMirror(remote: remote, mirrorsRoot: mirrors)
        let store = try await mirror.connect()
        let manifest = try XCTUnwrap(store.analysis(module: module("a").sha256))
        _ = try await Task.detached { try store.object(manifest.artifact.sha256) }.value
        server.stop()

        let offline = try await StoreMirror(remote: remote, mirrorsRoot: mirrors)
            .offline(storeID: try served.identity())
        XCTAssertEqual(try offline.object(manifest.artifact.sha256).isEmpty, false)
        do {
            _ = try await remote.hello()
            XCTFail("the stopped server answered")
        } catch RemoteStore.Failure.unreachable {
        }
    }

    // MARK: - byteripper-cas --server

    func testTheCommandLineRunsItsCommandsOnAServedStore() async throws {
        let tokenFile = directory.appendingPathComponent("token")
        try Data("token\n".utf8).write(to: tokenFile)
        let artifactFile = directory.appendingPathComponent("artifact.json")
        try artifact(2).write(to: artifactFile)
        let server = remote.base.absoluteString
        let moduleJSON = String(data: try JSONEncoder().encode(module()), encoding: .utf8)!
        let recipeJSON = String(data: try JSONEncoder().encode(recipe), encoding: .utf8)!

        // The command line blocks on the network; it runs off the test's actor.
        func run(_ arguments: [String]) async -> CASCommand.Output {
            await Task.detached {
                CASCommand.run(["--server", server, "--token-file", tokenFile.path] + arguments)
            }.value
        }
        let hello = await run(["hello"])
        XCTAssertEqual(hello.status, 0, String(data: hello.stderr, encoding: .utf8)!)
        let helloJSON = try JSONSerialization.jsonObject(with: hello.stdout) as! [String: Any]
        XCTAssertEqual(helloJSON["store"] as? String, try served.identity())

        let put = await run(["put-analysis", "--module", moduleJSON, "--recipe", recipeJSON,
                             "--artifact", artifactFile.path])
        XCTAssertEqual(put.status, 0, String(data: put.stderr, encoding: .utf8)!)
        XCTAssertEqual(try served.analysis(module: module().sha256)?.stats.functions, 2)

        let list = await run(["list"])
        XCTAssertEqual((try JSONSerialization.jsonObject(with: list.stdout) as! [Any]).count, 1)
        let newest = await run(["analysis", module().sha256.hex])
        XCTAssertEqual(try JSONDecoder().decode(AnalysisManifest.self, from: newest.stdout).recipe.id, recipe.id)

        let gc = await run(["gc", "--apply"])
        XCTAssertEqual(gc.status, 1)
        XCTAssertTrue(String(data: gc.stderr, encoding: .utf8)!.contains("on the server"))

        let both = CASCommand.run(["--server", server, "--store", "/tmp/x", "list"])
        XCTAssertEqual(both.status, 2)
        let missingToken = CASCommand.run(["--server", server, "--token-file", "/nonexistent", "list"])
        XCTAssertEqual(missingToken.status, 1)
        XCTAssertTrue(String(data: missingToken.stderr, encoding: .utf8)!.contains("no such token file"))
    }

    /// No command changes the registry: a rename, a take-out, a restore, a
    /// split or a new body set is a proposal's, applied by the server once agreed.
    func testNoCommandChangesTheRegistry() async throws {
        let root = directory.appendingPathComponent("admin-store")
        let local = try ContentStore(root: root)
        let body = LibraryBody(size: 0x15, full: "00112233445566aa", specific: "0123456789abcdef")
        let entry = try JSONSerialization.data(withJSONObject: ["schema": 1, "name": "SetMem", "kind": "edk2"], options: .sortedKeys)
        let module = SHA256Digest(data: Data("module".utf8))
        let id = try XCTUnwrap(try local.putCodedEntries(
            module: module, rev: 1, by: "agent",
            proposals: [LibraryProposal(body: body, name: "SetMem", kind: "edk2", address: "0x1000", entry: entry)])
            .added.first?.id)
        let before = try local.libraryIndex()
        for arguments in [["library-rename", id, "FillMem"], ["library-take-out", id], ["library-restore", body.key],
                          ["library-split", id, body.key, "Other"], ["library-rebody", id, body.key]] {
            let answer = CASCommand.run(["--store", root.path] + arguments + ["--reason", "x", "--apply"])
            XCTAssertEqual(answer.status, 2, "\(arguments[0]) is no command")
        }
        XCTAssertEqual(try local.libraryIndex(), before)
    }

    func testTheTokenGuardsTheStore() async throws {
        let anonymous = RemoteStore(base: remote.base, token: nil)
        do {
            _ = try await anonymous.hello()
            XCTFail("answered without a token")
        } catch RemoteStore.Failure.refused(let status, _, _) {
            XCTAssertEqual(status, 401)
        }
    }
}

private final class Words: @unchecked Sendable {
    private let lock = NSLock()
    private var words: [String] = []
    var all: [String] { lock.withLock { words } }
    func add(_ word: String) { lock.withLock { words.append(word) } }
}

/// Answers the translations' route as a server without it does, while on.
private final class NoTranslationsRoute: URLProtocol {
    struct Switch: @unchecked Sendable {
        private let lock = NSLock(), value = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
        init() { value.initialize(to: false) }
        func withLock<T>(_ body: (inout Bool) -> T) -> T { lock.withLock { body(&value.pointee) } }
    }
    static let isOn = Switch()

    override class func canInit(with request: URLRequest) -> Bool {
        isOn.withLock { $0 } && request.url?.path == "/cas/v1/translations"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let answer = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
