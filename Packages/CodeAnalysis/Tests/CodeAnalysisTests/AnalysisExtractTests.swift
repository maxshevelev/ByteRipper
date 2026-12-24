@testable import CodeAnalysis
import XCTest

/// TOOL_CONTRACTS M14: what is asked of every module is asked of small extracts.
final class AnalysisExtractTests: XCTestCase {
    private var folder: URL!

    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("extracts-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private let analysis = Data(#"""
    {"functions": [{"entry": "0x10", "name": "A", "signature": "EFI_STATUS A(ROM_COPY *Copy)", "registry": "7",
                    "c": "/* see ONLY_IN_COMMENT */\nCopy->Größe = 1;"}, {"entry": "0x20", "name": "B"}],
     "symbols": [{"address": "0x30", "name": "g", "type": "DATUM_TYPE", "comment": "of a NOTED one"}],
     "types": [{"name": "ROM_COPY", "c": "struct ROM_COPY {\n  INNER A;\n};", "shared": true}, {"name": "OWN"}]}
    """#.utf8)
    private var object: SHA256Digest { SHA256Digest(data: analysis) }

    private actor Reads {
        var count = 0
        func add() { count += 1 }
    }

    func testAnAnalysisIsReadForItsTypesEntriesAndNames() throws {
        let extract = try AnalysisExtract(.analysis, of: analysis)
        for name in ["ROM_COPY", "EFI_STATUS", "ONLY_IN_COMMENT", "Größe", "DATUM_TYPE", "NOTED", "INNER", "OWN"] {
            XCTAssertTrue(extract.names(name), name)
        }
        for name in ["ROM", "COPY", "", "7"] { XCTAssertFalse(extract.names(name), name) }
        XCTAssertEqual(extract.entries, ["7"])
        XCTAssertEqual(extract.types.map(\.shared), [true, false])
        XCTAssertEqual(extract.types[0].text, AnalysisExtract.textDigest("struct ROM_COPY { INNER A;\n};"))
        XCTAssertNil(extract.types[1].text)
    }

    func testAReviewIsReadForItsOwnTypesAndTheHeldApart() throws {
        let extract = try AnalysisExtract(.review, of: Data(#"{"types": [{"name": "OWN", "c": "int"}], "held": ["LIB"]}"#.utf8))
        XCTAssertEqual(extract.types.map(\.name), ["OWN"])
        XCTAssertEqual(extract.held, ["LIB"])
    }

    func testAKeptOneIsReadAndADamagedOrOlderOneMadeAgain() async throws {
        let extracts = AnalysisExtracts(folder: folder), reads = Reads(), analysis = self.analysis
        @Sendable func read() async -> Data { await reads.add(); return analysis }
        let first = try await extracts.extract(object, .analysis) { await read() }
        let second = try await extracts.extract(object, .analysis) { await read() }
        XCTAssertEqual(first, second)
        var count = await reads.count
        XCTAssertEqual(count, 1)

        let file = folder.appendingPathComponent(AnalysisExtracts.name(object))
        let whole = try Data(contentsOf: file)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o700)
        // A changed name still parses: the sum alone tells.
        var changed = whole
        changed.replaceSubrange(try XCTUnwrap(changed.range(of: Data("ROM_COPY".utf8))), with: Data("ROM_COPX".utf8))
        // Another version with a right sum.
        let end = try XCTUnwrap(whole.firstIndex(of: 0x0A))
        var older = Data(whole[(end + 1)...])
        older.replaceSubrange(try XCTUnwrap(older.range(of: Data(#""version":1"#.utf8))), with: Data(#""version":0"#.utf8))
        older = Data((SHA256Digest(data: older).hex + "\n").utf8) + older
        for (index, bad) in [changed, whole.dropLast(5), older, Data()].enumerated() {
            try bad.write(to: file)
            let again = try await extracts.extract(object, .analysis) { await read() }
            XCTAssertEqual(again, first)
            count = await reads.count
            XCTAssertEqual(count, index + 2)
            XCTAssertEqual(try Data(contentsOf: file), whole)
        }
    }

    func testTwoCallersMakeItOnceAndOneThatLeavesDoesNotStopIt() async throws {
        let extracts = AnalysisExtracts(folder: folder), reads = Reads(), analysis = self.analysis, object = self.object
        @Sendable func read() async throws -> Data {
            await reads.add()
            try await Task.sleep(nanoseconds: 200_000_000)
            return analysis
        }
        let leaves = Task { try await extracts.extract(object, .analysis, read: read) }
        let stays = Task { try await extracts.extract(object, .analysis, read: read) }
        try await Task.sleep(nanoseconds: 50_000_000)
        leaves.cancel()
        do {
            _ = try await leaves.value
            XCTFail("answered a caller that left")
        } catch is CancellationError {}
        let extract = try await stays.value
        XCTAssertTrue(extract.names("ROM_COPY"))
        let count = await reads.count
        XCTAssertEqual(count, 1)
    }

    func testWhatCannotBeReadIsAFailureAndTheNextOneIsMade() async throws {
        let extracts = AnalysisExtracts(folder: folder), analysis = self.analysis
        let lost = SHA256Digest(data: Data("lost".utf8))
        do {
            _ = try await extracts.extract(lost, .analysis) { throw CodeAnalysisError.objectMissing(lost.hex) }
            XCTFail("an unread object answered")
        } catch CodeAnalysisError.objectMissing {}
        let extract = try await extracts.extract(object, .analysis) { analysis }
        XCTAssertFalse(extract.names("LOST"))
    }

    func testOneThatCannotBeKeptIsAnswered() async throws {
        try Data().write(to: folder)  // a file where the folder should be
        let extracts = AnalysisExtracts(folder: folder), analysis = self.analysis
        let extract = try await extracts.extract(object, .analysis) { analysis }
        XCTAssertTrue(extract.names("ROM_COPY"))
    }

    func testWhatACallWaitsForComesBeforeTheBackgroundAndGoesWithItsObject() async throws {
        actor Order { var names: [String] = []; func add(_ name: String) { names.append(name) } }
        let extracts = AnalysisExtracts(folder: folder), order = Order(), analysis = self.analysis
        func digest(_ name: String) -> SHA256Digest { SHA256Digest(data: Data(name.utf8)) }
        for name in ["a", "b", "c"] {
            await extracts.prepare(digest(name), .analysis) {
                await order.add(name)
                try await Task.sleep(nanoseconds: 100_000_000)
                return analysis
            }
        }
        _ = try await extracts.extract(digest("c"), .analysis) { analysis }
        let names = await order.names
        XCTAssertEqual(names.prefix(2), ["a", "c"])  // "b" may have begun since
        _ = try await extracts.extract(digest("b"), .analysis) { analysis }
        await extracts.keepOnly([digest("b")])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [AnalysisExtracts.name(digest("b"))])
    }
}
