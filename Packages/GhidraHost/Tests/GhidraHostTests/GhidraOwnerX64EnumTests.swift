import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// What DxeCore's own code shows of names, displacements and undecoded bytes: a
/// real module, because each is an address or a body only its analysis has. Enums
/// in X64 code are cases in memory (`MemberTypeCases`). Needs Ghidra and
/// `GHIDRA_X64_MODULE`, the DxeCore image of the Legion 5 dump.
final class GhidraOwnerX64EnumTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var module: SHA256Digest!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_X64_MODULE"] else {
            throw XCTSkip("GHIDRA_X64_MODULE is not set")
        }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraOwnerX64Enum-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                               idle: 300, holder: "GhidraOwnerX64EnumTests"),
                          writer: store)
        module = SHA256Digest(data: image)
        _ = try await host.createCached(module: image, name: "DxeCore")
    }

    override func tearDown() async throws {
        if let host, let module { await host.stop(module) }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func read(_ path: String) async throws -> [String: Any] {
        let data = try await host.read(module, path)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @discardableResult
    private func post(_ path: String, _ object: [String: Any]) async throws -> [String: Any] {
        try await host.take(module)
        let data = try await host.write(module, path, body: try JSONSerialization.data(withJSONObject: object))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// The decompiler prints an address with under three bit transitions as a
    /// cast constant, whatever the datum there is called; the answer says so
    /// rather than leaving a review to wonder why the name never shows.
    func testANameTheDecompilerWillNotPrintIsSaidToBeSo() async throws {
        func transitions(_ value: UInt64) -> Int {
            var value = value, count = 0, last = value & 1
            for _ in 1..<64 {
                value >>= 1
                if value & 1 != last { count += 1; last = value & 1 }
                if value == 0 { break }
            }
            return count
        }
        let hello = try await read("/v1/hello")
        let base = try XCTUnwrap(CodeAddress(hex: hello["image_base"] as? String ?? "")).value
        let mask = base + 0x1000
        guard transitions(mask) < 3 else { throw XCTSkip("the image's base \(base) gives no mask-like address") }
        let masked = try await post("/v1/set/data", ["address": String(format: "0x%llX", mask), "name": "ProbeMasked"])
        XCTAssertEqual(masked["prints_as_constant"] as? Bool, true, "\(masked)")
        let plain = try await post("/v1/set/data", ["address": String(format: "0x%llX", mask + 0x10), "name": "ProbePlain"])
        XCTAssertNil(plain["prints_as_constant"], "\(plain)")
        let outside = try await post("/v1/set/data", ["address": "0xFED00000", "name": "ProbeOutside"])
        XCTAssertNil(outside["prints_as_constant"], "an MMIO name is not the decompiler's datum: \(outside)")
    }

    /// A field of what a register points at is not module data, though at
    /// image base 0 its displacement is an address of the module: ReadPTLen
    /// reads `[Sd + Index + 0x121C]` (SCRATCH_DATA.mPTLen), and 0x121C is
    /// CoreCleanupGcdMapEntry (issue 42abc327). A body that reads only its
    /// argument's fields depends on nothing of the module.
    func testAFieldOfARegistersPointeeIsNoModuleData() async throws {
        let instructions = try await read("/v1/disassembly/0xE2F4?limit=400")["instructions"] as? [[String: Any]] ?? []
        let field = try XCTUnwrap(instructions.first { ($0["text"] as? String ?? "").lowercased().contains("0x121c]") },
                                  "\(instructions.prefix(40))")
        try await post("/v1/library/candidate", ["items": [["address": "0xE2F4", "kind": "edk2"]]])
        let library = try await read("/v1/library")
        // Unreviewed, it is below the bar: its dependencies are listed there alike.
        let entries = (library["entries"] as? [[String: Any]] ?? []) + (library["below_bar"] as? [[String: Any]] ?? [])
        let entry = try XCTUnwrap(entries.first { ($0["address"] as? String)?.uppercased() == "0XE2F4" },
                                  "\(library.keys) \(entries.compactMap { $0["address"] })")
        XCTAssertEqual(entry["data_references"] as? [String], [], "\(field) \(entry["data_references"] ?? "none")")

        // A global the module holds, read RIP-relative, is still its data.
        let functions = try await read("/v1/functions?limit=200")["functions"] as? [[String: Any]] ?? []
        var reader: String?
        for function in functions where reader == nil {
            guard let at = function["entry"] as? String, at.uppercased() != "0XE2F4" else { continue }
            let rows = try await read("/v1/disassembly/\(at)?limit=60")["instructions"] as? [[String: Any]] ?? []
            if rows.contains(where: { row in
                let text = (row["text"] as? String ?? "").uppercased()
                let references = row["references"] as? [[String: Any]] ?? []
                // RIP-relative prints as the address it reaches: `qword ptr [0x1a3c8]`.
                return (text.contains("[RIP") || text.contains("[0X"))
                    && references.contains { $0["type"] as? String == "READ" }
            }) { reader = at }
        }
        let global = try XCTUnwrap(reader, "no function reads a global RIP-relative")
        try await post("/v1/library/candidate", ["items": [["address": global, "kind": "edk2"]]])
        let after = try await read("/v1/library")
        let rows = (after["entries"] as? [[String: Any]] ?? []) + (after["below_bar"] as? [[String: Any]] ?? [])
        let row = try XCTUnwrap(rows.first { ($0["address"] as? String)?.uppercased() == global.uppercased() })
        XCTAssertFalse((row["data_references"] as? [String] ?? []).isEmpty, "\(global): \(row)")
    }

    /// A jump into bytes nobody decoded leaves a hole in the body: the registry
    /// could keep no code for it, so the function is offered below the bar with
    /// the place named, not as an entry the store then silently fails to link
    /// (issue dc635a83: ReadPTLen's zero-fill loop at 0xE447 was bytes, and
    /// the publish stored 21 links where its dry run said 23).
    func testAJumpIntoUndecodedBytesKeepsAFunctionFromTheRegistry() async throws {
        try await post("/v1/library/candidate", ["items": [["address": "0xE2F4", "kind": "edk2"]]])
        func row() async throws -> [String: Any] {
            let library = try await read("/v1/library")
            let rows = (library["entries"] as? [[String: Any]] ?? []) + (library["below_bar"] as? [[String: Any]] ?? [])
            return try XCTUnwrap(rows.first { ($0["address"] as? String)?.uppercased() == "0XE2F4" })
        }
        let whole = try await row()
        XCTAssertFalse((whole["gaps"] as? [String] ?? []).contains { $0.hasPrefix("undecoded") }, "\(whole)")

        try await post("/v1/set/data", ["address": "0xE447", "type": "byte[21]", "clear_code": true])
        let holed = try await row()
        XCTAssertTrue((holed["gaps"] as? [String] ?? []).contains("undecoded 0xE447"), "\(holed)")
        XCTAssertNil(holed["entry"], "below the bar, not an entry: \(holed)")
        let refusal = try XCTUnwrap(GhidraHost.offerRefusal(
            [GhidraHost.LibraryShortfall(address: "0xE2F4", name: "ReadPTLen", kind: "edk2", gaps: holed["gaps"] as? [String] ?? [])], would: nil))
        XCTAssertTrue(refusal.contains("not decoded (0xE447)") && refusal.contains("ghidra_redecode"), refusal)
    }

    /// The displacement of `[RAX + RDI*0x1 + 0x121c]` is named by `operand`
    /// alone: the operand's objects hold the scale 0x1 first, and a name is
    /// never the scale's (issue b2de98c2: SCRATCH_DATA.mPTLen in ReadPTLen).
    func testANamedOperandIsItsDisplacementNotItsScale() async throws {
        let rows = try await read("/v1/disassembly/0xE2F4?limit=300")["instructions"] as? [[String: Any]] ?? []
        let store = try XCTUnwrap(rows.first { ($0["text"] as? String ?? "").lowercased().contains("*0x1 + 0x121c]") },
                                  "\(rows.map { $0["text"] ?? "" })")
        let at = try XCTUnwrap(store["address"] as? String)
        let named = try await post("/v1/set/equate", ["address": at, "operand": 0, "name": "SCRATCH_DATA_mPTLen_OFFSET",
                                                       "enum": "SCRATCH_DATA_OFFSET"])
        XCTAssertEqual(named["value"] as? String, "0x121C", "\(named)")
        XCTAssertEqual(named["operand"] as? Int, 0)
    }

    /// `[RAX + RDI*0x1 + 0x121c]` with RDI a `SCRATCH_DATA *` is a field of
    /// it, though DxeCore's own function sits at 0x121C: the C prints
    /// `Sd->mPTLen[...]`, not that function indexed (ReadPTLen, 2026-11-14).
    func testADisplacementEqualToAModuleAddressPrintsAsTheField() async throws {
        _ = try await post("/v1/type", ["library": "amd", "c": """
            typedef struct _PROBE_SCRATCH { UINT8 Head[50]; UINT16 mLeft; UINT8 Gap[4584]; \
            UINT8 mPTLen[19]; UINT8 Tail[205]; } PROBE_SCRATCH;
            """])
        _ = try await post("/v1/set/signature", [
            "address": "0xE2F4", "by": "agent", "reason": "the test's",
            "signature": "UINT16 ReadPTLen(PROBE_SCRATCH * Sd, UINT16 nn, UINT16 nbit, UINT16 Special)"])
        let c = try await read("/v1/function/0xE2F4")["c"] as? String ?? ""
        XCTAssertTrue(c.contains("Sd->mPTLen["), c)
        XCTAssertFalse(c.contains("FUN_0000121c["), c)
    }
}
