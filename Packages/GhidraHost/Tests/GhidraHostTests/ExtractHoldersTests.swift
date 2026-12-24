@testable import CodeAnalysis
@testable import GhidraHost
import XCTest

/// TOOL_CONTRACTS M14: who holds a type or an entry is asked of the extracts,
/// and only `ghidra_type_uses` opens another module's analysis. In memory but
/// for the store's folder.
final class ExtractHoldersTests: XCTestCase {
    private var directory: URL!
    private var store: ContentStore!
    private var host: GhidraHost!
    private let recipe = AnalysisRecipe(id: "code-v10-test", exporter: 10, ghidra: "12.2", script: "ExportCode.java")
    private let shared = "typedef struct _HELD { int A; } HELD;"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExtractHolders-\(UUID().uuidString)", isDirectory: true)
        store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                               idle: 300, holder: "ExtractHoldersTests"), writer: store)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    /// A module whose `functions` functions name `naming` in their C, and whose
    /// review holds `held`.
    @discardableResult
    private func publish(_ name: String, held: [String] = [], naming: [String] = [], functions: Int = 1,
                         links: [String] = [], rev: Int = 1) throws -> AnalysisManifest {
        let module = ModuleIdentity(sha256: SHA256Digest(data: Data(name.utf8)), size: name.utf8.count, name: name,
                                    language: "x86:LE:64:default")
        let review = try JSONSerialization.data(withJSONObject: ["schema": 1, "types": [], "held": held, "of": name] as [String: Any])
        let artifact = try JSONSerialization.data(withJSONObject: ["script_version": 10, "program": ["name": name], "types": [], "functions":
            (0..<functions).map { at -> [String: Any] in
                var row: [String: Any] = ["entry": String(format: "0x%X", 0x1000 + at * 0x10), "name": "F\(at)", "size": 16,
                                          "c": "/* \(naming.joined(separator: " ")) */"]
                if links.indices.contains(at) { row["registry"] = links[at] }
                return row
            }])
        return try store.putAnalysis(module: module, recipe: recipe, artifact: artifact,
                                     reading: AnalysisReading(rev: rev, review: try store.putObject(review)))
    }

    private func uses(_ name: String, limit: Int = 200, reading: TimeInterval = 30) async throws -> [String: Any] {
        let data = try await host.typeUses(name: name, limit: limit, patience: 1, reading: reading)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func rows(_ answer: [String: Any]) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: (answer["modules"] as? [[String: Any]] ?? []).map {
            ($0["name"] as! String, $0["opened"] as! Bool)
        })
    }

    private func holders() async throws -> [String]? {
        try await host.writersWayOtherHolders(["HELD"], archive: ["HELD": [shared]],
                                              module: SHA256Digest(data: Data("Me".utf8)), bits: "X64")["HELD"]
    }

    /// The second question opens no object, and a module published since counts.
    func testHoldersAreAnsweredFromTheExtractsAndAPublishSinceCounts() async throws {
        let one = try publish("One", held: ["_HELD"])
        var found = try await holders()
        XCTAssertEqual(found, ["One"])
        try FileManager.default.removeItem(at: store.objectURL(one.artifact.sha256))
        try publish("Two", held: ["HELD"])
        found = try await holders()
        XCTAssertEqual(found, ["One", "Two"])
    }

    /// An analysis or a review that cannot be read is never "nobody holds it".
    func testAnUnreadableModuleEndsWhatDecidesAndIsNamed() async throws {
        let lost = try publish("Lost", held: ["HELD"], naming: ["HELD"])
        try publish("Other", naming: ["HELD"])
        try FileManager.default.removeItem(at: store.objectURL(try XCTUnwrap(lost.reading?.review)))
        do {
            let found = try await holders()
            XCTFail("decided without the module: \(String(describing: found))")
        } catch CodeAnalysisError.storeUnreadable(_, let module, _) {
            XCTAssertTrue(module?.contains("Lost") == true, "\(String(describing: module))")
        }
        // What only tells people goes on, by what can be read: the analysis
        // still names the type.
        let told = await host.reviewTypeHolders(["HELD"], named: true)
        XCTAssertEqual(told.map(\.name), ["Lost", "Other"])
        try FileManager.default.removeItem(at: store.objectURL(lost.artifact.sha256))
        let answer = try await uses("HELD")
        XCTAssertEqual(rows(answer), ["Other": true])
        XCTAssertEqual((answer["unreadable"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["Lost"])
    }

    /// A damaged manifest hides neither: its module may hold the type.
    func testAModuleWhoseManifestCannotBeReadIsNotNobody() async throws {
        let lost = try publish("Lost", held: ["HELD"], naming: ["HELD"])
        let manifest = store.manifestURL(try XCTUnwrap(lost.key))
        try Data("{".utf8).write(to: manifest)
        do {
            let found = try await holders()
            XCTFail("decided without the module: \(String(describing: found))")
        } catch CodeAnalysisError.storeUnreadable(_, let module, _) { XCTAssertEqual(module, lost.module.sha256.hex) }
        // The module's own damaged analysis does not stop it (§7.7 S3).
        let own = try await host.writersWayOtherHolders(["HELD"], archive: ["HELD": [shared]],
                                                        module: lost.module.sha256, bits: "X64")
        XCTAssertEqual(own, [:])
        let answer = try await uses("HELD")
        XCTAssertEqual((answer["unreadable"] as? [[String: Any]])?.compactMap { $0["module"] as? String },
                       [lost.module.sha256.hex])
    }

    /// The most used type: every module is named, however few are opened.
    func testAQuestionOpensOnlyWhatItQuotesAndNamesTheRest() async throws {
        for name in ["A", "B", "C", "D"] { try publish(name, naming: ["COMMON"], functions: 3) }
        try publish("E", naming: ["COMMONER"])
        var answer = try await uses("COMMON", limit: 4)
        XCTAssertEqual(rows(answer), ["A": true, "B": true, "C": false, "D": false])
        XCTAssertEqual(answer["functions"] as? Int, 6)
        XCTAssertEqual(answer["not_opened"] as? Int, 2)
        XCTAssertEqual(answer["truncated"] as? Bool, true)
        // Out of time it names them all the same.
        answer = try await uses("COMMON", reading: 0)
        XCTAssertEqual(rows(answer), ["A": false, "B": false, "C": false, "D": false])
        answer = try await uses("COMMON")
        XCTAssertEqual(answer["functions"] as? Int, 12)
        XCTAssertEqual(answer["truncated"] as? Bool, false)
    }

    func testOneQuestionReadsAtATimeAndAnotherIsToldBusy() async throws {
        try publish("A", naming: ["COMMON"])
        try await host.typeUsesTurn.enter(patience: 1)
        do {
            _ = try await uses("COMMON")
            XCTFail("two questions read at once")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 503)
            XCTAssertTrue(error.message.contains("Send the same call again"), error.message)
        }
        // Who holds it waits for no turn.
        let found = try await holders()
        XCTAssertNil(found)
        // One waiting goes on once the turn is free; one whose client left does not read.
        let waits = Task { try await self.uses("COMMON") }
        try await Task.sleep(nanoseconds: 200_000_000)
        await host.typeUsesTurn.leave()
        let answer = try await waits.value
        XCTAssertEqual(rows(answer), ["A": true])
        do {
            _ = try await GhidraHost.$callerGone.withValue({ true }) { try await self.uses("COMMON") }
            XCTFail("read for a client that left")
        } catch is CancellationError {}
        _ = try await uses("COMMON")
    }

    /// While extracts are still being made a write is told so and wrote nothing.
    func testAWriteIsBusyWhileExtractsAreStillBeingMade() async throws {
        let one = try publish("One", held: ["HELD"])
        await host.extracts.prepare(SHA256Digest(data: Data("slow".utf8)), .analysis) {
            try await Task.sleep(nanoseconds: 1_500_000_000)
            throw CocoaError(.fileNoSuchFile)
        }
        do {
            _ = try await host.moduleExtracts(one, until: Date().addingTimeInterval(0.2))
            XCTFail("answered before the extract was made")
        } catch let error as GhidraHostError { XCTAssertEqual(error.status, 503) }
        let found = try await holders()
        XCTAssertEqual(found, ["One"])
        // What is there is read however late the call is.
        for _ in 0..<200 { _ = try await host.moduleExtracts(one, until: .distantPast) }
    }

    /// The remarks after a publish find a type named in a comment alone, by any
    /// of its two names, as `typeUses` does over every name of the store.
    func testTheExtractsNameWhatTheAnalysesName() async throws {
        for name in ["A", "B", "C"] { try publish(name, naming: ["T_\(name)", "_BOTH"], functions: 2, links: [name]) }
        for name in ["T_A", "T_B", "BOTH", "_BOTH", "T_", "F0", "NONE"] {
            var expected: [String] = []
            for manifest in try await store.newestAnalyses().sorted(by: { $0.module.name < $1.module.name }) {
                let artifact = try JSONDecoder().decode(CodeArtifact.self, from: store.object(manifest.artifact.sha256))
                if !artifact.typeUses(of: [name, GhidraHost.typeTwin(name)]).isEmpty { expected.append(manifest.module.name) }
            }
            let answer = try await uses(name)
            XCTAssertEqual(rows(answer).keys.sorted(), expected, name)
            let told = await host.reviewTypeHolders([name], named: true)
            XCTAssertEqual(told.map(\.name), expected, name)
        }
    }

    /// Extracts of what is no module's last analysis any more go.
    func testThePreparedOnesAreTheLastAnalysesOnly() async throws {
        let one = try publish("One")
        await host.prepareExtracts()
        _ = try await host.moduleExtracts(one, until: nil)
        let folder = directory.appendingPathComponent("projects/.extracts")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
        let again = try publish("One", naming: ["NEW"], rev: 2)
        await host.prepareExtracts()
        _ = try await host.moduleExtracts(again, until: nil)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertFalse(left.contains(AnalysisExtracts.name(one.artifact.sha256)))
        XCTAssertTrue(left.contains(AnalysisExtracts.name(again.artifact.sha256)))
    }
}
