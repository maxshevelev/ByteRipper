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

    /// Two functions at one offset of two banks: both stand in the published
    /// review at their own address, and a carry by pairs brings the bank's
    /// name to the bank's function (TOOL_CONTRACTS §18 W15). It needs two
    /// projects: the document is a published program's.
    func testABanksFunctionIsPublishedAndCarriedByItsOwnAddress() async throws {
        let paths = (ProcessInfo.processInfo.environment["GHIDRA_ENE_MODULES"] ?? "").split(separator: ":").map(String.init)
        guard paths.count > 1 else { throw XCTSkip("GHIDRA_ENE_MODULES names no two images") }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostEneTests-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostEneTests"), writer: store)
        let images = try paths.prefix(2).map { try ECFirmware(slice: Data(contentsOf: URL(fileURLWithPath: $0))) }
        let modules = images.map { GhidraHost.moduleDigest(of: $0.image) }
        defer { Task { for module in modules { await host.stop(module) } } }
        for (image, name) in zip(images, ["Source", "Target"]) {
            _ = try await host.createCached(module: image.image, name: name, source: .init(document: name, node: "0"))
        }
        for module in modules { try await host.take(module) }

        func json(_ data: Data) throws -> [String: Any] {
            try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        func entries(_ module: SHA256Digest) async throws -> [UInt64] {
            let listed = try json(try await host.read(module, "/v1/functions?limit=5000"))["functions"] as? [[String: Any]] ?? []
            return listed.filter { ($0["name"] as? String)?.hasPrefix("FUN_") == true }
                .compactMap { ($0["entry"] as? String).flatMap { UInt64($0.dropFirst(2), radix: 16) } }
        }
        let banking = try XCTUnwrap(ECChipFamily.all.first { $0.id == "ene-8051" }?.banking)
        var held: [UInt64: UInt64] = [:]
        var pair: (UInt64, UInt64)?
        for entry in try await entries(modules[0]) {
            let offset = banking.bankAddress(offset: entry)?.address ?? entry
            if let other = held[offset] { pair = (other, entry); break }
            held[offset] = entry
        }
        let (low, high) = try XCTUnwrap(pair, "no two functions share an offset")
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16, uppercase: true) }
        for (entry, name) in [(low, "FirstOfTwo"), (high, "SecondOfTwo")] {
            _ = try await host.write(modules[0], "/v1/rename/function", body: try JSONSerialization.data(
                withJSONObject: ["address": hex(entry), "name": name, "by": "agent"]))
        }
        _ = try await host.publish(modules[0], by: "agent")
        let revision = try XCTUnwrap(try store.reviewHistory(module: modules[0])?.revisions.last)
        let document = try json(try store.object(revision.review))
        let functions = try XCTUnwrap(document["functions"] as? [String: [String: Any]])
        XCTAssertEqual(document["addresses"] as? String, "linear")
        XCTAssertEqual(functions[hex(low)]?["name"] as? String, "FirstOfTwo")
        XCTAssertEqual(functions[hex(high)]?["name"] as? String, "SecondOfTwo")

        let places = try await entries(modules[1])
        let into = try XCTUnwrap(places.last { $0 >= banking.firstBank })
        _ = try await host.write(modules[1], "/v1/sibling/transfer", body: try JSONSerialization.data(withJSONObject: [
            "source": modules[0].hex,
            "pairs": ["functions": [["source_entry": hex(high), "target_entry": hex(into), "level": "exact"]], "data": []]
        ]))
        let carried = try json(try await host.read(modules[1], "/v1/function/\(hex(into))"))
        XCTAssertEqual(carried["name"] as? String, "SecondOfTwo", "\(carried)")

        // By the bytes two 8051 modules are not compared, and the answer says what to use.
        do {
            _ = try await host.read(modules[1], "/v1/sibling/match?source=\(modules[0].hex)")
            XCTFail("two 8051 modules were matched")
        } catch let error as GhidraHostError { XCTAssertTrue("\(error)".contains("pairs"), "\(error)") }
    }

    /// The file of a call says what it held where the EC writes its own code.
    func testWhatTheFileHeldIsSaidOfAnENEImageAlone() {
        XCTAssertTrue(GhidraHost.ecRewritten(Data(repeating: 0xFF, count: 0x100)).isEmpty)
    }
}
