import CodeAnalysis
import Foundation
@testable import GhidraHost
import XCTest

/// TOOL_CONTRACTS §16.1 L3: a taken type whose layout moved in the shared
/// archive is a remark on the module's ticket — once, even when the publish
/// that took the new layout was refused and the next one went through
/// (Coder2's review of d4362260, MEDIUM-2). Two real modules and Ghidra:
/// the layout is the program's and the refresh is the owner's.
final class GhidraHostLayoutRemarkTests: XCTestCase {
    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testALayoutTakenByARefusedPublishIsRemarkedOnce() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count >= 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set to two modules")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostLayoutRemark-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let books = try ReviewBooks(in: directory)
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: "GhidraHostLayoutRemarkTests", books: books),
                              writer: store)
        let first = try Data(contentsOf: URL(fileURLWithPath: String(paths[0])))
        let second = try Data(contentsOf: URL(fileURLWithPath: String(paths[1])))
        let writer = SHA256Digest(data: first), reader = SHA256Digest(data: second)
        _ = try await host.createCached(module: first, name: "Writer")
        _ = try await host.createCached(module: second, name: "Reader")
        defer { Task { await host.stop(writer); await host.stop(reader) } }
        func type(_ module: SHA256Digest, _ body: [String: Any]) async throws {
            try await host.take(module)
            _ = try await host.write(module, "/v1/type", body: try JSONSerialization.data(withJSONObject: body))
        }

        try await type(writer, ["c": "typedef struct _MOVE_PPI { unsigned int Size; } MOVE_PPI;", "library": "amd"])
        _ = try await host.publish(writer, by: "agent")
        try await type(reader, ["name": "MOVE_PPI", "take_shared": true])
        // Another module holds it: the new layout goes through a proposal.
        try await type(writer, ["c": "typedef struct _MOVE_PPI { unsigned int Size; unsigned int Flags; } MOVE_PPI;",
                                "library": "amd"])
        let holder = "GhidraHostLayoutRemarkTests"
        let proposal = try json(await host.typeProposalCall(
            .init(action: .propose, agent: "Reviewer", module: writer.hex, reason: "Flags is read at +4"), holder: holder))
        let id = try XCTUnwrap(proposal["id"] as? String, "\(proposal)")
        _ = try await host.typeProposalCall(.init(action: .vote, agent: "Verifier", id: id, choice: .agree), holder: holder)
        _ = try await host.typeProposalCall(.init(action: .vote, agent: "Review Manager", id: id, choice: .agree),
                                            holder: holder)
        _ = try await host.publish(writer, by: "agent")

        // The reader's publish takes the new layout, then is refused: a type with no library.
        try await type(reader, ["c": "typedef struct _MOVE_UNNAMED { int A; } MOVE_UNNAMED;"])
        do {
            _ = try await host.publish(reader, by: "agent")
            XCTFail("a type with no library is shared")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 409, "\(error)")
        }
        try await type(reader, ["name": "MOVE_UNNAMED", "library": "board:TEST"])
        _ = try await host.publish(reader, by: "agent")

        var remarks: [TicketBook.Remark] = []
        for _ in 0..<20 {
            remarks = await books.tickets.list(module: reader.hex).flatMap(\.remarks)
                .filter { $0.text.contains("MOVE_PPI changed its layout") }
            if !remarks.isEmpty { break }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        remarks = await books.tickets.list(module: reader.hex).flatMap(\.remarks)
            .filter { $0.text.contains("MOVE_PPI changed its layout") }
        XCTAssertEqual(remarks.count, 1, "\(remarks.map(\.text))")
    }
}
