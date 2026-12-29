import CodeAnalysis
import ECImage
import Foundation
import XCTest
@testable import GhidraHost

/// An ENE EC image (family `ene-8051`, TOOL_CONTRACTS §18 W13) made into a
/// module. Ghidra itself is what is tried: that its import lays the pages, the
/// stubs and the vectors down as `ECPageCalls` read them, and its analysis goes
/// through them. Run with `GHIDRA_ENE_MODULES` naming such images, parted by
/// colons (one of each kind: Dell, Acer of 2014, MSI); skipped otherwise.
final class GhidraHostEneTests: XCTestCase {
    private var directory: URL!

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testTheFirstImage() async throws { try await check(0) }
    func testTheSecondImage() async throws { try await check(1) }
    func testTheThirdImage() async throws { try await check(2) }

    private func check(_ number: Int) async throws {
        let paths = (ProcessInfo.processInfo.environment["GHIDRA_ENE_MODULES"] ?? "").split(separator: ":").map(String.init)
        guard number < paths.count else { throw XCTSkip("GHIDRA_ENE_MODULES names no such image") }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let image = try Data(contentsOf: URL(fileURLWithPath: paths[number]))
        let firmware = try ECFirmware(slice: image)
        let calls = try XCTUnwrap(firmware.pageCalls)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostEneTests-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostEneTests"), writer: store)
        let module = GhidraHost.moduleDigest(of: firmware.image)
        let state = try await host.createCached(module: image, name: firmware.moduleName, source: .init(document: "dump", node: "0"))
        defer { Task { await host.stop(module) } }
        XCTAssertEqual(state.module.kind, "EC")
        XCTAssertEqual(state.module.ec?.family, "ene-8051")
        XCTAssertEqual(state.madeWith.passes, ["ApplyIte8051.java"])

        // What the creation answers of the image.
        let said = GhidraHost.ecCreated(state)
        let pages = try XCTUnwrap(state.module.ec?.pages)
        XCTAssertEqual(pages.built, firmware.buildRecord?.date)
        XCTAssertEqual((said["vectors_not_read"] as? [String])?.count, calls.vectorsNotRead.count)
        XCTAssertEqual((said["far_calls_not_read"] as? [String])?.count, calls.rowsNotRead.count + calls.rowsPastImage.count)
        XCTAssertNotNil(said["window_calls"])

        try await host.take(module)
        let published = try await host.publish(module, by: "agent")
        let code = try store.artifact(for: published.manifest)
        let byEntry = Dictionary(code.functions.map { ($0.entry.value, $0) }, uniquingKeysWith: { a, _ in a })
        // Every row is a thunk of its target, and every stub has its name.
        for row in calls.rows {
            XCTAssertEqual(byEntry[UInt64(row.at)]?.thunk, true, String(format: "row 0x%X", row.at))
            XCTAssertNotNil(byEntry[UInt64(row.target)], String(format: "target 0x%X", row.target))
        }
        for stub in calls.stubs { XCTAssertEqual(byEntry[UInt64(stub.at)]?.name, "BankCall_Page\(stub.page)") }
        XCTAssertTrue(code.functions.contains { $0.name == "BankReturn" })
        XCTAssertTrue(code.functions.contains { $0.name == "ResetEntry" })
        // Every vector's target has a name of its own, and is code.
        for vector in calls.vectors { XCTAssertNotNil(byEntry[UInt64(vector.target)], vector.name) }
        // No register name of ITE's or of another ENE part.
        XCTAssertFalse(code.functions.contains { ($0.c ?? "").contains("KBHISR") || ($0.c ?? "").contains("PM1STS") })
        // The common code calls through the rows by the targets' names.
        XCTAssertTrue(code.functions.contains { !$0.thunk && $0.callees.contains { byEntry[$0.value]?.thunk == true } })
        print("ENE \(firmware.moduleName): \(code.functions.count) functions, \(calls.rows.count) rows, "
              + "\(pages.windowCalls.count) window calls, \(code.functions.filter { ($0.c ?? "").contains("halt_baddata") }.count) with bad data")

        // The pass run again adds nothing, and no map of ITE's is asked for.
        _ = try await host.ecReapply(module, holder: nil)
        let answer = try await host.read(module, "/v1/hello")
        XCTAssertFalse(String(decoding: answer, as: UTF8.self).contains("IT83"))
    }

    /// The file of a call says what it held where the EC writes its own code.
    func testWhatTheFileHeldIsSaidOfAnENEImageAlone() {
        XCTAssertTrue(GhidraHost.ecRewritten(Data(repeating: 0xFF, count: 0x100)).isEmpty)
    }
}
