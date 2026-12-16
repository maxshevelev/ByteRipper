import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// One publish reads its export once, and the answer is the one a fresh
/// reading gives — also once another write moved the registry on.
final class ExportReadingsTests: XCTestCase {
    func testTheReadingIsTheFreshOneAndFollowsTheRegistry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ExportReadings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ContentStore(root: root)
        let key = "8-00000000000000aa-00000000000000bb"
        let raw = try JSONSerialization.data(withJSONObject: ["functions": [
            ["entry": "0x1000", "name": "SetMem", "body": key, "library_entry": ["id": key, "state": "linked"]],
            ["entry": "0x2000", "name": "Other"]
        ]], options: [.sortedKeys])
        var index = LibraryIndex()
        let readings = ExportReadings()
        for round in 0..<3 {
            if round == 2 {
                index.entries[key] = LibraryIndexEntry(
                    version: 1, entry: SHA256Digest(data: raw), name: "SetMem", kind: "edk2",
                    source: LibrarySource(module: SHA256Digest(data: raw), address: "0x1000", rev: 1, by: nil),
                    variants: [LibraryVariant(body: LibraryBody(size: 8, full: "00000000000000aa", specific: "00000000000000bb"),
                                              module: SHA256Digest(data: raw))])
                index.hold(key, by: key)
            }
            let fresh = try await GhidraHost.readStored(ModuleFormat.Export(raw), index: index, writer: store)
            let entries = try await readings.entries(raw, index: index, writer: store)
            XCTAssertEqual(entries, fresh.entries, "round \(round), without the artifact")
            let kept = try await readings.stored(raw, index: index, writer: store)
            XCTAssertEqual(kept.artifact, fresh.artifact, "round \(round)")
            XCTAssertEqual(kept.entries, fresh.entries, "round \(round)")
        }
        let names = await readings.names(raw, index: index)
        XCTAssertEqual(names, [0x1000: "SetMem", 0x2000: "Other"])
    }
}
