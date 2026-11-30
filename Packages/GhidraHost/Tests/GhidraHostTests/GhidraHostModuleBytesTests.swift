import CodeAnalysis
import ECImage
import Foundation
import XCTest
@testable import GhidraHost

/// A module's bytes in the store, for its code index: kept when the module
/// is created, and read back from its program for a module made before. A
/// run without the image or Ghidra skips.
final class GhidraHostModuleBytesTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostModuleBytes-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func image(_ variable: String) throws -> Data {
        guard let path = ProcessInfo.processInfo.environment[variable], !path.isEmpty else {
            throw XCTSkip("\(variable) is not set")
        }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        return try Data(contentsOf: URL(fileURLWithPath: path))
    }

    private func made(_ image: Data, name: String) async throws -> (GhidraHost, ContentStore, SHA256Digest) {
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostModuleBytesTests"), writer: store)
        _ = try await host.create(module: image, name: name, source: .init(document: "dump", node: "0.0.1"))
        return (host, store, GhidraHost.moduleDigest(of: image))
    }

    func testAUEFIModulesBytesAreKeptAndReadBackFromItsProgram() async throws {
        let image = try image("GHIDRA_TYPE_MODULE")
        let (host, store, module) = try await made(image, name: "PeiVariable")
        defer { Task { await host.stop(module) } }
        XCTAssertEqual(try store.object(module), image, "kept when created")

        // A module made before: its program gives them, or nothing for a TE
        // image, which Ghidra imported as the PE it stands for.
        let read = try await host.programModuleBytes(module)
        if TEImage.isTE(image) {
            XCTAssertNil(read)
        } else {
            XCTAssertEqual(read, image)
        }
    }

    func testAnECModulesBytesAreItsImageAndReadBackFromItsFlashBlock() async throws {
        let blob = try image("GHIDRA_EC_MODULE")
        let firmware = try ECFirmware(slice: blob)
        let (host, store, module) = try await made(blob, name: "ItEcNmD562")
        defer { Task { await host.stop(module) } }
        XCTAssertEqual(try store.object(module), firmware.image, "the image the module is named by")
        let read = try await host.programModuleBytes(module)
        XCTAssertEqual(read, firmware.image)
    }
}
