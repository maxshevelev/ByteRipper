import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// `similar/match` on two EC images (`SIBLING_EC_SOURCE`, `SIBLING_EC_TARGET`):
/// both sides from their published revisions (or an unreviewed side's
/// first publish), a pair list in
/// `sibling/transfer`'s form, a reviewer's pairs kept and refused, the list
/// kept as a file once.
final class GhidraHostSimilarTests: XCTestCase {
    private var directory: URL?

    override func tearDown() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        super.tearDown()
    }

    func testTwoFirmwaresAreMatchedFromTheirPublishedRevisions() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let sourcePath = environment["SIBLING_EC_SOURCE"], let targetPath = environment["SIBLING_EC_TARGET"] else {
            throw XCTSkip("SIBLING_EC_SOURCE and SIBLING_EC_TARGET name no images")
        }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostSimilarTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: "GhidraHostSimilarTests"), writer: store)
        let a = try await host.createCached(module: try Data(contentsOf: URL(fileURLWithPath: sourcePath)), name: "Build A",
                                      source: .init(document: "a", node: "0"))
        let b = try await host.createCached(module: try Data(contentsOf: URL(fileURLWithPath: targetPath)), name: "Build B",
                                      source: .init(document: "b", node: "0"))
        let source = try XCTUnwrap(SHA256Digest(hex: a.module.sha256))
        let target = try XCTUnwrap(SHA256Digest(hex: b.module.sha256))
        defer { Task { await host.stop(source); await host.stop(target) } }
        func json(_ data: Data) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        func match(_ query: String) async throws -> [String: Any] {
            try json(try await host.read(target, "/v1/similar/match?source=\(source.hex)\(query)"))
        }
        // The whole list, through a file: the answer may carry only its counts.
        var files = 0
        func list(_ query: String) async throws -> [String: Any] {
            files += 1
            let name = "list\(files).json"
            let answer = try await match("\(query)&pairs_file=\(name)")
            XCTAssertNil(answer["functions"], "the list is in the file")
            var list = try json(try Data(contentsOf: host.pairsFolder.appendingPathComponent(name)))
            list["counts"] = answer["counts"]
            list["confirmed_ignored"] = answer["confirmed_ignored"]
            return list
        }
        func entries(_ module: SHA256Digest) async throws -> [String] {
            let answer = try json(try await host.read(module, "/v1/functions?limit=5000"))
            return (answer["functions"] as? [[String: Any]] ?? []).compactMap { $0["entry"] as? String }
        }
        func publish(_ module: SHA256Digest) async throws {
            try await host.take(module)
            _ = try await host.write(module, "/v1/set/description",
                                     body: try JSONSerialization.data(withJSONObject: ["text": "# Build\n"]))
            _ = try await host.publish(module, by: "agent")
        }

        // Neither side published: refused.
        do {
            _ = try await match("")
            XCTFail("a match with no published source was made")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 409, "\(error)")
        }
        try await publish(source)
        // A target nobody has reviewed: its first publish, with no write,
        // stores the analysis and no revision, and that is what is read.
        try await host.take(target)
        _ = try await host.publish(target, by: "agent")
        let unreviewed = try await match("&summary=true")
        XCTAssertGreaterThan((unreviewed["counts"] as? [String: Any])?["functions"] as? Int ?? 0, 100, "\(unreviewed)")
        XCTAssertTrue(unreviewed["target_revision"] is NSNull, "\(unreviewed)")
        XCTAssertNotNil(unreviewed["source_revision"] as? Int)
        // A hint reads the same first publish: an address inside a function
        // finds its entry.
        _ = try await match("&pairs_file=unreviewed.json")
        let early = try json(try await host.read(target, "/v1/sibling/hint?address=0x3802&pairs_file=unreviewed.json"))
        XCTAssertEqual(early["target_entry"] as? String, "0x3800", "\(early)")
        // An unreviewed source has no review to carry.
        do {
            _ = try await host.read(source, "/v1/similar/match?source=\(target.hex)")
            XCTFail("an unreviewed source was matched")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 409, "\(error)")
            XCTAssertTrue(error.message.contains("no review to carry"), "\(error)")
        }
        try await publish(target)

        let answer = try await list("")
        let functions = answer["functions"] as? [[String: Any]] ?? []
        XCTAssertGreaterThan(functions.count, 100, "two builds of one firmware share most functions")
        // A build pairs mostly with itself: same instructions but for the addresses.
        let ways = (answer["counts"] as? [String: Any])?["found_by"] as? [String: Int] ?? [:]
        XCTAssertGreaterThan(ways["same_instructions"] ?? 0, 50, "\(ways)")
        let reset = functions.first { $0["source_entry"] as? String == "0x3800" }
        XCTAssertEqual(reset?["target_entry"] as? String, "0x3800", "the reset entry: \(reset ?? [:])")
        // The list parses as `sibling/transfer` takes it.
        XCTAssertNoThrow(try SiblingPairs.parse(answer))
        // Deterministic.
        let again = try await list("")
        XCTAssertEqual(again["functions"] as? NSArray, answer["functions"] as? NSArray)
        XCTAssertEqual(again["data"] as? NSArray, answer["data"] as? NSArray)

        // A reviewer's rejection is never proposed; a confirmation is kept.
        let first = try XCTUnwrap(functions.first { $0["found_by"] as? String == "features" } ?? functions.first)
        let pair = "\(first["source_entry"]!):\(first["target_entry"]!)"
        let rejected = try await list("&rejected=\(pair)")
        XCTAssertFalse((rejected["functions"] as? [[String: Any]] ?? []).contains {
            "\($0["source_entry"]!):\($0["target_entry"]!)" == pair
        })
        let pairedSources = Set(functions.compactMap { $0["source_entry"] as? String })
        let pairedTargets = Set(functions.compactMap { $0["target_entry"] as? String })
        let targetEntries = try await entries(target), sourceEntries = try await entries(source)
        let other = try XCTUnwrap(targetEntries.first { !pairedTargets.contains($0) })
        let unpairedSource = try XCTUnwrap(sourceEntries.first { !pairedSources.contains($0) })
        let confirmed = try await list("&confirmed=\(unpairedSource):\(other)")
        let kept = (confirmed["functions"] as? [[String: Any]] ?? []).first { $0["source_entry"] as? String == unpairedSource }
        XCTAssertEqual(kept?["target_entry"] as? String, other)
        XCTAssertEqual(kept?["found_by"] as? String, "confirmed")
        // A confirmation that cannot be taken is said, not dropped.
        let ignored = try await match("&confirmed=0x1:0x2")
        XCTAssertEqual((ignored["confirmed_ignored"] as? [[String: Any]])?.first?["reason"] as? String,
                       "the source has no function there", "\(ignored["confirmed_ignored"] ?? "")")
        // Inline, the list or — past what an answer carries — the counts and a note.
        let plain = try await match("")
        if plain["functions"] == nil {
            XCTAssertNotNil(plain["note"], "\(plain.keys.sorted())")
        } else {
            XCTAssertEqual((plain["functions"] as? [Any])?.count, functions.count)
        }
        // A summary: the counts and the weakest proposals, no list.
        let summary = try await match("&summary=true")
        XCTAssertNil(summary["functions"])
        XCTAssertEqual((summary["counts"] as? [String: Any])?["functions"] as? Int, functions.count)
        XCTAssertLessThanOrEqual((summary["weakest"] as? [Any])?.count ?? 99, 20)
        do {
            _ = try await match("&confirmed=0x2C00")
            XCTFail("a pair with no target was taken")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 400, "\(error)")
        }

        // Kept as a file, once.
        let kept1 = try await match("&pairs_file=ab.json")
        XCTAssertEqual(kept1["pairs_file"] as? String, "ab.json")
        XCTAssertNil(kept1["functions"], "the list is in the file")
        let file = host.pairsFolder.appendingPathComponent("ab.json")
        let saved = try json(try Data(contentsOf: file))
        XCTAssertEqual((saved["functions"] as? [Any])?.count, functions.count)
        do {
            _ = try await match("&pairs_file=ab.json")
            XCTFail("a pairs file was written over")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 409, "\(error)")
        }

        // A hint reads the list marked current: the partner, its name and C.
        do {
            _ = try await host.read(target, "/v1/sibling/hint?address=0x3800")
            XCTFail("a hint with no current list answered")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 404, "\(error)")
        }
        let marked = try await match("&pairs_file=current.json&current=true")
        XCTAssertEqual(marked["current"] as? Bool, true)
        let hint = try json(try await host.read(target, "/v1/sibling/hint?address=0x3800&c=true"))
        let sibling = try XCTUnwrap(hint["sibling"] as? [String: Any], "\(hint)")
        XCTAssertEqual(sibling["source_entry"] as? String, "0x3800")
        XCTAssertNotNil(sibling["level"])
        XCTAssertNotNil(sibling["name"])
        XCTAssertTrue(sibling["plate"] is NSNull, "the source's review wrote no plate there")
        XCTAssertFalse((sibling["c"] as? String ?? "").isEmpty, "\(sibling.keys.sorted())")
        XCTAssertEqual(hint["source"] as? String, source.hex)
        // An address inside the function finds its entry; without `c`, no C.
        let inside = try json(try await host.read(target, "/v1/sibling/hint?address=0x3802"))
        XCTAssertEqual(inside["target_entry"] as? String, "0x3800")
        XCTAssertNil((inside["sibling"] as? [String: Any])?["c"])
        // A list kept for the other module is refused here.
        _ = try json(try await host.read(source, "/v1/similar/match?source=\(target.hex)&pairs_file=reverse.json"))
        do {
            _ = try await host.read(target, "/v1/sibling/hint?address=0x3800&pairs_file=reverse.json")
            XCTFail("another module's list answered")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 422, "\(error)")
        }
    }
}
