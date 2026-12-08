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
        let state = try await host.create(module: image, name: firmware.moduleName, source: .init(document: "dump", node: "0"))
        defer { Task { await host.stop(module) } }
        XCTAssertEqual(state.module.kind, "EC")
        XCTAssertEqual(state.module.ec?.family, "ite-8051")
        XCTAssertEqual(state.madeWith.passes, ["ApplyIte8051.java"])
        try await host.take(module)

        let published = try await host.publish(module, by: "agent")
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

        // A second run changes nothing.
        let again = try JSONSerialization.jsonObject(with: try await host.ecReapply(module, holder: nil)) as? [String: Any]
        XCTAssertEqual((again?["keil_case_sites"] as? [Any])?.count, 16)
        XCTAssertNil(again?["keil_case_functions_removed"], "\(again ?? [:])")
        XCTAssertNil(again?["keil_case_targets_not_decoded"])
        XCTAssertNil(again?["keil_case_cleared_for_targets"])

        // A signature without storage takes Keil C51's registers.
        func sign(_ signature: String) async throws -> [String: Any] {
            let body = try JSONSerialization.data(withJSONObject: ["address": "0x" + String(switching.entry.value, radix: 16),
                                                                   "signature": signature])
            let data = try await host.write(module, "/v1/set/signature", body: body)
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        var signed = try await sign("unsigned short KeilTest(unsigned char a, unsigned short b, unsigned char c)")
        XCTAssertEqual(signed["storage"] as? [String], ["R7:1", "R4R5:2", "R3:1"], "\(signed)")
        XCTAssertEqual(signed["return_storage"] as? String, "R6R7:2")
        XCTAssertNil(signed["keil_c51_storage"])
        signed = try await sign("unsigned char KeilTest(unsigned long a, unsigned char b)")
        XCTAssertNotNil(signed["keil_c51_storage"], "\(signed)")

        // Bit fields go from the least significant bit, as Keil lays them
        // out: PSW declared P first reads CY as bit 7.
        let psw = "typedef struct _TEST_PSW { UINT8 P:1; UINT8 F1:1; UINT8 OV:1; UINT8 RS:2; UINT8 F0:1; UINT8 AC:1; UINT8 CY:1; } TEST_PSW;"
        let typed = try await host.write(module, "/v1/type", body: try JSONSerialization.data(withJSONObject: ["c": psw]))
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
