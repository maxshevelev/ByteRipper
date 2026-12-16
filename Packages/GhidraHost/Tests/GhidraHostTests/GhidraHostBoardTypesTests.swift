import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The shared types of EC modules: one name may describe two boards, so a type
/// that says anything else than the shared one stays its module's and refuses
/// nothing. Run with `GHIDRA_EC_MODULE` and `GHIDRA_EC_CHIP_READ` naming two
/// NDS32 images; skipped otherwise.
final class GhidraHostBoardTypesTests: XCTestCase {
    func testOneArchiveGroupForEachProcessor() {
        XCTAssertEqual(GhidraHost.archiveBits(language: "NDS32:LE:32:default"), "Nds32")
        XCTAssertEqual(GhidraHost.archiveBits(language: "8051:BE:16:default"), "I8051")
        XCTAssertEqual(GhidraHost.archiveBits(language: "x86:LE:32:default"), "Ia32")
        XCTAssertEqual(GhidraHost.archiveBits(language: "x86:LE:64:default"), "X64")
        for group in ["Nds32", "I8051", "Ia32", "X64"] { XCTAssertTrue(ContentStore.typeArchiveBits.contains(group)) }
    }

    func testABoardsTypeStaysItsModules() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let first = environment["GHIDRA_EC_MODULE"], !first.isEmpty,
              let second = environment["GHIDRA_EC_CHIP_READ"], !second.isEmpty else {
            throw XCTSkip("GHIDRA_EC_MODULE and GHIDRA_EC_CHIP_READ name no two EC images")
        }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostBoardTypesTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        // The version an owner that merged elsewhere left: no archive at all.
        let none = try await store.writeObject(Data("{}".utf8))
        _ = try await store.writeTypeArchive(bits: "Nds32", version: TypeArchiveVersion(
            version: 1, files: Dictionary(uniqueKeysWithValues: TypeArchiveVersion.fileNames.map { ($0, none) }),
            at: "2026-11-26T19:53:15Z", by: nil, module: nil, rev: nil, reason: nil))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostBoardTypesTests"), writer: store)
        func versions() throws -> Int { try store.typeArchive(bits: "Nds32")?.versions.count ?? 0 }
        func made(_ path: String) async throws -> SHA256Digest {
            let image = try Data(contentsOf: URL(fileURLWithPath: path))
            _ = try await host.createCached(module: image, name: "Board", source: .init(document: "dump", node: "0"))
            let module = GhidraHost.moduleDigest(of: image)
            try await host.take(module)
            return module
        }
        func define(_ module: SHA256Digest, _ c: String, comments: [String: String] = [:], description: String? = nil) async throws {
            var body: [String: Any] = ["c": c]
            if !comments.isEmpty { body["comments"] = comments }
            if let description { body["description"] = description }
            _ = try await host.write(module, "/v1/type", body: try JSONSerialization.data(withJSONObject: body))
        }
        func shared(_ module: SHA256Digest, _ name: String) async throws -> String? {
            let answer = try JSONSerialization.jsonObject(with: await host.read(module, "/v1/type?name=\(name)")) as? [String: Any]
            return (answer?["shared"] as? [String: Any]).map { "\($0)" }
        }
        let same = "typedef enum _TT_SAME { TtOne = 1, TtTwo = 2 } TT_SAME;"
        let text = "typedef enum _TT_TEXT { TtReset = 1 } TT_TEXT;"
        let holds = "typedef struct _TT_HOLDS { TT_VALUES Value; int Count; } TT_HOLDS;"

        let a = try await made(first)
        defer { Task { await host.stop(a) } }
        try await define(a, same, comments: ["TtOne": "the first"])
        try await define(a, text, comments: ["TtReset": "the host asked"])
        try await define(a, "typedef enum _TT_VALUES { TtA = 1 } TT_VALUES;")
        try await define(a, holds)
        try await define(a, "typedef enum _TT_MINE { TtMine = 1 } TT_MINE;", comments: ["TtMine": "wrong"])
        let one = try await host.publish(a, by: "agent")
        XCTAssertEqual(one.typeConflicts, [])
        XCTAssertEqual(try versions(), 2, "the first types follow the version that held none")

        let b = try await made(second)
        defer { Task { await host.stop(b) } }
        try await define(b, same, comments: ["TtOne": "the first"])
        try await define(b, text, comments: ["TtReset": "the BIOS did not report in"])
        // One value more, and the rest the same: still another type.
        try await define(b, "typedef enum _TT_VALUES { TtA = 1, TtB = 2 } TT_VALUES;")
        try await define(b, holds)
        try await define(b, "typedef struct _TT_NEW { int Size; } TT_NEW;")
        let two = try await host.publish(b, by: "agent")
        XCTAssertEqual(Set(two.typeConflicts.filter { !$0.hasPrefix("_") }), ["TT_TEXT", "TT_VALUES", "TT_HOLDS"])
        XCTAssertEqual(two.typeConflictOrigins["TT_TEXT"], a.hex)
        XCTAssertEqual(try versions(), 3, "what is new is shared")
        // Read back from the shared side: the other board's text untouched.
        let read = try await shared(b, "TT_TEXT")
        XCTAssertTrue(read?.contains("the host asked") == true, read ?? "nil")
        XCTAssertFalse(read?.contains("BIOS") == true, read ?? "nil")
        let values = try await shared(b, "TT_VALUES")
        XCTAssertFalse(values?.contains("TtB") == true, values ?? "nil")
        let new = try await shared(a, "TT_NEW")
        XCTAssertNotNil(new, "the other module reads it")

        // A module corrects what it wrote and no other holds; once.
        try await define(a, "typedef enum _TT_MINE { TtMine = 1 } TT_MINE;", comments: ["TtMine": "right"])
        let corrected = try await host.publish(a, by: "agent")
        XCTAssertEqual(corrected.typeConflicts, [])
        XCTAssertEqual(try versions(), 4)
        let mine = try await shared(a, "TT_MINE")
        XCTAssertTrue(mine?.contains("right") == true, mine ?? "nil")
        _ = try await host.publish(a, by: "agent")
        _ = try await host.publish(b, by: "agent")
        XCTAssertEqual(try versions(), 4, "nothing new, no version")
        XCTAssertEqual(store.verify(), [])
    }
}
