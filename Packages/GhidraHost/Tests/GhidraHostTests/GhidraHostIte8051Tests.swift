import CodeAnalysis
import ECImage
import Foundation
import XCTest
@testable import GhidraHost

/// An 8051-core ITE EC image (family `ite-8051`) is made into a module whose
/// banked code reads as one program: every bank's functions at their offsets
/// in the image, and a call across banks a call of its target through the
/// far-call thunk. Run with `GHIDRA_8051_MODULE` naming such an image (the
/// Getac V110's IT5571, `ITE EC-V14.4`); skipped otherwise.
final class GhidraHostIte8051Tests: XCTestCase {
    private var directory: URL!

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testBanksReadAsOneProgramAddressedByImageOffset() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_8051_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_8051_MODULE names no 8051 EC image")
        }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let firmware = try ECFirmware(slice: image)
        XCTAssertEqual(firmware.family, .ite8051)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostIte8051Tests-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostIte8051Tests"), writer: store)
        let module = GhidraHost.moduleDigest(of: firmware.image)
        let state = try await host.createCached(module: image, name: firmware.moduleName, source: .init(document: "dump", node: "0"))
        defer { Task { await host.stop(module) } }
        XCTAssertEqual(state.module.kind, "EC")
        XCTAssertEqual(state.module.ec?.family, "ite-8051")
        XCTAssertEqual(state.madeWith.passes, ["ApplyIte8051.java"])
        try await host.take(module)

        // Its types go into the 8051's own archive, never into an x86 one.
        _ = try await host.write(module, "/v1/type", body: try JSONSerialization.data(
            withJSONObject: ["library": "ite", "c": "typedef enum _TT_BANK { TtBank0 = 0, TtBank1 = 1 } TT_BANK;"]))
        let published = try await host.publish(module, by: "agent")
        XCTAssertEqual(try store.typeArchive(bits: "I8051")?.versions.count, 1)
        XCTAssertNil(try store.typeArchive(bits: "Ia32"))
        let code = try store.artifact(for: published.manifest)
        let byEntry = Dictionary(code.functions.map { ($0.entry.value, $0) }, uniquingKeysWith: { a, _ in a })

        // Functions in every bank, at their offsets in the image.
        let banking = try XCTUnwrap(ECChipFamily.ite8051.banking)
        for bank in 0..<banking.bankCount(imageSize: firmware.image.count) {
            let range = banking.offset(bank: bank, address: 0x8000)..<banking.offset(bank: bank, address: 0x10000)
            XCTAssertTrue(code.functions.contains { range.contains($0.entry.value) }, "no function in bank \(bank)")
        }
        // The bank switch and its restore tail.
        XCTAssertEqual(byEntry[0x2E28]?.name, "?B_SWITCH2")
        XCTAssertEqual(byEntry[0x2E32]?.name, "?B_RESTORE2")

        // A far-call entry is a thunk of its target in the bank: the table
        // entry at 0x2E62 is `MOV DPTR,#0xBC74; LJMP ?B_SWITCH2`.
        let target = banking.offset(bank: 2, address: 0xBC74)
        let thunk = try XCTUnwrap(byEntry[0x2E62])
        XCTAssertTrue(thunk.thunk)
        XCTAssertNotNil(byEntry[target], "no function at bank 2's 0xBC74 (0x\(String(target, radix: 16)))")

        // A caller of a far entry calls it by the target's name.
        let caller = try XCTUnwrap(code.functions.first { function in
            !function.thunk && function.callees.contains { byEntry[$0.value]?.thunk == true }
        })
        let c = try XCTUnwrap(caller.c)
        let named = caller.callees.compactMap { byEntry[$0.value] }.filter(\.thunk).map(\.name)
        XCTAssertTrue(named.contains { c.contains($0) }, c)

        // An XDATA register reads by its name.
        XCTAssertTrue(code.functions.contains { ($0.c ?? "").contains("KBHISR") || ($0.c ?? "").contains("PM1STS") },
                      "no KBC or PMC register named in the C")

        // A Keil switch: bank 0's `LCALL ?C?CCASE` at 0xE028 (the PMC2
        // command 0x45's subcommands) is a switch, and its targets — 0xE036
        // among them — are code of the function around it.
        XCTAssertEqual(byEntry[0x4FD5]?.name, "?C?CCASE")
        XCTAssertEqual(byEntry[0x4FFB]?.name, "?C?ICASE")
        let switching = try XCTUnwrap(code.functions.first { function in
            function.entry.value <= 0xE028 && (function.c ?? "").contains("switch")
                && function.callees.isEmpty == false && function.entry.value > 0xD000
                && code.functions.allSatisfy { other in other.entry.value <= function.entry.value || other.entry.value > 0xE028 }
        }, "no function with a switch around 0xE028")
        XCTAssertTrue((switching.c ?? "").contains("switch"), switching.c ?? "")
        // Its cases are its table's values (keil-cases-1): rows of a target and
        // a value up to a row of two zero bytes and the default.
        let bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
        var row = 0xE028 + 3, values: Set<UInt8> = []
        while bytes[row] != 0 || bytes[row + 1] != 0 { values.insert(bytes[row + 2]); row += 3 }
        XCTAssertGreaterThan(values.count, 1)
        for value in values {
            XCTAssertTrue((switching.c ?? "").contains("case \(value <= 10 ? String(value) : "0x" + String(value, radix: 16)):"),
                          "\(value): \(switching.c ?? "")")
        }
        let unlabelled = code.functions.filter { ($0.c ?? "").contains("0xbad1abe1") }.map(\.entry)
        XCTAssertEqual(unlabelled, [], "a case without its value")

        // A second run changes nothing.
        let again = try JSONSerialization.jsonObject(with: try await host.ecReapply(module, holder: nil)) as? [String: Any]
        XCTAssertEqual((again?["keil_case_sites"] as? [Any])?.count, 16)
        XCTAssertNil(again?["keil_case_functions_removed"], "\(again ?? [:])")
        XCTAssertNil(again?["keil_case_targets_not_decoded"])
        XCTAssertNil(again?["keil_case_cleared_for_targets"])
        XCTAssertEqual(again?["keil_inline_sites_changed"] as? Int, 0, "\(again ?? [:])")
        XCTAssertNil(again?["keil_inline_functions_removed"])

        // ?C?LSTKXDATA's operand: the 4 bytes after the LCALL at 0x137CD are
        // data, and the code after them is the caller's, not a function of its own.
        XCTAssertEqual(byEntry[0x4F4C]?.name, "?C?LSTKXDATA")
        XCTAssertNil(byEntry[0x137D4], "the caller's second half is no function")
        let lstk = try XCTUnwrap(code.functions.first { function in
            function.callees.contains { $0.value == 0x4F4C } && function.entry.value < 0x137CD
                && (function.c ?? "").contains("LSTKXDATA") && function.entry.value > 0x13000
        }, "no caller of ?C?LSTKXDATA around 0x137CD")
        let afterAnswer = try await host.read(module, "/v1/function/0x137D4", holder: "a reader")
        let after = try JSONSerialization.jsonObject(with: afterAnswer) as? [String: Any]
        // No branch of a caller of ?C?LSTKXDATA leads to bytes nobody decoded.
        let lstkCallers = code.functions.filter { $0.callees.contains { $0.value == 0x4F4C } }
        XCTAssertEqual(lstkCallers.count, 1, "all eleven calls are 0x13777's")
        XCTAssertNil(again?["keil_inline_not_decoded"], "\(again ?? [:])")
        let cutAnswer = try await host.read(module, "/v1/disassembly/0x13813?limit=1", holder: "a reader")
        let cut = try JSONSerialization.jsonObject(with: cutAnswer) as? [String: Any]
        XCTAssertNil(cut?["undecoded"], "0x13813, a branch target after ?C?LSTKXDATA, is still undecoded: \(cut ?? [:])")
        // A gap's padding is 0x00 and 0xFF only: 0x90 is MOV DPTR here, not a nop.
        let gapsAnswer = try await host.read(module, "/v1/gaps?limit=1000", holder: "a reader")
        let gaps = (try JSONSerialization.jsonObject(with: gapsAnswer) as? [String: Any])?["gaps"] as? [[String: Any]] ?? []
        XCTAssertFalse(gaps.isEmpty)
        for gap in gaps {
            guard let start = (gap["start"] as? String).flatMap({ Int($0.dropFirst(2), radix: 16) }),
                  let first = (gap["first_non_padding"] as? String).flatMap({ Int($0.dropFirst(2), radix: 16) }),
                  start < first, first <= firmware.image.count else { continue }
            let skipped = firmware.image[firmware.image.startIndex + start ..< firmware.image.startIndex + first]
            XCTAssertTrue(skipped.allSatisfy { $0 == 0x00 || $0 == 0xFF }, "\(gap)")
        }
        XCTAssertEqual(after?["entry"] as? String, "0x" + String(lstk.entry.value, radix: 16, uppercase: true), "\(after ?? [:])")

        // A signature without storage takes Keil C51's registers.
        func places(_ answer: [String: Any]) -> [String] {
            ((answer["after"] as? [String: Any])?["parameters"] as? [[String: Any]] ?? []).compactMap { $0["storage"] as? String }
        }
        func result(_ answer: [String: Any]) -> String? { (answer["after"] as? [String: Any])?["return_storage"] as? String }
        func sign(_ signature: String) async throws -> [String: Any] {
            let body = try JSONSerialization.data(withJSONObject: ["address": "0x" + String(switching.entry.value, radix: 16),
                                                                   "signature": signature])
            let data = try await host.write(module, "/v1/set/signature", body: body)
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        var signed = try await sign("unsigned short KeilTest(unsigned char a, unsigned short b, unsigned char c)")
        XCTAssertEqual(places(signed), ["R7:1", "R4R5:2", "R3:1"], "\(signed)")
        XCTAssertEqual(result(signed), "R6R7:2")
        signed = try await sign("unsigned short KeilTest(unsigned char a, unsigned short b, unsigned char c)")
        XCTAssertEqual(signed["unchanged"] as? Bool, true, "\(signed)")
        signed = try await sign("unsigned long KeilTest(unsigned long a)")
        XCTAssertEqual(places(signed), ["R4R5R6R7:4"], "\(signed)")
        XCTAssertEqual(result(signed), "R4R5R6R7:4")
        XCTAssertNil(signed["storage_reset"], "the rule's own places are not given by hand: \(signed)")
        // Where Keil has no register, the call is refused and names the parameter.
        for (text, parameter) in [("unsigned char KeilTest(unsigned long a, unsigned char b)", "b"),
                                  ("void KeilTest(unsigned char a, unsigned char b, unsigned char c, unsigned char d)", "d"),
                                  ("void KeilTest(unsigned char a, unsigned char b, unsigned long c)", "c")] {
            do {
                let answer = try await sign(text)
                XCTFail("taken: \(answer)")
            } catch let error as GhidraHostError {
                XCTAssertEqual(error.code, "storage_needed", "\(error)")
                XCTAssertTrue("\(error)".contains("passes \(parameter) in memory"), "\(error)")
            }
        }
        // A result given by hand (a carry) keeps the parameters Keil's.
        let carry = try JSONSerialization.data(withJSONObject: ["address": "0x" + String(switching.entry.value, radix: 16),
                                                                "signature": "unsigned char KeilTest(unsigned char a)",
                                                                "return_storage": "PSW:1"])
        let carryAnswer = try await host.write(module, "/v1/set/signature", body: carry)
        let carried = try XCTUnwrap(try JSONSerialization.jsonObject(with: carryAnswer) as? [String: Any])
        XCTAssertEqual(places(carried), ["R7:1"], "\(carried)")
        XCTAssertEqual(result(carried), "PSW:1")
        // Signed again in the same shape, the result stays where it was put.
        signed = try await sign("unsigned char KeilTest(unsigned char Level)")
        XCTAssertEqual(result(signed), "PSW:1", "\(signed)")
        signed = try await sign("unsigned short KeilTest(unsigned char Level)")
        XCTAssertEqual(result(signed), "R6R7:2", "\(signed)")
        XCTAssertEqual(signed["storage_reset"] as? [String], ["result"], "\(signed)")

        // A fourth parameter has its place in XDATA, by its address or as
        // Ghidra writes it (issue 5091e96b); a place in the code is refused.
        func place(_ fourth: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "address": "0x1898D", "storage": ["R7:1", "R5:1", "R3:1", fourth], "return_storage": "R7:1",
                "signature": "byte PwrDebounceInput(byte Level, byte ActiveLevel, byte Index, byte Count)"])
        }
        for fourth in ["0xF00787:1", "EXTMEM:0787:1"] {
            let answer = try await host.write(module, "/v1/set/signature", body: try place(fourth))
            let placed = try XCTUnwrap(try JSONSerialization.jsonObject(with: answer) as? [String: Any])
            XCTAssertEqual(places(placed).last, "EXTMEM:0787:1", "\(placed)")
        }
        let debounced = try JSONSerialization.jsonObject(with: try await host.read(module, "/v1/function/0x1898D")) as? [String: Any]
        XCTAssertTrue((debounced?["c"] as? String ?? "").contains("Count"), "\(debounced?["c"] ?? "")")
        for wrong in ["0x787:1", "CODE:0787:1"] {
            do {
                _ = try await host.write(module, "/v1/set/signature", body: try place(wrong))
                XCTFail("\(wrong) was taken")
            } catch {
                XCTAssertTrue("\(error)".contains("code's memory"), "\(error)")
            }
        }

        // Bit fields go from the least significant bit, as Keil lays them
        // out: PSW declared P first reads CY as bit 7.
        let psw = "typedef struct _TEST_PSW { UINT8 P:1; UINT8 F1:1; UINT8 OV:1; UINT8 RS:2; UINT8 F0:1; UINT8 AC:1; UINT8 CY:1; } TEST_PSW;"
        let typed = try await host.write(module, "/v1/type", body: try JSONSerialization.data(withJSONObject: ["library": "ite", "c": psw]))
        let typedAnswer = try XCTUnwrap(try JSONSerialization.jsonObject(with: typed) as? [String: Any])
        XCTAssertEqual(typedAnswer["bit_fields_from_lsb"] as? [String], ["_TEST_PSW"], "\(typedAnswer)")
        let read = try await host.read(module, "/v1/type?name=TEST_PSW", holder: "a reader")
        let program = try XCTUnwrap((try JSONSerialization.jsonObject(with: read) as? [String: Any])?["program"] as? [String: Any])
        let fields = try XCTUnwrap(program["fields"] as? [[String: Any]])
        let bits = Dictionary(uniqueKeysWithValues: fields.compactMap { field -> (String, Int)? in
            guard let name = field["name"] as? String, let bit = field["bit_offset"] as? Int else { return nil }
            return (name, bit)
        })
        XCTAssertEqual(bits["CY"], 7, "\(fields)")
        XCTAssertEqual(bits["P"], 0)
        XCTAssertEqual(bits["RS"], 3)
        XCTAssertEqual(bits["AC"], 6)
    }
}
