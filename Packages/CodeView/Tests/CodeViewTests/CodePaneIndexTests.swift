import AppKit
import CodeAnalysis
import XCTest
@testable import CodeView

/// The pane reads its reading's code index from the store in the background:
/// a bar says how far it has got, Show Usages waits for it, an index that
/// cannot be read is said in the dump bar, and a new revision reads only the
/// functions' usages it has not read.
@MainActor
final class CodePaneIndexTests: XCTestCase {
    /// Holds the reads of functions' usages until it is opened.
    private actor Gate {
        private var open = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private(set) var asked: [[SHA256Digest]] = []

        func pass(_ names: [SHA256Digest]) async {
            asked.append(names.sorted { $0.hex < $1.hex })
            guard !open else { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func release() {
            open = true
            for continuation in waiting { continuation.resume() }
            waiting = []
        }
    }

    private let c = "void ReadLid(void)\n{\n  gPowerState = 1;\n  if (gPowerState != 0) Off();\n}\n"

    private func artifact(offC: String = "void Off(void)\n{\n}\n") throws -> CodeArtifact {
        let text = c as NSString
        var spans: [[Any]] = []
        var at = 0
        while true {
            let r = text.range(of: "gPowerState", options: [], range: NSRange(location: at, length: text.length - at))
            guard r.location != NSNotFound else { break }
            spans.append([r.location, r.length, "global", "0x80000"])
            at = NSMaxRange(r)
        }
        spans.append([text.range(of: "Off").location, 3, "function", "0x300"])
        let json: [String: Any] = [
            "script_version": 13, "ghidra": "12.2",
            "symbols": [["address": "0x80000", "name": "gPowerState", "type": "UINT8", "source": "USER_DEFINED"]],
            "blocks": [["name": "ram", "start": "0x80000", "end": "0x80FFF", "executable": false, "initialized": false]],
            "functions": [
                ["entry": "0x220", "name": "ReadLid", "c": c, "c_spans": spans,
                 "instructions": [["address": "0x220", "bytes": "56", "text": "PUSH ESI"]]],
                ["entry": "0x300", "name": "Off", "c": offC,
                 "instructions": [["address": "0x300", "bytes": "C3", "text": "RET"]]]]]
        return try JSONDecoder().decode(CodeArtifact.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func manifest(_ name: String) -> AnalysisManifest {
        let bytes = Data(count: 0x1000)
        return AnalysisManifest(
            module: ModuleIdentity(sha256: SHA256Digest(data: bytes), size: bytes.count, name: "Ec", kind: "EC",
                                   language: "x86:LE:32:default", imageBase: "0x0"),
            recipe: AnalysisRecipe(id: "code-v13", exporter: 13, ghidra: "12.2", script: "ExportCode.java"),
            artifact: AnalysisArtifact(sha256: SHA256Digest(data: Data(name.utf8)), size: 1,
                                       mediaType: "application/json"),
            analyzedAt: "2026-11-30T00:00:00+00:00",
            stats: AnalysisStats(functions: 2, instructions: 2))
    }

    /// The index a store would make of `artifact`, each function's usages
    /// named by its C, served through `gate`.
    private func source(_ artifact: CodeArtifact, gate: Gate) -> CodeIndexSource {
        let nodes = CodeNodes(artifact: artifact, moduleBytes: nil)
        let names = CodeUsages.Names(artifact: artifact, nodes: nodes)
        var parts: [SHA256Digest: CodeUsages.Part] = [:]
        var functions: [CodeIndexRecord.Function] = []
        for function in artifact.functions {
            let name = SHA256Digest(data: Data("\(function.entry)\(function.c ?? "")".utf8))
            parts[name] = CodeUsages.part(of: function)
            functions.append(.init(entry: function.entry, usages: name))
        }
        let record = CodeIndexRecord(version: CodeIndexRecord.currentVersion, artifact: SHA256Digest(data: Data()),
                                     module: nil, registry: "none", functions: functions,
                                     nodes: SHA256Digest(data: Data("nodes".utf8)))
        let indexNodes = CodeIndexNodes(version: CodeIndexRecord.currentVersion, nodes: nodes,
                                        usages: CodeUsages.part(of: nodes, names: names))
        let served = parts
        return CodeIndexSource(record: { _ in record }, nodes: { _ in indexNodes }, parts: { asked in
            await gate.pass(asked)
            return served.filter { asked.contains($0.key) }
        })
    }

    private func pane(_ artifact: CodeArtifact) -> CodePaneView {
        let view = CodePaneView(manifest: manifest("a"), artifact: artifact, moduleBytes: Data(count: 0x1000),
                                hexView: NSView())
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 500)
        view.layoutSubtreeIfNeeded()
        view.workShownAfter = 0
        return view
    }

    private func settled(_ view: CodePaneView) async throws {
        let deadline = Date().addingTimeInterval(5)
        while view.isIndexing {
            guard Date() < deadline else { return XCTFail("the index was never taken in") }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testShowUsagesWaitsForTheIndexAndTheBarSaysItIsBeingRead() async throws {
        let artifact = try artifact()
        let view = pane(artifact)
        let gate = Gate()
        view.indexSource = source(artifact, gate: gate)
        XCTAssertTrue(view.isIndexing)
        XCTAssertEqual(view.shownWork, "Loading index…")
        XCTAssertTrue(view.state.nodes.nodes.isEmpty, "no node is made here")

        view.showUsages(of: .global(CodeAddress(0x80000)), name: "gPowerState")
        XCTAssertEqual(view.usageTokenForTests, "Usages: gPowerState")
        XCTAssertTrue(view.usageResultsForTests.isEmpty, "nothing listed before the index is here")

        await gate.release()
        try await settled(view)
        XCTAssertNil(view.shownWork)
        XCTAssertEqual(view.usageResultsForTests.map(\.category), ["Defined", "Written by", "Read by"])
        XCTAssertEqual(view.usageResultsForTests.first?.places.first?.name, "Variables")
        XCTAssertFalse(view.state.nodes.nodes.isEmpty, "the nodes are the index's")
    }

    func testAnIndexThatCannotBeReadIsSaidInTheDumpBar() async throws {
        let view = pane(try artifact())
        view.indexSource = CodeIndexSource(
            record: { throw CodeAnalysisError.objectMissing($0.hex) },
            nodes: { _ in throw CodeAnalysisError.objectMissing("") },
            parts: { _ in [:] })
        try await settled(view)
        XCTAssertEqual(view.shownProblem, "No code index: the analysis server is older than this app.")
    }

    private var unreachable: CodeIndexSource {
        CodeIndexSource(record: { throw CodeAnalysisError.objectMissing($0.hex) },
                        nodes: { _ in throw CodeAnalysisError.objectMissing("") }, parts: { _ in [:] })
    }

    /// The server answers after the index could not be read: it is read then,
    /// the problem line goes, and an index taken in is not read once more.
    func testAnIndexThatFailedIsReadWhenTheServerAnswers() async throws {
        let artifact = try artifact()
        let view = pane(artifact)
        view.indexSource = unreachable
        try await settled(view)
        XCTAssertNotNil(view.shownProblem)
        let gate = Gate()
        await gate.release()
        view.readIndexAgain(from: source(artifact, gate: gate))
        try await settled(view)
        XCTAssertNil(view.shownProblem)
        XCTAssertFalse(view.state.nodes.nodes.isEmpty)
        view.readIndexAgain(from: unreachable)
        XCTAssertFalse(view.isIndexing, "an index taken in stays")
    }

    /// The server answers while the reading that will fail is still under
    /// way: it is read again after the failure, and Show Usages waits on.
    func testAServerThatAnswersDuringAFailingReadIsAskedAfterIt() async throws {
        let artifact = try artifact()
        let view = pane(artifact)
        let failing = Gate()
        view.indexSource = CodeIndexSource(
            record: { await failing.pass([$0]); throw CodeAnalysisError.objectMissing($0.hex) },
            nodes: { _ in throw CodeAnalysisError.objectMissing("") }, parts: { _ in [:] })
        view.showUsages(of: .global(CodeAddress(0x80000)), name: "gPowerState")
        let gate = Gate()
        await gate.release()
        view.readIndexAgain(from: source(artifact, gate: gate))
        await failing.release()
        try await settled(view)
        XCTAssertNil(view.shownProblem)
        XCTAssertEqual(view.usageResultsForTests.map(\.category), ["Defined", "Written by", "Read by"])
    }

    func testAnIndexOfAnotherVersionSaysSo() async throws {
        let view = pane(try artifact())
        view.indexSource = CodeIndexSource(
            record: { _ in throw CodeAnalysisError.indexVersion(found: 1, expected: CodeIndexRecord.currentVersion) },
            nodes: { _ in throw CodeAnalysisError.objectMissing("") },
            parts: { _ in [:] })
        try await settled(view)
        XCTAssertEqual(view.shownProblem,
                       "No code index: the analysis server and this app are of different versions. Update the older of the two.")
    }

    func testANewRevisionReadsOnlyTheUsagesItHasNotRead() async throws {
        let first = try artifact()
        let view = pane(first)
        let gate = Gate()
        await gate.release()
        view.indexSource = source(first, gate: gate)
        try await settled(view)
        let firstAsked = await gate.asked
        XCTAssertEqual(firstAsked.first?.count, 2)

        let second = try artifact(offC: "void Off(void)\n{\n  return;\n}\n")
        view.adoptReading(manifest: manifest("b"), model: CodeModel(artifact: second, moduleBytes: nil))
        view.indexSource = source(second, gate: gate)
        try await settled(view)
        let asked = await gate.asked
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(asked.last?.count, 1, "only Off changed")
    }

    func testANodeTheNewIndexLacksGivesTheFunctionsCBack() throws {
        let view = pane(try artifact())
        view.indexNowForTests()
        let variables = try XCTUnwrap(view.state.nodes.nodes.firstIndex { $0.kind == .variable })
        view.selectFunction(at: 0)
        view.selectNode(variables)
        XCTAssertTrue(view.cTextViewForTests.string.contains("UINT8 gPowerState"), view.cTextViewForTests.string)
        view.indexNowForTests(nodes: CodeNodes(nodes: [], registerNames: []))
        XCTAssertNil(view.state.node)
        XCTAssertTrue(view.cTextViewForTests.string.contains("ReadLid"), view.cTextViewForTests.string)
    }

    /// With the node goes what it did to the bar: the ASM/C switch is back, and
    /// so is the listing the reader had chosen before it.
    func testANodeTheNewIndexLacksGivesTheModeSwitchBack() throws {
        let view = pane(try artifact())
        view.indexNowForTests()
        let variables = try XCTUnwrap(view.state.nodes.nodes.firstIndex { $0.kind == .variable })
        view.selectFunction(at: 0)
        view.showDecompiledC(false)
        view.selectNode(variables)
        XCTAssertFalse(view.showsModeSwitchForTests, "a node has only C")
        view.indexNowForTests(nodes: CodeNodes(nodes: [], registerNames: []))
        XCTAssertNil(view.state.node)
        XCTAssertTrue(view.showsModeSwitchForTests)
        XCTAssertFalse(view.showsDecompiledC, "the ASM the reader had chosen")
    }

    /// A new index may number the nodes otherwise — a type the exporter now
    /// exports comes in before them — and a place Back returns to is the
    /// same node, by kind and name, not the one at its old number.
    func testBackReturnsToTheSameNodeAfterANewIndexRenumbersThem() throws {
        let view = pane(try artifact())
        view.indexNowForTests()
        let nodes = view.state.nodes
        let variables = try XCTUnwrap(nodes.nodes.firstIndex { $0.kind == .variable })
        view.selectFunction(at: 0)
        view.jump { view.selectNode(variables) }
        view.jump { view.selectFunction(at: 1) }
        let added = CodeNodes.Node(kind: .type, name: "AAA_NEW", c: "typedef UINT8 AAA_NEW;", level: .full,
                                   gaps: [], address: nil)
        view.indexNowForTests(nodes: CodeNodes(nodes: [added] + nodes.nodes, registerNames: nodes.registerNames,
                                               groups: nodes.groups))
        view.goBack()
        let node = try XCTUnwrap(view.state.node)
        XCTAssertEqual(view.state.nodes.nodes[node].name, nodes.nodes[variables].name)
    }

    /// Usages listed before a new index came open the places they name in
    /// the new one.
    func testUsagesListedBeforeANewIndexOpenTheSameNode() throws {
        let view = pane(try artifact())
        view.indexNowForTests()
        let nodes = view.state.nodes
        view.showUsages(of: .global(CodeAddress(0x80000)), name: "gPowerState")
        let added = CodeNodes.Node(kind: .type, name: "AAA_NEW", c: "typedef UINT8 AAA_NEW;", level: .full,
                                   gaps: [], address: nil)
        view.indexNowForTests(nodes: CodeNodes(nodes: [added] + nodes.nodes, registerNames: nodes.registerNames,
                                               groups: nodes.groups))
        let defined = try XCTUnwrap(view.searchPanel.roots.compactMap { $0 as? CodeSearchPanel.CategoryItem }.first)
        view.searchPanel.choose(defined.children[0])
        let node = try XCTUnwrap(view.state.node)
        XCTAssertEqual(view.state.nodes.nodes[node].kind, .variable)
    }
    /// A reader on a node when another reading of the module comes — a
    /// publish, a new recipe — stays on that node, and Back still leads
    /// where it led.
    func testAReaderOnANodeStaysOnItInTheNextReading() throws {
        let first = try artifact()
        let view = pane(first)
        view.indexNowForTests()
        let nodes = view.state.nodes
        let variables = try XCTUnwrap(nodes.nodes.firstIndex { $0.kind == .variable })
        view.selectFunction(at: 1)
        view.jump { view.selectFunction(at: 0) }
        view.jump { view.selectNode(variables) }
        let history = view.carriedHistory
        let second = try artifact(offC: "void Off(void)\n{\n  return;\n}\n")
        view.adoptReading(manifest: manifest("b"), model: CodeModel(artifact: second, moduleBytes: nil))
        view.selectFunction(at: 0)
        view.adoptHistory(history)
        let added = CodeNodes.Node(kind: .type, name: "AAA_NEW", c: "typedef UINT8 AAA_NEW;", level: .full,
                                   gaps: [], address: nil)
        view.indexNowForTests(nodes: CodeNodes(nodes: [added] + nodes.nodes, registerNames: nodes.registerNames,
                                               groups: nodes.groups))
        let node = try XCTUnwrap(view.state.node, "still on the node")
        XCTAssertEqual(view.state.nodes.nodes[node].name, nodes.nodes[variables].name)
        view.goBack()
        XCTAssertNil(view.state.node)
        XCTAssertEqual(view.state.function, 0)
    }
    /// Usages on screen when another reading comes are not opened by the
    /// old numbering: the list waits for the new index and is listed from it.
    func testUsagesOnScreenWaitForTheNextReadingsIndex() async throws {
        let first = try artifact()
        let view = pane(first)
        let gate = Gate()
        await gate.release()
        view.indexSource = source(first, gate: gate)
        try await settled(view)
        view.showUsages(of: .global(CodeAddress(0x80000)), name: "gPowerState")
        XCTAssertFalse(view.usageResultsForTests.isEmpty)
        let second = try artifact(offC: "void Off(void)\n{\n  return;\n}\n")
        view.adoptReading(manifest: manifest("b"), model: CodeModel(artifact: second, moduleBytes: nil))
        XCTAssertTrue(view.usageResultsForTests.isEmpty, "nothing listed by the old numbering")
        XCTAssertEqual(view.usageTokenForTests, "Usages: gPowerState")
        view.indexSource = source(second, gate: gate)
        try await settled(view)
        XCTAssertEqual(view.usageResultsForTests.map(\.category), ["Defined", "Written by", "Read by"])
    }
}
