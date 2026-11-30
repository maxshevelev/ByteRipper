import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The review's groups of global variables (`ghidra_variable_group`): made,
/// changed and deleted in the program, a variable in one group at most, every
/// address a named global, and the groups carried by a publish into the
/// artifact, where the code index makes a node of each. Run with
/// `GHIDRA_TYPE_MODULE` naming a module; skipped otherwise.
final class GhidraOwnerVariableGroupTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var module: SHA256Digest!

    override func tearDown() async throws {
        if let host, let module { await host.stop(module) }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func open() async throws -> ContentStore {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_TYPE_MODULE"] else {
            throw XCTSkip("GHIDRA_TYPE_MODULE is not set")
        }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraOwnerVariableGroupTests-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300),
                          writer: store)
        module = SHA256Digest(data: image)
        _ = try await host.createCached(module: image, name: "Module")
        try await host.take(module)
        return store
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func set(_ body: [String: Any]) async throws -> [[String: Any]] {
        let answer = try object(try await host.write(module, "/v1/set/variable/group",
                                                     body: try JSONSerialization.data(withJSONObject: body)))
        return try XCTUnwrap(answer["groups"] as? [[String: Any]])
    }

    private func refused(_ body: [String: Any], saying words: String) async {
        do {
            _ = try await set(body)
            XCTFail("not refused: \(body)")
        } catch let error as GhidraHostError {
            XCTAssertTrue(error.message.contains(words), error.message)
        } catch {
            XCTFail("\(error)")
        }
    }

    private func published(_ store: ContentStore) async throws -> CodeArtifact {
        _ = try await host.publish(module, by: "agent")
        let manifest = try XCTUnwrap(try store.analysis(module: module))
        return try JSONDecoder().decode(CodeArtifact.self, from: try store.object(manifest.artifact.sha256))
    }

    /// Three typed globals of the module, in address order: the named data
    /// the artifact lists outside any function.
    private func globals(_ artifact: CodeArtifact) throws -> [String] {
        let entries = Set(artifact.functions.map(\.entry))
        let data = artifact.symbols.filter { symbol in
            symbol.type != nil && !entries.contains(symbol.address)
                && artifact.blocks.first { $0.start <= symbol.address && symbol.address < $0.end }?.executable == false
        }
        let addresses = data.map { $0.address }.sorted().map { "0x" + String($0.value, radix: 16, uppercase: true) }
        guard addresses.count >= 3 else { throw XCTSkip("the module has fewer than three globals") }
        return Array(addresses.prefix(3))
    }

    func testAGroupIsMadeChangedAndDeletedAndAPublishCarriesIt() async throws {
        let store = try await open()
        let all = try globals(try await published(store))
        let (a, b, c) = (all[0], all[1], all[2])

        var groups = try await set(["name": "Store", "description": "The variable store's state.", "addresses": [b, a]])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0]["addresses"] as? [String], [a, b], "in address order")
        XCTAssertEqual(groups[0]["description"] as? String, "The variable store's state.")

        // A variable joined to another group leaves the first.
        groups = try await set(["name": "Cache", "add": [b, c]])
        XCTAssertEqual(groups.compactMap { $0["name"] as? String }, ["Store", "Cache"])
        XCTAssertEqual(groups[0]["addresses"] as? [String], [a])
        XCTAssertEqual(groups[1]["addresses"] as? [String], [b, c])
        XCTAssertNil(groups[1]["description"])

        groups = try await set(["name": "Cache", "remove": [c], "description": "Kept reads."])
        XCTAssertEqual(groups[1]["addresses"] as? [String], [b])
        XCTAssertEqual(groups[1]["description"] as? String, "Kept reads.")

        let artifact = try await published(store)
        XCTAssertEqual(artifact.variableGroups.map(\.name), ["Store", "Cache"])
        XCTAssertEqual(artifact.variableGroups.first?.description, "The variable store's state.")
        XCTAssertEqual(artifact.variableGroups.last?.addresses.map(\.value),
                       [UInt64(b.dropFirst(2), radix: 16)!])
        let read = try object(try await host.read(module, "/v1/variable/groups", holder: "a reader"))
        XCTAssertEqual((read["groups"] as? [[String: Any]])?.count, 2)

        // The review document carries them: a revision of groups alone is a revision.
        let manifest = try XCTUnwrap(try store.analysis(module: module))
        let review = try object(try store.object(try XCTUnwrap(manifest.reading?.review)))
        XCTAssertEqual((review["variable_groups"] as? [[String: Any]])?.compactMap { $0["name"] as? String },
                       ["Store", "Cache"])

        // A group whose last variable leaves is deleted; `delete` deletes one.
        groups = try await set(["name": "Store", "add": [b]])
        XCTAssertEqual(groups.compactMap { $0["name"] as? String }, ["Store"])
        groups = try await set(["name": "Store", "delete": true])
        XCTAssertEqual(groups.count, 0)
        let none = try object(try await host.read(module, "/v1/variable/groups", holder: "a reader"))
        XCTAssertEqual((none["groups"] as? [Any])?.count, 0)
    }

    func testWhatIsNotAGroupIsRefused() async throws {
        let store = try await open()
        let a = try globals(try await published(store))[0]
        await refused(["addresses": [a]], saying: "name")
        await refused(["name": "X", "addresses": ["0x1"]], saying: "holds no global variable")
        await refused(["name": "X"], saying: "needs its variables")
        await refused(["name": "X", "addresses": [a], "add": [a]], saying: "`addresses` for the whole group")
        await refused(["name": "X", "delete": true], saying: "no group named")
        await refused(["name": String(repeating: "N", count: 65), "addresses": [a]], saying: "64")
        await refused(["name": "X", "members": [a]], saying: "is not a field")
        _ = try await set(["name": "X", "addresses": [a]])
        await refused(["name": "X", "delete": true, "description": "d"], saying: "only the group's `name`")
        await refused(["name": "X", "add": [a], "remove": [a]], saying: "both in `add` and in `remove`")
        await refused(["name": "X", "remove": ["0x1"]], saying: "is not in the group")
    }
}
