import AppKit
import CodeAnalysis
import XCTest
@testable import CodeView

/// The Code tab's other code ahead of the functions: a heading per kind,
/// closed at first, its nodes by name when opened or found, and a node's C
/// on screen when it is chosen.
@MainActor
final class CodeNodesNavigatorTests: XCTestCase {
    private func artifact(_ body: String = "x = GPIO_GPDRB.ACIN;", comment: String = "adapter present") throws -> CodeArtifact {
        try JSONDecoder().decode(CodeArtifact.self, from: Data(#"""
        {"script_version": 13, "ghidra": "12.2",
         "blocks": [{"name": "flash", "start": "0x0", "end": "0xFFF", "executable": true, "initialized": true},
                    {"name": "ram", "start": "0x80000", "end": "0x80FFF", "executable": false, "initialized": false},
                    {"name": "regs", "start": "0xF00000", "end": "0xF0FFFF", "executable": false, "initialized": false}],
         "symbols": [{"address": "0xF01601", "name": "GPIO_GPDRB", "type": "GPDRB_X", "source": "USER_DEFINED"},
                     {"address": "0x80000", "name": "gPowerState", "type": "UINT8", "source": "USER_DEFINED"}],
         "types": [{"name": "GPDRB_X", "path": "/GPDRB_X", "kind": "typedef", "size": 1,
                    "c": "typedef struct _GPDRB_X {\n    UINT8 ACIN : 1; // \#(comment)\n} GPDRB_X;"}],
         "functions": [
          {"entry": "0x220", "name": "ReadLid", "c": "void ReadLid(void)\n{\n    \#(body)\n}\n",
           "instructions": [{"address": "0x220", "bytes": "56", "text": "PUSH ESI"}]}]}
        """#.utf8))
    }

    func testTheKindsHeadTheListClosedAndOpenOnAClickOrASearch() throws {
        var state = CodeReaderState(model: CodeModel(artifact: try artifact(), moduleBytes: nil))
        XCTAssertEqual(Array(state.functionRows.prefix(3)),
                       [.nodeKind(.type), .nodeKind(.peripheral), .node(2)], "the variables are one node, with no heading")
        XCTAssertEqual(state.row(ofFunction: 0), 3, "the functions follow the kinds")
        XCTAssertEqual(state.groupCount(at: 0), 1)
        state.toggleKindExpanded(.peripheral)
        XCTAssertEqual(state.functionRow(at: 2), .node(1))
        XCTAssertEqual(state.nodes.nodes[1].name, "GPIO")
        XCTAssertEqual(state.row(ofFunction: 0), 4)
        state.toggleKindExpanded(.peripheral)
        state.search("gpower")
        XCTAssertEqual(state.functionRows, [.node(2)], "a search finds a variable in the one node")
        state.search("")
        state.selectNode(2)
        XCTAssertEqual(state.node, 2)
        state.selectFunction(0)
        XCTAssertNil(state.node, "a function chosen again takes the C back")
    }

    func testAChosenNodeShowsItsCAndARegisterReadsBrownInAFunctionsC() throws {
        let bytes = Data(count: 0x1000)
        let manifest = AnalysisManifest(
            module: ModuleIdentity(sha256: SHA256Digest(data: bytes), size: bytes.count, name: "Ec", kind: "EC",
                                   language: "x86:LE:32:default", imageBase: "0x0"),
            recipe: AnalysisRecipe(id: "code-v13", exporter: 13, ghidra: "12.2", script: "ExportCode.java"),
            artifact: AnalysisArtifact(sha256: SHA256Digest(data: Data("a".utf8)), size: 1, mediaType: "application/json"),
            analyzedAt: "2026-11-30T00:00:00+00:00",
            stats: AnalysisStats(functions: 1, instructions: 1))
        let view = CodePaneView(manifest: manifest, artifact: try artifact(), moduleBytes: bytes, hexView: NSView())
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 500)
        view.layoutSubtreeIfNeeded()
        view.selectNode(1)
        XCTAssertTrue(view.cTextViewForTests.string.contains("#define GPIO_GPDRB (*(volatile GPDRB_X *)0xF01601)"),
                      view.cTextViewForTests.string)
        view.selectFunction(at: 0)
        let text = try XCTUnwrap(view.cTextViewForTests.textStorage)
        let range = (text.string as NSString).range(of: "GPIO_GPDRB")
        XCTAssertNotEqual(range.location, NSNotFound, text.string)
        XCTAssertEqual(text.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor,
                       NSColor.systemBrown)
    }

    private func pane(_ artifact: CodeArtifact? = nil) throws -> CodePaneView {
        let bytes = Data(count: 0x1000)
        let manifest = AnalysisManifest(
            module: ModuleIdentity(sha256: SHA256Digest(data: bytes), size: bytes.count, name: "Ec", kind: "EC",
                                   language: "x86:LE:32:default", imageBase: "0x0"),
            recipe: AnalysisRecipe(id: "code-v13", exporter: 13, ghidra: "12.2", script: "ExportCode.java"),
            artifact: AnalysisArtifact(sha256: SHA256Digest(data: Data("a".utf8)), size: 1, mediaType: "application/json"),
            analyzedAt: "2026-11-30T00:00:00+00:00",
            stats: AnalysisStats(functions: 1, instructions: 1))
        let view = CodePaneView(manifest: manifest, artifact: try artifact ?? self.artifact(), moduleBytes: bytes,
                                hexView: NSView())
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 500)
        view.layoutSubtreeIfNeeded()
        view.state.toggleKindExpanded(.type)
        view.functionTableForTests.reloadData()
        return view
    }

    /// The node's row stays chosen while its C is on screen, Back returns to
    /// the function's C, and in the call tree a click on the function in
    /// front takes its C back.
    func testANodeKeepsItsRowAndBackAndTheCallTreeReturnToTheFunction() throws {
        let view = try pane()
        let row = try XCTUnwrap(view.state.row(ofNode: 0))
        view.functionTableForTests.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        view.selectNavigatorRow(row)
        XCTAssertEqual(view.state.node, 0)
        view.drawSelection()
        XCTAssertEqual(view.functionTableForTests.selectedRow, row, "the node's row, not the function's")
        view.goBack()
        XCTAssertNil(view.state.node)
        XCTAssertTrue(view.cTextViewForTests.string.contains("ReadLid"), view.cTextViewForTests.string)

        // The order is kept for the next pane: the others' tests start by address.
        view.setFunctionOrder(.calls)
        defer { view.setFunctionOrder(.address) }
        view.selectNode(0)
        let function = try XCTUnwrap(view.state.row(ofFunction: 0))
        view.selectNavigatorRow(function)
        XCTAssertNil(view.state.node, "the function in front takes its C back")
        XCTAssertTrue(view.cTextViewForTests.string.contains("ReadLid"))
    }

    /// A function's comparison on screen makes way for a node chosen, and
    /// comes back with the function.
    func testANodeIsShownOverAFunctionsComparison() throws {
        let view = try pane(try artifact("y = 1;"))
        view.selectFunction(at: 0)
        view.markRevisionChange(from: try artifact(), revision: 7)
        view.setComparisonRevision(7, artifact: try artifact())
        XCTAssertTrue(view.showsRevisionDiff)
        view.selectNode(0)
        XCTAssertFalse(view.showsRevisionDiff, "the node's C, not the function's comparison")
        XCTAssertEqual(view.cTextViewForTests.enclosingScrollView?.isHidden, false)
        XCTAssertTrue(view.cTextViewForTests.string.contains("GPDRB_X"), view.cTextViewForTests.string)
        view.selectFunction(at: 0)
        XCTAssertTrue(view.showsRevisionDiff, "the function's comparison is back")
    }

    /// Leaving a New node for another chooses the other's row, and folding
    /// a group keeps it.
    func testTheChosenNodeKeepsItsRowWhenANewMarkGoesAndWhenAGroupFolds() throws {
        let view = try pane()
        view.markNodeChanges(from: try artifact(comment: "old"))
        view.selectNode(0)
        view.selectNode(2)
        let row = try XCTUnwrap(view.state.row(ofNode: 2))
        XCTAssertEqual(view.functionTableForTests.selectedRow, row, "the node chosen, not the one left")
        XCTAssertTrue(view.cTextViewForTests.string.contains("gPowerState"), view.cTextViewForTests.string)
        view.foldRows { $0.toggleKindExpanded(.peripheral) }
        XCTAssertEqual(view.functionTableForTests.selectedRow, view.state.row(ofNode: 2))
        view.drawNavigator()
        XCTAssertEqual(view.functionTableForTests.selectedRow, view.state.row(ofNode: 2))
    }
}
