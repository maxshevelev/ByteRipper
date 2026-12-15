import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The chip's register types: a register whose bits the register registry
/// names gets the chip's structure (`GPDRB_IT8227E`) when an EC module is
/// made, so a fresh module's C reads `GPIO_GPDRB.GPB1`, not a mask. On an ITE
/// EC module (`GHIDRA_EC_MODULE`, ItEcNmD562) and the patched Ghidra
/// (`GHIDRA_PATCHED_HOME`); a run without either skips.
final class GhidraHostECChipTypesTests: XCTestCase {
    private var directory: URL?

    override func tearDown() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        super.tearDown()
    }

    private func setUp() throws -> (image: Data, patched: URL) {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_EC_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_EC_MODULE names no EC image")
        }
        guard let home = ProcessInfo.processInfo.environment["GHIDRA_PATCHED_HOME"], !home.isEmpty else {
            throw XCTSkip("GHIDRA_PATCHED_HOME is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostECChipTypesTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        return (try Data(contentsOf: URL(fileURLWithPath: path)), URL(fileURLWithPath: home))
    }

    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Port B's bits as the registry holds them after NM-D562's boardview:
    /// GPB1 and GPB3 with their pins, the rest unnamed.
    private func seed(_ store: ContentStore, module: SHA256Digest) throws {
        let source = "boardview NM-D562"
        let bits = [ECRegisterBit(lsb: 1, name: "GPB1", pin: "109", package: "TQFP128", source: source),
                    ECRegisterBit(lsb: 3, name: "GPB3", pin: "110", package: "TQFP128", source: source)]
        _ = try store.offerRegister(chip: "it8227e",
                                    ECRegisterOffer(kind: .register, number: 0xF01602, name: "GPIO_GPDRB", width: 1,
                                                    block: "GPIO", bits: bits, status: .firmware,
                                                    evidence: .init(module: module, addresses: ["0xE77A"])),
                                    by: "test", replace: false, reason: nil)
    }

    func testAFreshModuleReadsTheRegisterByItsPins() async throws {
        let (image, patched) = try setUp()
        let directory = try XCTUnwrap(directory)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        try seed(store, module: GhidraHost.moduleDigest(of: image))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   ghidraHome: patched, idle: 300, holder: "GhidraHostECChipTypesTests"),
                              writer: store)
        let module = GhidraHost.moduleDigest(of: image)
        _ = try await host.createCached(module: image, name: "ItEcNmD562", source: .init(document: "dump", node: "0.0.3"))
        defer { Task { await host.stop(module) } }
        // PwrButtonPressEvent tests the lid on GPB1.
        let c = try json(try await host.read(module, "/v1/function/0xE77A"))["c"] as? String ?? ""
        XCTAssertTrue(c.contains("GPIO_GPDRB.GPB1"), c)
        // A second reapply finds nothing left to type.
        try await host.take(module)
        let again = try json(try await host.write(module, "/v1/ec/reapply", body: Data("{}".utf8)))
        XCTAssertEqual((again["chip_typed"] as? [Any])?.count, 0, "\(again)")
    }
}
