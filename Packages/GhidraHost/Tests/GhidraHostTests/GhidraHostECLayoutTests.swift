import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// NM-D711's layout (`EC_D711_SPI`, its EC copy at 0x8A0000): the INTC
/// table the dispatcher loads indexed and the `.data` copy a 32-bit `beqz`
/// guards are placed when the module is made, and `ec/reapply` adds them to
/// a project without them, never over a review's name: a second run adds
/// nothing, and a handler a review renamed keeps its name. On the patched
/// Ghidra (`GHIDRA_PATCHED_HOME`); a run without either skips.
final class GhidraHostECLayoutTests: XCTestCase {
    private var directory: URL?

    override func tearDown() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        super.tearDown()
    }

    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testNMD711sInterruptTableAndDataCopyArePlacedAndKept() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let spi = env["EC_D711_SPI"], !spi.isEmpty else { throw XCTSkip("EC_D711_SPI names no dump") }
        guard let home = env["GHIDRA_PATCHED_HOME"], !home.isEmpty else { throw XCTSkip("GHIDRA_PATCHED_HOME is not set") }
        let image = try Data(contentsOf: URL(fileURLWithPath: spi)).subdata(in: 0x8A0000..<0x8D0000)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostECLayoutTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   ghidraHome: URL(fileURLWithPath: home), idle: 300,
                                                   holder: "GhidraHostECLayoutTests"),
                              writer: store)
        let module = GhidraHost.moduleDigest(of: image)
        _ = try await host.createCached(module: image, name: "ItEcNmD711", source: .init(document: "dump", node: "0.2.1.5"))
        defer { Task { await host.stop(module) } }

        let data = "\(try json(try await host.read(module, "/v1/data?limit=5000")))"
        XCTAssertTrue(data.contains("IsrIrqTable"), data)
        XCTAssertTrue(data.contains("DataInitSource"), data)
        let dispatch = try json(try await host.read(module, "/v1/function/0x3200"))
        XCTAssertTrue("\(dispatch)".contains("IsrDispatch"), "\(dispatch)")

        // A review renames a handler; the step keeps it, and adds nothing.
        try await host.take(module)
        _ = try await host.write(module, "/v1/rename/function",
                                 body: Data(#"{"address":"0x54F2","name":"OnLidChanged"}"#.utf8))
        let again = try json(try await host.write(module, "/v1/ec/reapply", body: Data("{}".utf8)))
        for list in ["layout_labels", "layout_typed", "layout_named"] {
            XCTAssertEqual((again[list] as? [Any])?.count, 0, "\(list): \(again)")
        }
        // gp is one value over the analysed program: only the reset code writes it.
        print("EC gp: \(again["gp"] ?? "none") \(again["gp_value"] ?? "") \(again["gp_writers"] ?? "")")
        XCTAssertEqual(again["gp_value"] as? String, "0x80000", "\(again)")
        XCTAssertNil(again["gp_writers"], "a restore from the stack is not a writer: \(again)")
        XCTAssertEqual(again["gp"] as? String, "set over 1 code block(s)", "\(again)")
        let handler = try json(try await host.read(module, "/v1/function/0x54F2"))
        XCTAssertTrue("\(handler)".contains("OnLidChanged"), "\(handler)")
    }
}
