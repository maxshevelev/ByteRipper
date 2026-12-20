import CodeAnalysis
import ECImage
import Foundation
import XCTest
@testable import GhidraHost

/// Which memory of an 8051 a pointer points into (`Design/TOOL_CONTRACTS.md`
/// §15.1): Keil's word in a signature, for a variable and for a datum, and what
/// the C then prints. `GHIDRA_8051_MODULE` names the Getac V110's IT5571 image;
/// skipped otherwise.
final class Ghidra8051MemoriesTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var module: SHA256Digest!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_8051_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_8051_MODULE names no 8051 EC image")
        }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let firmware = try ECFirmware(slice: image)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Ghidra8051Memories-\(UUID().uuidString)", isDirectory: true)
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                               idle: 300, holder: "Ghidra8051MemoriesTests"),
                          writer: try ContentStore(root: directory.appendingPathComponent("store")))
        module = GhidraHost.moduleDigest(of: firmware.image)
        _ = try await host.createCached(module: image, name: firmware.moduleName, source: .init(document: "dump", node: "0"))
        try await host.take(module)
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
        let data = try await host.write(module, path, body: try JSONSerialization.data(withJSONObject: object))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func parameters(_ answer: [String: Any]) -> [[String: Any]] {
        (answer["after"] as? [String: Any])?["parameters"] as? [[String: Any]] ?? []
    }

    /// Issue aa813f60: `KbcQueueSlotAddr` takes an XDATA address in DPTR, and
    /// its caller printed a code label in the place of `gKbcAnswerCount`.
    func testACallerPrintsTheVariableInXDATA() async throws {
        let slot = "0x1702"
        try await post("/v1/set/data", ["address": "0xF0004B", "name": "gKbcAnswerCount"])
        func callers() async throws -> String {
            let refs = try await read("/v1/xrefs?to=\(slot)")["references"] as? [[String: Any]] ?? []
            var text = ""
            for at in Set(refs.compactMap { $0["from"] as? String }) {
                text += (try? await read("/v1/function/\(at)"))?["c"] as? String ?? ""
            }
            return text
        }
        let places: [String: Any] = ["storage": ["DPTR:2"], "return_storage": "DPTR:2"]
        try await post("/v1/set/signature", ["address": slot, "signature": "byte *KbcQueueSlotAddr(byte *IndexVar)"]
            .merging(places) { $1 })
        let plain = try await callers()
        XCTAssertFalse(plain.contains("KbcQueueSlotAddr(&gKbcAnswerCount)"), plain)
        let signed = try await post("/v1/set/signature",
            ["address": slot, "signature": "byte xdata *KbcQueueSlotAddr(byte xdata *IndexVar)"].merging(places) { $1 })
        XCTAssertEqual(parameters(signed).first?["points_into"] as? String, "xdata", "\(signed)")
        XCTAssertEqual((signed["after"] as? [String: Any])?["return_points_into"] as? String, "xdata", "\(signed)")
        XCTAssertEqual(((signed["before"] as? [String: Any])?["parameters"] as? [[String: Any]])?.first?["points_into"] as? String,
                       "code", "a pointer without a word is said to point into code")
        let printed = try await callers()
        print("CALLERS OF KbcQueueSlotAddr\n\(printed)")
        XCTAssertTrue(printed.contains("KbcQueueSlotAddr(&gKbcAnswerCount)"), printed)
        let type = try await read("/v1/type?name=byte_xdata_ptr")["program"] as? [String: Any]
        XCTAssertEqual(type?["c"] as? String, "typedef byte xdata * byte_xdata_ptr;", "\(type ?? [:])")
    }

    func testEachWordHasItsMemoryAndSize() async throws {
        let entry = "0x1898D"
        func sign(_ parameter: String) async throws -> [String: Any] {
            let signed = try await post("/v1/set/signature", ["address": entry, "signature": "void Probe(\(parameter))"])
            return try XCTUnwrap(parameters(signed).first)
        }
        for (text, type, place, into) in [
            ("UINT8 xdata *P", "UINT8_xdata_ptr", "R6R7:2", "xdata"),
            ("UINT16 idata *P", "UINT16_idata_ptr", "R7:1", "idata"),
            ("UINT16 data *P", "UINT16_idata_ptr", "R7:1", "idata"),
            ("UINT8 code *P", "UINT8 *", "R6R7:2", "code"),
            ("CONST UINT8 xdata *P", "UINT8_xdata_ptr", "R6R7:2", "xdata"),
            ("unsigned char xdata *P", "uchar_xdata_ptr", "R6R7:2", "xdata"),
            ("VOID xdata *P", "void_xdata_ptr", "R6R7:2", "xdata"),
            ("UINT8 xdata * idata *P", "UINT8_xdata_ptr_idata_ptr", "R7:1", "idata"),
            ("UINT8 code * xdata *P", "UINT8_ptr_xdata_ptr", "R6R7:2", "xdata"),
            // As a registry entry's signature carries it, into a program without the type.
            ("UINT32_xdata_ptr P", "UINT32_xdata_ptr", "R6R7:2", "xdata")] {
            let parameter = try await sign(text)
            XCTAssertEqual(parameter["type"] as? String, type, text)
            XCTAssertEqual(parameter["storage"] as? String, place, text)
            XCTAssertEqual(parameter["points_into"] as? String, into, text)
        }
        do {
            let answer = try await sign("UINT8 pdata *P")
            XCTFail("taken: \(answer)")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.code, "no_such_memory", "\(error)")
        }
    }

    /// A type of the reviewer's own whose name ends alike is that type, and one
    /// held in another category is not made a second time.
    func testANameThatEndsAlikeIsTheReviewersOwn() async throws {
        let entry = "0x1898D"
        try await post("/v1/type", ["library": "ite", "c": "typedef struct _SENSOR { UINT8 A; UINT8 B; } SENSOR_xdata_ptr;"])
        let own = try await post("/v1/set/signature", ["address": entry, "signature": "void Probe(SENSOR_xdata_ptr *P)"])
        XCTAssertEqual(parameters(own).first?["type"] as? String, "SENSOR_xdata_ptr *", "\(own)")
        do {
            let answer = try await post("/v1/set/signature", ["address": entry, "signature": "void Probe(NoSuch_xdata_ptr P)"])
            XCTFail("taken: \(answer)")
        } catch {
            XCTAssertTrue("\(error)".contains("NoSuch_xdata_ptr"), "\(error)")
        }
    }

    /// §15.1 in `ghidra_type`: the words stand in a structure and a typedef, the
    /// structure may point at itself, the C as printed defines the same types,
    /// and two types that differ in the word alone are two.
    func testATypeSaysItsPointersMemories() async throws {
        let text = """
            #pragma pack(1)
            typedef UINT8 TRY_KIND;
            typedef struct _TRY_NODE {
              TRY_KIND Kind; /* not a BYTE xdata * */
              struct _TRY_NODE xdata *Next;
              UINT8 idata *Slot;
              UINT8 code *Text;
            } TRY_NODE;
            #pragma pack()
            typedef TRY_NODE xdata *TRY_NODE_AT;
            """
        let made = try await post("/v1/type", ["library": "ite", "c": text])
        XCTAssertEqual(made["points_into"] as? String, "xdata", "\(made)")
        let held = try await read("/v1/type?name=TRY_NODE")["program"] as? [String: Any]
        XCTAssertEqual(held?["size"] as? Int, 6, "1 + 2 + 1 + 2: \(String(describing: held))")
        let c = try XCTUnwrap(held?["c"] as? String)
        XCTAssertTrue(c.contains("xdata") && c.contains("idata") && c.contains("not a BYTE xdata *"), c)
        let again = try await post("/v1/type", ["library": "ite", "c": text])
        XCTAssertEqual(again["unchanged"] as? Bool, true, "\(again)")

        let pointer = try await read("/v1/type?name=UINT8_idata_ptr")["program"] as? [String: Any]
        let printed = try XCTUnwrap(pointer?["c"] as? String, "\(String(describing: pointer))")
        let back = try await post("/v1/type", ["library": "ite", "c": printed])
        XCTAssertEqual(back["unchanged"] as? Bool, true, "\(printed): \(back)")
        let structure = try await post("/v1/type", ["library": "ite", "c": "#pragma pack(1)\n" + c])
        XCTAssertEqual(structure["unchanged"] as? Bool, true, "\(c): \(structure)")

        // Bit fields, laid from the least significant bit each time.
        let bits = "typedef struct _TRY_BITS { UINT8 Low:1; UINT8 Mid:3; UINT8 High:4; UINT8 Next; } TRY_BITS;"
        _ = try await post("/v1/type", ["library": "ite", "c": bits])
        let bitsAgain = try await post("/v1/type", ["library": "ite", "c": bits])
        XCTAssertEqual(bitsAgain["unchanged"] as? Bool, true, "\(bitsAgain)")
        let bitsHeld = try await read("/v1/type?name=TRY_BITS")["program"] as? [String: Any]
        let bitsPrinted = try XCTUnwrap(bitsHeld?["c"] as? String)
        let bitsBack = try await post("/v1/type", ["library": "ite", "c": bitsPrinted])
        XCTAssertEqual(bitsBack["unchanged"] as? Bool, true, "\(bitsPrinted): \(bitsBack)")

        // Fields of two bytes at an odd offset, and two units of one byte. Each
        // field's lowest bit, counted from its unit's, over the bytes given.
        for (name, members, expected) in [
            ("TRY_ODD", "UINT8 A; UINT16 F:3; UINT16 G:13; UINT8 Z;", ["F": (3, 0), "G": (3, 3)]),
            ("TRY_THREE", "UINT8 A; UINT16 F:4; UINT16 G:4; UINT16 H:8;", ["F": (3, 0), "G": (3, 4), "H": (3, 8)]),
            ("TRY_PART", "UINT8 A; UINT16 F:3; UINT16 G:2; UINT8 Z;", ["F": (2, 0), "G": (2, 3)]),
            // One unit of nine bits; then a full unit and one not filled.
            ("TRY_NINE", "UINT8 A; UINT16 F:3; UINT16 G:2; UINT16 H:4;", ["F": (3, 0), "G": (3, 3), "H": (3, 5)]),
            ("TRY_NEXT", "UINT8 A; UINT16 F:3; UINT16 G:13; UINT16 H:4;", ["F": (3, 0), "G": (3, 3), "H": (4, 0)]),
            ("TRY_BYTE", "UINT8 A; UINT16 F:3; UINT16 G:13; UINT16 H:2; UINT16 I:6;",
             ["F": (3, 0), "G": (3, 3), "H": (4, 0), "I": (4, 2)]),
            // Bits without a name: between, first, filling a unit, and `: 0`.
            ("TRY_GAP", "UINT8 F:1; UINT8 :2; UINT8 G:3;", ["F": (1, 0), "G": (1, 3)]),
            ("TRY_LEAD", "UINT8 A; UINT16 :9; UINT16 F:3;", ["F": (3, 9)]),
            ("TRY_MID", "UINT8 A; UINT16 F:3; UINT16 :10; UINT16 G:3;", ["F": (3, 0), "G": (3, 13)]),
            ("TRY_FILL", "UINT8 F:3; UINT8 :5; UINT8 G:4;", ["F": (1, 0), "G": (2, 0)]),
            ("TRY_ZERO", "UINT8 F:3; UINT8 :0; UINT8 G:4; UINT8 Z;", ["F": (1, 0), "G": (2, 0)]),
            ("TRY_WORD0", "UINT16 F:3; UINT16 :0; UINT16 G:4; UINT8 Z;", ["F": (2, 0), "G": (3, 0)]),
            ("TRY_ZEROS", "UINT8 :0; UINT8 F:3; UINT8 :0; UINT8 :0; UINT8 G:4; UINT8 :0;", ["F": (1, 0), "G": (2, 0)]),
            ("TRY_SIGNS", "INT8 F:3; BOOLEAN G:1; UINT8 H:4;", ["F": (1, 0), "G": (1, 3), "H": (1, 4)]),
            ("TRY_TAIL", "UINT8 F:3; UINT8 :2;", ["F": (1, 0)]),
            ("TRY_PAIR", "UINT8 A:1; UINT8 B:7; UINT8 C:2; UINT8 D:6;", ["A": (1, 0), "B": (1, 1), "C": (2, 0), "D": (2, 2)]),
        ] {
            let text = "#pragma pack(1)\ntypedef struct _\(name) { \(members) } \(name);"
            _ = try await post("/v1/type", ["library": "ite", "c": text])
            let held = try await read("/v1/type?name=\(name)")["program"] as? [String: Any]
            let fields = try XCTUnwrap(held?["fields"] as? [[String: Any]])
            for (field, place) in expected {
                let said = try XCTUnwrap(fields.first { $0["name"] as? String == field }, "\(fields)")
                let offset = try XCTUnwrap(Int((said["offset"] as? String ?? "").dropFirst(2), radix: 16))
                let end = offset + (said["size"] as? Int ?? 0)
                XCTAssertEqual((place.0 - end) * 8 + (said["bit_offset"] as? Int ?? -99), place.1, "\(name).\(field): \(fields)")
            }
            let printed = try XCTUnwrap(held?["c"] as? String)
            XCTAssertFalse(printed.contains("field"), "a name made up: \(printed)")
            let back = try await post("/v1/type", ["library": "ite", "c": "#pragma pack(1)\n" + printed])
            XCTAssertEqual(back["unchanged"] as? Bool, true, "\(printed): \(back)")
        }

        // Many fields and no unit to fit them in: answered, not tried for ever.
        let many = (0..<64).map { "UINT8 M\($0):1;" }.joined(separator: " ")
        for text in ["typedef struct _TRY_MANY { \(many) } TRY_MANY;", "typedef struct _TRY_MANY1 { UINT8 :3; \(many) } TRY_MANY1;"] {
            _ = try await post("/v1/type", ["library": "ite", "c": text])
            let again = try await post("/v1/type", ["library": "ite", "c": text])
            XCTAssertEqual(again["unchanged"] as? Bool, true, "\(again)")
        }
        // A union's field, and a structure of bits inside one, as registers are written.
        let register = "typedef union _TRY_REG { UINT8 All; struct { UINT8 Low:3; UINT8 :1; UINT8 High:4; } Bits; } TRY_REG;"
        _ = try await post("/v1/type", ["library": "ite", "c": register])
        let inner = try await read("/v1/type?name=TRY_REG_Bits")["program"] as? [String: Any]
        let lowest = (inner?["fields"] as? [[String: Any]] ?? []).first { $0["name"] as? String == "Low" }
        XCTAssertEqual(lowest?["bit_offset"] as? Int, 0, "\(String(describing: inner))")
        for (text, said) in [
            ("typedef union _TRY_UBITS { UINT8 All; UINT8 Low:3; } TRY_UBITS;", "structure inside the union"),
            ("typedef struct _TRY_MIX { UINT16 F:3; UINT8 G:2; } TRY_MIX;", "different sizes"),
        ] {
            do {
                let answer = try await post("/v1/type", ["library": "ite", "c": text])
                XCTFail("taken: \(answer)")
            } catch { XCTAssertTrue("\(error)".contains(said), "\(error)") }
        }

        // Packed, the parser runs a field over its unit's end, which Keil does
        // not: refused rather than laid out some other way.
        do {
            let answer = try await post("/v1/type", ["library": "ite", "c": "#pragma pack(1)\ntypedef struct _TRY_ROOM { UINT16 F:9; UINT16 G:9; } TRY_ROOM;"])
            XCTFail("taken: \(answer)")
        } catch { XCTAssertTrue("\(error)".contains("crosses its unit"), "\(error)") }

        _ = try await post("/v1/type", ["library": "ite", "c": "typedef UINT8 xdata *TRY_AT;"])
        let code = try await post("/v1/type", ["library": "ite", "c": "typedef UINT8 *TRY_AT;"])
        XCTAssertEqual(code["unchanged"] as? Bool, false, "\(code)")
        XCTAssertEqual(code["points_into"] as? String, "code", "\(code)")
        do {
            let answer = try await post("/v1/type", ["library": "ite", "c": "typedef struct _TRY_P { UINT8 pdata *P; } TRY_P;"])
            XCTFail("taken: \(answer)")
        } catch { XCTAssertTrue("\(error)".contains("pdata"), "\(error)") }
    }

    func testAVariableAndADatumTakeTheWord() async throws {
        let entry = "0x1898D"
        try await post("/v1/set/signature", ["address": entry, "signature": "void Probe(UINT16 Address)"])
        let typed = try await post("/v1/rename/variable", ["function": entry, "ordinal": 0, "type": "UINT8 xdata *"])
        XCTAssertEqual(typed["type"] as? String, "UINT8_xdata_ptr", "\(typed)")
        XCTAssertEqual(typed["points_into"] as? String, "xdata", "\(typed)")
        let datum = try await post("/v1/set/data", ["address": "0xF00100", "name": "gQueueHead", "type": "UINT8 xdata *"])
        XCTAssertEqual(datum["type"] as? String, "UINT8_xdata_ptr", "\(datum)")
        XCTAssertEqual(datum["points_into"] as? String, "xdata", "\(datum)")
        let table = try await post("/v1/set/data", ["address": "0xF00110", "name": "gQueues", "type": "UINT8 xdata *[4]"])
        XCTAssertEqual(table["type"] as? String, "UINT8_xdata_ptr[4]", "\(table)")
    }
}
