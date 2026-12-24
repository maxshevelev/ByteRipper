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
        XCTAssertEqual(GhidraHost.archiveBits(language: "ARM:LE:32:Cortex"), "none", "not an x86 archive's guest")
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
            var body: [String: Any] = ["c": c, "library": "ite"]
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
        // A circle of pointers, its names in both orders, and an array member.
        let circles = { (value: Int) in [
            "typedef struct _TT_C1 { struct _TT_C2 *Other; int Value\(value); } TT_C1;",
            "typedef struct _TT_C2 { TT_C1 *Other; int Same; } TT_C2;",
            "typedef struct _TT_D2 { struct _TT_D1 *Other; int Value\(value); } TT_D2;",
            "typedef struct _TT_D1 { TT_D2 *Other; int Same; } TT_D1;",
            "typedef struct _TT_ARRAY { TT_VALUES Values[4]; } TT_ARRAY;"
        ] }
        for c in circles(1) { try await define(a, c) }
        try await define(a, "typedef struct _TT_Z_PART { int Old; } TT_Z_PART;")
        try await define(a, "typedef struct _TT_A_WHOLE { TT_Z_PART Part; int Count; } TT_A_WHOLE;")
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
        for c in circles(2) { try await define(b, c) }
        let two = try await host.publish(b, by: "agent")
        let staying: Set = ["TT_TEXT", "TT_VALUES", "TT_HOLDS", "TT_C1", "TT_C2", "TT_D1", "TT_D2", "TT_ARRAY"]
        XCTAssertEqual(Set(two.typeConflicts.filter { !$0.hasPrefix("_") }), staying)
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
        let said = try JSONSerialization.jsonObject(with: await host.read(a, "/v1/type?name=TT_NEW")) as? [String: Any]
        XCTAssertEqual(said?["shared_from"] as? String, b.hex)
        XCTAssertTrue((said?["shared_note"] as? String)?.contains("another board's") == true)
        let listed = try JSONSerialization.jsonObject(with: await host.read(a, "/v1/types?contains=TT_NEW")) as? [String: Any]
        let found = (listed?["in_archives"] as? [[String: Any]])?.first { $0["name"] as? String == "TT_NEW" }
        XCTAssertEqual(found?["other_board"] as? Bool, true, "\(listed ?? [:])")
        let own = try JSONSerialization.jsonObject(with: await host.read(b, "/v1/type?name=TT_NEW")) as? [String: Any]
        XCTAssertNil(own?["shared_from"], "its own board's")
        // Another board's type is asked for, never brought in by its name.
        do {
            try await define(a, "typedef struct _TT_USES { TT_NEW New; } TT_USES;")
            XCTFail("another board's type came in by itself")
        } catch {
            XCTAssertTrue("\(error)".contains("TT_NEW") && "\(error)".contains("another board"), "\(error)")
        }

        // A module corrects what it wrote and no other holds; once.
        try await define(a, "typedef enum _TT_MINE { TtMine = 1 } TT_MINE;", comments: ["TtMine": "right"])
        // A holder named before its part, both corrected at once.
        try await define(a, "typedef struct _TT_Z_PART { int New; int More; } TT_Z_PART;")
        try await define(a, "typedef struct _TT_A_WHOLE { TT_Z_PART Part; int Total; } TT_A_WHOLE;")
        let corrected = try await host.publish(a, by: "agent")
        XCTAssertEqual(corrected.typeConflicts, [])
        XCTAssertEqual(try versions(), 4)
        let mine = try await shared(a, "TT_MINE")
        XCTAssertTrue(mine?.contains("right") == true, mine ?? "nil")
        let whole = try await shared(a, "TT_A_WHOLE"), part = try await shared(a, "TT_Z_PART")
        XCTAssertTrue(whole?.contains("Total") == true && whole?.contains("conflict") == false, whole ?? "nil")
        XCTAssertTrue(part?.contains("More") == true, part ?? "nil")
        _ = try await host.publish(a, by: "agent")
        _ = try await host.publish(b, by: "agent")
        XCTAssertEqual(try versions(), 4, "nothing new, no version")

        // So does one whose other types differ from another board's.
        try await define(b, "typedef struct _TT_NEW { int Size; int Count; } TT_NEW;")
        let beside = try await host.publish(b, by: "agent")
        XCTAssertEqual(Set(beside.typeConflicts.filter { !$0.hasPrefix("_") }), staying)
        XCTAssertEqual(try versions(), 5)
        let grown = try await shared(a, "TT_NEW")
        XCTAssertTrue(grown?.contains("Count") == true, grown ?? "nil")
        _ = try await host.write(a, "/v1/type", body: try JSONSerialization.data(
            withJSONObject: ["name": "TT_NEW", "take_shared": true] as [String: Any]))
        try await define(a, "typedef struct _TT_USES { TT_NEW New; } TT_USES;")
        XCTAssertEqual(store.verify(), [])
    }

    /// What an EC module's publishes once put into an x86 archive leaves it at
    /// the next open of a module of that size; a type an x86 one is made of stays.
    func testAnECModulesTypesLeaveTheX86Archive() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let x86 = environment["GHIDRA_TYPE_MODULE"], !x86.isEmpty,
              let ec = environment["GHIDRA_EC_MODULE"], !ec.isEmpty else {
            throw XCTSkip("GHIDRA_TYPE_MODULE and GHIDRA_EC_MODULE name no modules")
        }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostForeignTypesTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        func newHost() -> GhidraHost {
            GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                            idle: 300, holder: "GhidraHostForeignTypesTests"), writer: store)
        }
        let image = try Data(contentsOf: URL(fileURLWithPath: ec))
        let board = GhidraHost.moduleDigest(of: image)
        let host = newHost()
        _ = try await host.createCached(module: image, name: "Board", source: .init(document: "dump", node: "0"))
        await host.stop(board)

        let peim = try Data(contentsOf: URL(fileURLWithPath: x86))
        let module = SHA256Digest(data: peim)
        _ = try await host.createCached(module: peim, name: "Module")
        try await host.take(module)
        for c in ["typedef enum _TT_BOARD { TtBoard = 1 } TT_BOARD;", "typedef enum _TT_PART { TtPart = 1 } TT_PART;",
                  "typedef struct _TT_TAGGED { int Value; } TT_TAGGED;", "typedef struct _TT_X86 { TT_PART Part; } TT_X86;",
                  "typedef enum _TT_HELD { TtHeld = 1 } TT_HELD;", "typedef signed char INT8;"] {
            _ = try await host.write(module, "/v1/type", body: try JSONSerialization.data(withJSONObject: ["c": c, "library": "ite"]))
        }
        _ = try await host.publish(module, by: "agent")
        // Shared still, and no longer in the program: what it holds stays. A tag goes with its typedef.
        for name in ["TT_BOARD", "TT_TAGGED", "TT_X86", "TT_PART", "INT8"] {
            do {
                _ = try await host.write(module, "/v1/type", body: try JSONSerialization.data(
                    withJSONObject: ["name": name, "delete": true] as [String: Any]))
            } catch { XCTFail("\(name): \(error)") }
        }
        _ = try await host.publish(module, by: "agent")
        await host.stop(module)

        // Two of them recorded as the board's, as the old owner left them.
        let current = try XCTUnwrap(try store.typeArchive(bits: "Ia32")?.current)
        let kept = try await store.readObject(try XCTUnwrap(current.files["origin.json"]))
        var origins = try XCTUnwrap(JSONSerialization.jsonObject(with: kept) as? [String: Any])
        // The sidecar may name the writer of one of a pair.
        for (name, twin) in [("TT_BOARD", "_TT_BOARD"), ("_TT_TAGGED", "TT_TAGGED"), ("TT_PART", "_TT_PART"),
                             ("TT_HELD", "_TT_HELD"), ("INT8", "_INT8")] {
            origins[name] = ["module": board.hex, "at": "2026-12-07T22:27:44Z"]
            origins[twin] = nil
        }
        var files = current.files
        files["origin.json"] = try await store.writeObject(try JSONSerialization.data(withJSONObject: origins))
        _ = try await store.writeTypeArchive(bits: "Ia32", version: TypeArchiveVersion(
            version: current.version + 1, files: files, at: "2026-12-07T22:27:44Z", by: nil, module: board, rev: nil, reason: nil))

        let later = newHost()
        defer { Task { await later.stop(module) } }
        // As the server does when it starts: the move waits for no extract.
        await later.prepareExtracts()
        func shared(_ name: String) async throws -> Bool {
            let answer = try JSONSerialization.jsonObject(with: await later.read(module, "/v1/type?name=\(name)")) as? [String: Any]
            return answer?["shared"] is [String: Any]
        }
        let gone = try await shared("TT_BOARD"), part = try await shared("TT_PART"), own = try await shared("TT_X86")
        XCTAssertFalse(gone)
        for name in ["_TT_BOARD", "TT_TAGGED", "_TT_TAGGED"] {
            let left = try await shared(name)
            XCTAssertFalse(left, "\(name) goes with its twin")
        }
        XCTAssertTrue(part, "an x86 type is made of it")
        XCTAssertTrue(own)
        let base = try await shared("INT8"), held = try await shared("TT_HELD")
        XCTAssertTrue(base, "a base type is no processor's own")
        XCTAssertTrue(held, "the x86 module's program has it")
        let after = try XCTUnwrap(try store.typeArchive(bits: "Ia32")?.current)
        XCTAssertEqual(after.version, current.version + 2)
        XCTAssertTrue(after.reason?.contains("TT_BOARD") == true, after.reason ?? "nil")
        XCTAssertTrue(after.reason?.contains("kept for the Ia32 modules and types that use them") == true, after.reason ?? "nil")
        let sidecar = try await store.readObject(try XCTUnwrap(after.files["origin.json"]))
        XCTAssertFalse(String(decoding: sidecar, as: UTF8.self).contains(board.hex), "what stays is the x86 module's")
        XCTAssertTrue(after.withdrawn.isEmpty, "the name is free for an x86 module")
    }
}
