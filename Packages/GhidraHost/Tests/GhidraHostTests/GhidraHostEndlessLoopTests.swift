import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The decompiler's `/* WARNING: Do nothing block with infinite loop */` says
/// nothing the loop under it does not show: the exporter leaves that one line
/// out of the C, a review's comment at the loop stays where it is, and every
/// other warning is kept. Run with `GHIDRA_EC_MODULE` naming an ITE EC image
/// (NM-D562's has dozens of such loops); skipped otherwise.
final class GhidraHostEndlessLoopTests: XCTestCase {
    private var directory: URL!

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testTheEndlessLoopsNoteIsLeftOutAndAReviewCommentStays() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_EC_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_EC_MODULE names no EC image")
        }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostEndlessLoopTests-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostEndlessLoopTests"), writer: store)
        let module = GhidraHost.moduleDigest(of: image)
        _ = try await host.createCached(module: image, name: "ItEcNmD562", source: .init(document: "dump", node: "0.0.3"))
        defer { Task { await host.stop(module) } }
        try await host.take(module)

        // A branch to itself: the loop the note would stand over.
        var published = try await host.publish(module, by: "agent")
        var code = try store.artifact(for: published.manifest)
        let looping = code.functions.compactMap { function -> (CodeArtifact.Function, CodeAddress)? in
            guard let jump = function.instructions.first(where: { instruction in
                instruction.references.contains { $0.to == instruction.address && $0.type.contains("JUMP") }
            }) else { return nil }
            return (function, jump.address)
        }
        XCTAssertFalse(looping.isEmpty, "no endless loop in the module")
        for function in code.functions {
            XCTAssertFalse((function.c ?? "").contains("Do nothing block with infinite loop"), function.name)
        }
        XCTAssertTrue(code.functions.contains { ($0.c ?? "").contains("/* WARNING: ") },
                      "the other warnings stay")

        // A review's comment at the loop stays in the C, right over it.
        let (function, jump) = try XCTUnwrap(looping.first)
        _ = try await host.write(module, "/v1/set/comment", body: try JSONSerialization.data(withJSONObject: [
            "address": jump.description, "kind": "pre", "text": "Waits here for the watchdog to reset the chip."]))
        published = try await host.publish(module, by: "agent")
        code = try store.artifact(for: published.manifest)
        let c = try XCTUnwrap(code.functions.first { $0.entry == function.entry }?.c)
        let lines = c.components(separatedBy: "\n")
        let at = try XCTUnwrap(lines.firstIndex { $0.contains("Waits here for the watchdog") }, c)
        XCTAssertFalse(c.contains("Do nothing block"), c)
        XCTAssertTrue(lines[(at + 1)...].first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { $0.contains("do") || $0.contains("while") || $0.contains("for") || $0.contains("goto") } ?? false, c)
    }
}
