import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// Temporaries the decompiler makes with no storage of their own, in the code of
/// a real module: no few bytes in memory are known to give one. What a write
/// clears, keeps and refuses beside it is tried in memory (`Ia32Cases`). Each
/// test makes its own project from `GHIDRA_TYPE_MODULE`, a 32-bit PEI module.
final class GhidraOwnerSilentWritesTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var module: SHA256Digest!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_TYPE_MODULE"] else {
            throw XCTSkip("GHIDRA_TYPE_MODULE is not set")
        }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraOwnerSilentWrites-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                               idle: 300, holder: "GhidraOwnerSilentWritesTests"),
                          writer: store)
        module = SHA256Digest(data: image)
        _ = try await host.createCached(module: image, name: "Module")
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
        try await host.take(module)
        let data = try await host.write(module, path, body: try JSONSerialization.data(withJSONObject: object))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func refused(_ path: String, _ object: [String: Any], saying words: String,
                         file: StaticString = #filePath, line: UInt = #line) async {
        do {
            let answer = try await post(path, object)
            XCTFail("not refused: \(answer)", file: file, line: line)
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 409, "\(error)", file: file, line: line)
            XCTAssertTrue("\(error)".contains(words), "\(error)", file: file, line: line)
        } catch {
            XCTFail("\(error)", file: file, line: line)
        }
    }

    private func entries() async throws -> [String] {
        (try await read("/v1/functions")["functions"] as? [[String: Any]] ?? []).compactMap { $0["entry"] as? String }
    }

    /// Naming one of several zero-hash temporaries renumbers the rest — the
    /// next `uVar2` is printed as `uVar1` — and that is no sign the name
    /// landed elsewhere: the rename applies and one fewer is left unnamed
    /// (issue 90a63322). PeiVariable has no two of one kind and skips; run it
    /// with AmdSocFp6CznPei as `GHIDRA_TYPE_MODULE`.
    func testNamingATemporaryIsNotUndoneByTheRenumberingOfTheRest() async throws {
        for entry in try await entries() {
            let locals = try await read("/v1/function/\(entry)")["locals"] as? [[String: Any]] ?? []
            let unhashed = locals.filter {
                ($0["storage"] as? String ?? "").hasPrefix("HASH:00000000:") && ($0["named"] as? Bool) == false
            }
            // Two of one kind on one storage — uVar1 and uVar2 — so that the
            // second is printed with the first one's name once it is named.
            let kinds = Dictionary(grouping: unhashed) { local -> String in
                let name = local["name"] as? String ?? ""
                return String(name.prefix { !$0.isNumber }) + " " + (local["storage"] as? String ?? "")
            }
            func number(_ local: [String: Any]) -> Int { Int((local["name"] as? String ?? "").filter(\.isNumber)) ?? 0 }
            guard let kind = kinds.values.first(where: {
                      $0.count >= 2 && Set($0.compactMap { $0["first_use"] as? String }).count == $0.count
                          // Two temporaries, not two values of one (issue cf7016bd lists those apart).
                          && Set($0.compactMap { $0["name"] as? String }).count == $0.count
                  }),
                  let first = kind.min(by: { number($0) < number($1) }),
                  let storage = first["storage"] as? String, let use = first["first_use"] as? String else { continue }
            let answer = try await post("/v1/rename/variable",
                                        ["function": entry, "storage": storage, "first_use": use, "name": "RemarkTemporary"])
            XCTAssertEqual(answer["name"] as? String, "RemarkTemporary")
            XCTAssertEqual(answer["first_use"] as? String, use)
            let after = try await read("/v1/function/\(entry)")["locals"] as? [[String: Any]] ?? []
            let left = after.filter {
                ($0["storage"] as? String ?? "").hasPrefix("HASH:00000000:") && ($0["named"] as? Bool) == false
            }
            XCTAssertEqual(left.count, unhashed.count - 1)
            XCTAssertFalse(left.contains { ($0["first_use"] as? String) == use })
            return
        }
        throw XCTSkip("no function with two unnamed zero-hash temporaries of one kind")
    }

    /// A temporary the decompiler maps only after its types are settled has
    /// hash 0 and no variable behind it: a name cannot stick, and Ghidra's
    /// rename dies on it with a NullPointerException. The local is listed as
    /// `nameable: false` with the reason, and a rename is refused with 409
    /// rather than answered with Ghidra's Java message (issue 29280951:
    /// CpuDxe's HookAfterStubHeaderEnd, a pointer merged from two RSP reads).
    func testALocalWithNoVariableIsListedAsUnnameableAndRefused() async throws {
        for entry in try await entries() {
            let locals = try await read("/v1/function/\(entry)")["locals"] as? [[String: Any]] ?? []
            guard let local = locals.first(where: { ($0["nameable"] as? Bool) == false }),
                  let storage = local["storage"] as? String, let use = local["first_use"] as? String else { continue }
            XCTAssertTrue((local["nameable_reason"] as? String ?? "").contains("no storage it can keep"), "\(local)")
            await refused("/v1/rename/variable", ["function": entry, "storage": storage, "first_use": use, "name": "Unkept"],
                          saying: "cannot be named")
            return
        }
        throw XCTSkip("no local with no variable behind it in this module")
    }
}
