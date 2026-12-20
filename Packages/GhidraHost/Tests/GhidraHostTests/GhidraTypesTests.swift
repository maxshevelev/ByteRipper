import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The contract of `ghidra_type` (`Design/TOOL_CONTRACTS.md` §16, the cases of
/// §17): a text changes the types it defines and no other, what it does not
/// speak of stays, a refusal leaves nothing, and a change of size follows every
/// use. The shared types have tests of their own.
final class GhidraTypesTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var module: SHA256Digest!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_TYPE_MODULE"] else {
            throw XCTSkip("GHIDRA_TYPE_MODULE is not set")
        }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraTypes-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                               idle: 300, holder: "GhidraTypesTests"),
                          writer: store)
        module = SHA256Digest(data: image)
        _ = try await host.createCached(module: image, name: "Module")
        try await host.take(module)
    }

    override func tearDown() async throws {
        if let host, let module { await host.stop(module) }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - Calls

    private func read(_ path: String) async throws -> [String: Any] {
        let data = try await host.read(module, path)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @discardableResult
    private func post(_ path: String, _ object: [String: Any]) async throws -> [String: Any] {
        let data = try await host.write(module, path, body: try JSONSerialization.data(withJSONObject: object))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func define(_ c: String, _ more: [String: Any] = [:]) async throws -> [String: Any] {
        try await post("/v1/type", ["library": "amd", "c": c].merging(more) { $1 })
    }

    /// The type as the program holds it.
    private func held(_ name: String) async throws -> [String: Any]? {
        try await read("/v1/type?name=\(name)")["program"] as? [String: Any]
    }

    private func c(_ name: String) async throws -> String { try await held(name)?["c"] as? String ?? "" }

    private func writes() async throws -> Int { try await read("/v1/hello")["writes"] as? Int ?? -1 }

    private func states(_ answer: [String: Any]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (answer["definitions"] as? [[String: Any]] ?? []).compactMap { item in
            (item["name"] as? String).map { ($0, item["state"] as? String ?? "") }
        })
    }

    private func conflicts() async throws -> Int {
        (try await read("/v1/types?contains=.conflict&limit=5000")["types"] as? [[String: Any]] ?? [])
            .filter { $0["source"] as? String == "program" }.count
    }

    private func refused(_ body: [String: Any], _ code: String, file: StaticString = #filePath, line: UInt = #line) async -> String {
        do {
            let answer = try await post("/v1/type", body)
            XCTFail("taken: \(answer)", file: file, line: line)
            return ""
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.code, code, "\(error)", file: file, line: line)
            return error.message
        } catch {
            XCTFail("\(error)", file: file, line: line)
            return ""
        }
    }

    // MARK: - Defining

    /// T1, T2, T7: each definition of a text is told, and the same text again
    /// changes nothing.
    func testATextOfSeveralTypesIsToldOneByOneAndAgainChangesNothing() async throws {
        let text = """
            typedef enum _TRY_KIND { TryA = 1, TryB = 2 } TRY_KIND;
            typedef struct _TRY_HEAD { UINT32 Size; TRY_KIND Kind; } TRY_HEAD;
            typedef UINT32 TRY_WORD;
            typedef UINT32 TRY_CALL(TRY_HEAD *Head);
            typedef struct _TRY_ALL {
              TRY_HEAD Head; /* what it starts with */
              TRY_CALL *Call;
              UINT32 (*Inline)(TRY_WORD Word);
              struct _TRY_ALL *Next;
            } TRY_ALL;
            """
        let first = try await define(text)
        XCTAssertEqual(states(first), ["TRY_KIND": "new", "TRY_HEAD": "new", "TRY_WORD": "new", "TRY_CALL": "new",
                                       "TRY_ALL": "new", "TRY_ALL_Inline": "new"], "\(first)")
        XCTAssertEqual(first["name"] as? String, "TRY_ALL")
        XCTAssertEqual(first["comments_from_c"] as? Int, 1)
        let before = try await writes()
        let again = try await define(text)
        XCTAssertEqual(again["unchanged"] as? Bool, true, "\(again)")
        XCTAssertEqual(Set(states(again).values), ["unchanged"], "\(again)")
        let after = try await writes()
        XCTAssertEqual(after, before)
        // One member's type changed: that type and what holds it by its layout.
        let wider = try await define(text.replacingOccurrences(of: "typedef UINT32 TRY_WORD;", with: "typedef UINT64 TRY_WORD;"))
        XCTAssertEqual(states(wider)["TRY_WORD"], "changed", "\(wider)")
        XCTAssertEqual(states(wider)["TRY_HEAD"], "unchanged", "\(wider)")
        let left = try await conflicts()
        XCTAssertEqual(left, 0)
    }

    /// T3: the comments, the description, an enum's width.
    func testWhatTheNewTextDoesNotSayIsKept() async throws {
        _ = try await define("typedef struct _TRY_KEEP { UINT32 A; UINT32 B; UINT32 Gone; } TRY_KEEP;",
                             ["description": "What it is.", "comments": ["A": "of A", "Gone": "of Gone"]])
        let grown = try await define("typedef struct _TRY_KEEP { UINT32 A; UINT32 B; UINT32 C; UINT32 D; } TRY_KEEP;")
        XCTAssertEqual(grown["comments_kept"] as? Int, 1, "\(grown)")
        XCTAssertEqual((grown["not_kept"] as? [[String: Any]])?.first?["member"] as? String, "Gone", "\(grown)")
        let now = try await held("TRY_KEEP")
        XCTAssertEqual(now?["description"] as? String, "What it is.", "\(String(describing: now))")
        let text = try await c("TRY_KEEP")
        XCTAssertTrue(text.contains("of A"), text)
        // An empty comment takes one away, and the same call again is no write.
        _ = try await post("/v1/type", ["name": "TRY_KEEP", "comments": ["A": ""]])
        let bare = try await c("TRY_KEEP")
        XCTAssertFalse(bare.contains("of A"), bare)
        let before = try await writes()
        _ = try await post("/v1/type", ["name": "TRY_KEEP", "description": "What it is.", "comments": ["A": ""]])
        let after = try await writes()
        XCTAssertEqual(after, before)

        _ = try await define("typedef enum _TRY_NARROW { NarrowA = 1 } TRY_NARROW;", ["size": 1])
        _ = try await define("typedef enum _TRY_NARROW { NarrowA = 1, NarrowB = 2 } TRY_NARROW;")
        let narrow = try await held("TRY_NARROW")
        XCTAssertEqual(narrow?["size"] as? Int, 1, "\(String(describing: narrow))")
        _ = await refused(["c": "typedef enum _TRY_NARROW { NarrowA = 1, NarrowB = 0x1234 } TRY_NARROW;"], "invalid")
        let still = try await c("TRY_NARROW")
        XCTAssertFalse(still.contains("1234"), still)
    }

    /// T1, T2: a text with an error after a good type leaves nothing, and a name
    /// nobody holds is `unknown_type`.
    func testATextThatFailsLeavesNothing() async throws {
        let before = try await writes()
        let said = await refused(["c": "typedef struct _TRY_GOOD { UINT32 A; } TRY_GOOD; typedef struct _TRY_BAD { NO_SUCH_TYPE B; } TRY_BAD;"],
                                 "unknown_type")
        XCTAssertTrue(said.contains("NO_SUCH_TYPE"), said)
        _ = await refused(["c": "typedef struct _TRY_GOOD { UINT32 A; } TRY_GOOD; this is not C"], "invalid")
        _ = await refused(["c": "typedef TRY_GOOD * TRY_GOOD;"], "invalid")
        let good = try await held("TRY_GOOD")
        XCTAssertNil(good)
        _ = try await define("typedef struct _TRY_GOOD { UINT32 A; } TRY_GOOD;")
        let itself = await refused(["c": "typedef TRY_GOOD * TRY_GOOD;"], "invalid")
        XCTAssertTrue(itself.contains("itself"), itself)
        _ = await refused(["c": "typedef UINT32 X;", "take_shared": true, "name": "X"], "invalid")
        let after = try await writes()
        XCTAssertEqual(after, before + 1)
    }

    /// T2: a type the text only names stays as it is, its comments with it, also
    /// where the text points at it by its tag.
    func testATypeOnlyNamedStaysAsItIs() async throws {
        _ = try await define("typedef struct _TRY_NAMED { UINT32 A; UINT32 B; } TRY_NAMED;",
                             ["description": "Named.", "comments": ["A": "of A"]])
        let before = try await held("TRY_NAMED")
        let outer = try await define("typedef struct _TRY_OUTER { TRY_NAMED In; struct _TRY_NAMED *By; EFI_GUID Guid; } TRY_OUTER;")
        XCTAssertEqual(states(outer), ["TRY_OUTER": "new"], "\(outer)")
        let after = try await held("TRY_NAMED")
        XCTAssertEqual(before as NSDictionary?, after as NSDictionary?)
        let left = try await conflicts()
        XCTAssertEqual(left, 0)
    }

    /// T1: two texts with inline types each keep their own. The parser numbers
    /// a nested structure and a callback from one in every text.
    func testInlineTypesOfTwoTextsAreTwoTypes() async throws {
        _ = try await define("""
            typedef struct _TRY_ONE { struct { UINT32 First; } In; union { UINT32 Word; UINT8 Byte; };
              UINT32 (*Table[2])(UINT32 One); enum { OneA = 1 } Mode; } TRY_ONE;
            """)
        let one = try await c("TRY_ONE")
        _ = try await define("""
            typedef struct _TRY_TWO { struct { UINT64 Other; UINT64 More; } In; union { UINT64 Wide; };
              UINT64 (*Table[2])(UINT64 Two, UINT32 (*Back)(UINT8 X)); enum { TwoA = 2 } Mode; } TRY_TWO;
            """)
        let still = try await c("TRY_ONE")
        XCTAssertEqual(still, one)
        let in1 = try await held("TRY_ONE_In"), in2 = try await held("TRY_TWO_In")
        XCTAssertEqual(in1?["size"] as? Int, 4, "\(String(describing: in1))")
        XCTAssertEqual(in2?["size"] as? Int, 16, "\(String(describing: in2))")
        let table = try await c("TRY_TWO_Table")
        XCTAssertTrue(table.contains("TRY_TWO_Table_Back"), table)
        for made in ["_struct_", "_union_", "_func_"] {
            XCTAssertFalse(one.contains(made), one)
        }
    }

    /// T1: an EDK2 type defined this review's way takes the place of the one
    /// the program took from the archive; no second one stands beside it.
    func testAnArchivesTypeDefinedAgainIsReplaced() async throws {
        _ = try await define("typedef struct _TRY_HOB { EFI_HOB_GENERIC_HEADER Header; } TRY_HOB;")
        let answer = try await define("typedef struct _EFI_HOB_GENERIC_HEADER { UINT16 Kind; UINT16 Length; UINT32 Own; UINT32 More; } EFI_HOB_GENERIC_HEADER;")
        XCTAssertEqual(states(answer), ["EFI_HOB_GENERIC_HEADER": "changed"], "\(answer)")
        XCTAssertEqual(answer["edk2_replaced"] as? [String], ["EFI_HOB_GENERIC_HEADER"], "\(answer)")
        let hob = try await held("TRY_HOB")
        XCTAssertEqual(hob?["size"] as? Int, 12, "\(String(describing: hob))")
        let listed = try await read("/v1/types?contains=EFI_HOB_GENERIC_HEADER&limit=100")["types"] as? [[String: Any]] ?? []
        let named = listed.filter { $0["name"] as? String == "EFI_HOB_GENERIC_HEADER" && $0["source"] as? String == "program" }
        XCTAssertEqual(named.count, 1, "\(listed)")
        // A type EDK2 makes of it comes in over the review's.
        _ = try await define("typedef struct _TRY_HOB2 { EFI_HOB_GUID_TYPE Guid; } TRY_HOB2;")
        let left = try await conflicts()
        XCTAssertEqual(left, 0)
    }

    /// A renamed member leaves no type named after the old one, and two
    /// members whose names come out alike, `A_B_C`, are two types.
    func testANestedTypesNameFollowsItsMemberAndIsItsAlone() async throws {
        _ = try await define("typedef struct _TRY_N { struct { UINT32 A; } B_C; } TRY_N;")
        _ = try await define("typedef struct _TRY_N_B { struct { UINT64 Z; } C; } TRY_N_B;")
        let first = try await held("TRY_N"), second = try await held("TRY_N_B")
        XCTAssertEqual(first?["size"] as? Int, 4, "\(String(describing: first))")
        XCTAssertEqual(second?["size"] as? Int, 8, "\(String(describing: second))")
        let again = try await define("typedef struct _TRY_N_B { struct { UINT64 Z; } C; } TRY_N_B;")
        XCTAssertEqual(again["unchanged"] as? Bool, true, "\(again)")

        _ = try await define("typedef struct _TRY_R { UINT32 (*Old)(UINT32 X); } TRY_R;")
        _ = try await define("typedef struct _TRY_R { UINT32 (*Fresh)(UINT32 X); } TRY_R;")
        let fresh = try await held("TRY_R_Fresh"), old = try await held("TRY_R_Old")
        XCTAssertNotNil(fresh)
        XCTAssertNil(old, "\(String(describing: old))")
    }

    /// Bits the C leaves without a name print without one, at their place, and
    /// the printed C defines the same type again.
    func testUnnamedBitsPrintWithoutAName() async throws {
        for (name, members, bit) in [
            ("TRY_UN", "UINT32 F:3; UINT32 :10; UINT32 G:3;", 13), ("TRY_UN0", "UINT8 F:3; UINT8 :0; UINT8 G:4;", 0),
            ("TRY_UNL", "UINT16 :9; UINT16 G:3;", 9),
        ] {
            _ = try await define("typedef struct _\(name) { \(members) } \(name);")
            let held = try await held(name)
            let field = (held?["fields"] as? [[String: Any]] ?? []).first { $0["name"] as? String == "G" }
            let offset = Int((field?["offset"] as? String ?? "0x0").dropFirst(2), radix: 16) ?? -1
            XCTAssertEqual((name == "TRY_UN0" ? 0 : offset * 8) + (field?["bit_offset"] as? Int ?? -99), bit, "\(String(describing: held))")
            let printed = try XCTUnwrap(held?["c"] as? String)
            XCTAssertFalse(printed.contains("field"), printed)
            let back = try await define(printed)
            XCTAssertEqual(back["unchanged"] as? Bool, true, "\(printed): \(back)")
        }
    }

    /// A name that was a structure becomes a typedef, and its uses follow.
    func testANameMayBecomeAnotherKind() async throws {
        _ = try await define("typedef struct TRY_SWAP { UINT32 A; } TRY_SWAP;")
        _ = try await define("typedef struct _TRY_SWAPPED { TRY_SWAP In; } TRY_SWAPPED;")
        _ = try await define("typedef UINT64 TRY_SWAP;")
        let outer = try await held("TRY_SWAPPED")
        XCTAssertEqual(outer?["size"] as? Int, 8, "\(String(describing: outer))")
        XCTAssertTrue((outer?["c"] as? String ?? "").contains("TRY_SWAP"), "\(String(describing: outer))")
    }

    // MARK: - Uses

    /// T5: a datum follows its type's size, the structures around it are told,
    /// and one with no room is refused with what stands there. T6: a type in
    /// use is not deleted.
    func testEveryUseFollowsAChangeOfSize() async throws {
        _ = try await define("typedef struct _TRY_SIZED { UINT32 A; UINT32 B; } TRY_SIZED;")
        _ = try await define("typedef struct _TRY_AROUND { TRY_SIZED In; UINT32 After; } TRY_AROUND;")
        let data = try await read("/v1/data?limit=2000")["data"] as? [[String: Any]] ?? []
        let free = try await freeRange(of: 64, data)
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16, uppercase: true) }
        _ = try await post("/v1/set/data", ["address": hex(free), "type": "TRY_SIZED", "name": "gTrySized"])
        _ = try await post("/v1/set/data", ["address": hex(free + 16), "type": "UINT32", "name": "gTryNext"])

        let grown = try await define("typedef struct _TRY_SIZED { UINT32 A; UINT32 B; UINT32 C; } TRY_SIZED;")
        let resized = try XCTUnwrap(grown["resized"] as? [String: Any], "\(grown)")
        let datum = (resized["data"] as? [[String: Any]])?.first
        XCTAssertEqual(datum?["name"] as? String, "gTrySized", "\(resized)")
        XCTAssertEqual(datum?["now"] as? Int, 12, "\(resized)")
        XCTAssertTrue((resized["structures"] as? [[String: Any]] ?? []).contains { $0["name"] as? String == "TRY_AROUND" },
                      "\(resized)")
        let before = try await writes()
        let said = await refused(["c": "typedef struct _TRY_SIZED { UINT32 A[8]; } TRY_SIZED;"], "overlap")
        XCTAssertTrue(said.contains("gTryNext"), said)
        let size = try await held("TRY_SIZED")
        XCTAssertEqual(size?["size"] as? Int, 12, "\(String(describing: size))")
        let after = try await writes()
        XCTAssertEqual(after, before)
        let smaller = try await define("typedef struct _TRY_SIZED { UINT32 A; } TRY_SIZED;")
        XCTAssertNotNil(smaller["resized"], "\(smaller)")

        do {
            _ = try await post("/v1/type", ["name": "TRY_SIZED", "delete": true])
            XCTFail("deleted in use")
        } catch { XCTAssertTrue("\(error)".contains("still used"), "\(error)") }
    }

    /// Undefined bytes of the module long enough to lay data on.
    private func freeRange(of length: Int, _ data: [[String: Any]]) async throws -> UInt64 {
        let gaps = try await read("/v1/gaps?limit=200")
        for gap in gaps["gaps"] as? [[String: Any]] ?? [] {
            guard let text = gap["start"] as? String, let start = UInt64(text.dropFirst(2), radix: 16),
                  let size = gap["size"] as? Int, size > length + 16 else { continue }
            return (start + 15) & ~15
        }
        throw XCTSkip("no free bytes: \(gaps)")
    }
}
