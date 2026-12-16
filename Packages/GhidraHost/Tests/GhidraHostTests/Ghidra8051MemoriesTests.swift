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
        try await post("/v1/type", ["c": "typedef struct _SENSOR { UINT8 A; UINT8 B; } SENSOR_xdata_ptr;"])
        let own = try await post("/v1/set/signature", ["address": entry, "signature": "void Probe(SENSOR_xdata_ptr *P)"])
        XCTAssertEqual(parameters(own).first?["type"] as? String, "SENSOR_xdata_ptr *", "\(own)")
        do {
            let answer = try await post("/v1/set/signature", ["address": entry, "signature": "void Probe(NoSuch_xdata_ptr P)"])
            XCTFail("taken: \(answer)")
        } catch {
            XCTAssertTrue("\(error)".contains("NoSuch_xdata_ptr"), "\(error)")
        }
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
