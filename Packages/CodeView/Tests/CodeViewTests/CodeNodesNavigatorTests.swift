import AppKit
import CodeAnalysis
import Find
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

    /// By address the list is the functions alone, with a search too; by
    /// groups the peripherals head it, closed, and a search opens them.
    func testByAddressOnlyFunctionsAreListedAndByGroupsThePeripheralsHeadTheList() throws {
        let artifact = try artifact()
        var state = CodeReaderState(model: CodeModel(artifact: artifact, moduleBytes: nil),
                                    nodes: CodeNodes(artifact: artifact, moduleBytes: nil))
        XCTAssertEqual(state.functionOrder, .address)
        XCTAssertEqual(state.functionRows, [.function(0, level: 0)])
        state.search("gpower")
        XCTAssertEqual(state.functionRows, [], "a variable is not a function")
        state.search("")

        state.show(.groups)
        XCTAssertEqual(state.functionRows, [.nodeKind(.peripheral), .node(0), .node(2), .function(0, level: 0)])
        XCTAssertEqual(state.groupCount(at: 0), 1)
        state.toggleKindExpanded(.peripheral)
        XCTAssertEqual(state.functionRow(at: 1), .node(1))
        XCTAssertEqual(state.nodes.nodes[1].name, "GPIO")
        XCTAssertEqual(state.row(ofFunction: 0), 4)
        state.toggleKindExpanded(.peripheral)
        state.search("gpio")
        XCTAssertTrue(state.functionRows.contains(.node(1)), "a search opens the peripherals: \(state.functionRows)")
        state.search("gpower")
        XCTAssertEqual(state.functionRows, [.node(2)], "a search finds a variable in its group")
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
        view.indexNowForTests()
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

    func paneForTests() throws -> CodePaneView { try pane() }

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
        view.indexNowForTests()
        return view
    }

    /// The node's row stays chosen while its C is on screen, Back returns to
    /// the function's C, and in the call tree a click on the function in
    /// front takes its C back.
    func testANodeKeepsItsRowAndBackAndTheCallTreeReturnToTheFunction() throws {
        let view = try pane()
        // The order is kept for the next pane: the others' tests start by address.
        view.setFunctionOrder(.groups)
        defer { view.setFunctionOrder(.address) }
        let row = try XCTUnwrap(view.state.row(ofNode: 0))
        view.functionTableForTests.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        view.selectNavigatorRow(row)
        XCTAssertEqual(view.state.node, 0)
        view.drawSelection()
        XCTAssertEqual(view.functionTableForTests.selectedRow, row, "the node's row, not the function's")
        view.goBack()
        XCTAssertNil(view.state.node)
        XCTAssertTrue(view.cTextViewForTests.string.contains("ReadLid"), view.cTextViewForTests.string)

        view.setFunctionOrder(.calls)
        view.selectNode(0)
        let function = try XCTUnwrap(view.state.row(ofFunction: 0))
        view.selectNavigatorRow(function)
        XCTAssertNil(view.state.node, "the function in front takes its C back")
        XCTAssertTrue(view.cTextViewForTests.string.contains("ReadLid"))
    }

    /// A search hit or a usage opened in a function shown as a comparison is
    /// selected in the comparison's current side.
    func testAHitIsSelectedInTheComparison() throws {
        let view = try pane(try artifact("y = 1;\\n    gPowerState = 2;"))
        view.selectFunction(at: 0)
        view.markRevisionChange(from: try artifact(), revision: 7)
        view.setComparisonRevision(7, artifact: try artifact())
        XCTAssertTrue(view.showsRevisionDiff)
        let c = try XCTUnwrap(view.currentModelForTest.functions[0].c) as NSString
        let word = c.range(of: "gPowerState")
        let hit = TextSearchHit(range: UInt64(word.location)..<UInt64(NSMaxRange(word)), line: 3,
                                lineText: "gPowerState = 2;", rangeInLine: 0..<11)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        let list = NSTextField()
        view.addSubview(list)
        window.makeFirstResponder(list)
        let keyboard = window.firstResponder
        view.openSearchHit(.function(0), hit: hit)
        XCTAssertTrue(window.firstResponder === keyboard, "the list keeps the keyboard")
        XCTAssertTrue(view.showsRevisionDiff, "the comparison stays")
        XCTAssertEqual((view.diffText as NSString).substring(with: view.diffSelectedRange), "gPowerState")
    }

    /// The comparison's right-click menu is the pane's: Show Usages on an
    /// indexed name of the revision on screen, Copy for a selection, and
    /// never the text view's own.
    func testTheComparisonHasThePanesMenu() throws {
        let view = try pane(try artifact("y = 1;\\n    gPowerState = 2;"))
        view.selectFunction(at: 0)
        view.markRevisionChange(from: try artifact(), revision: 7)
        view.setComparisonRevision(7, artifact: try artifact())
        view.indexNowForTests()
        XCTAssertTrue(view.showsRevisionDiff)
        let shown = view.diffText as NSString
        // The function's own name in its signature: an indexed name of the
        // revision on screen (the test's C holds no other link).
        let name = shown.range(of: "ReadLid").location
        let menu = try XCTUnwrap(view.diffMenu(at: name + 1))
        XCTAssertTrue(menu.items.contains { $0.title == "Show Usages" }, "\(menu.items.map(\.title))")
        XCTAssertFalse(menu.items.contains { $0.title.hasPrefix("Look Up") })
        let old = shown.range(of: "x = GPIO_GPDRB.ACIN").location
        view.diffView.textView.setSelectedRange(NSRange(location: old, length: 4))
        XCTAssertEqual(view.diffMenu(at: old)?.items.map(\.title), ["Copy"])
        view.diffView.textView.setSelectedRange(NSRange(location: old, length: 0))
        XCTAssertNil(view.diffMenu(at: old + 1), "nothing to offer, no menu at all")
        // Right-clicked, a word is selected, on either revision's lines.
        XCTAssertEqual(view.diffMenu(at: old + 5)?.items.map(\.title), ["Copy"])
        XCTAssertEqual(view.diffView.textView.selectedRange(), shown.range(of: "GPIO_GPDRB"))
        _ = view.diffMenu(at: name + 1)
        XCTAssertEqual(view.diffView.textView.selectedRange(), shown.range(of: "ReadLid"))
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

    /// A review group's variables are shown as Variables: the group around
    /// them names them; the node keeps the group's name to be known by.
    func testAGroupsVariablesAreCalledVariables() {
        var grouped = CodeNodes.Node(kind: .variable, name: "TickJobDue", c: "UINT8 gTickJobDue;", level: .full,
                                     gaps: [], address: nil)
        grouped.grouping = .review
        grouped.group = "TickJobDue"
        XCTAssertEqual(CodePaneView.shownName(of: grouped), "Variables")
        XCTAssertEqual(CodePaneView.nodeKey(grouped), "variable:TickJobDue")
        var rest = grouped
        rest = CodeNodes.Node(kind: .variable, name: "Other variables", c: "", level: .full, gaps: [], address: nil)
        rest.grouping = .rest
        XCTAssertEqual(CodePaneView.shownName(of: rest), "Other variables")
        let type = CodeNodes.Node(kind: .type, name: "HOST_CMD", c: "", level: .full, gaps: [], address: nil)
        XCTAssertEqual(CodePaneView.shownName(of: type), "HOST_CMD")
    }

    /// A node a revision added or changed wears New and has no comparison:
    /// the plate says why, and goes once the node has been left.
    func testANewNodeHasThePlateThatSaysWhy() throws {
        let view = try pane(try artifact())
        view.indexNowForTests()
        let nodes = view.state.nodes
        view.markRevisionChange(from: try artifact(), revision: 7)
        let added = CodeNodes.Node(kind: .type, name: "HostCmd", c: "typedef UINT8 HostCmd;", level: .full,
                                   gaps: [], address: nil)
        let first = nodes.nodes[0]
        var changed = CodeNodes.Node(kind: first.kind, name: first.name, c: first.c + "\n/* changed */",
                                     level: first.level, gaps: first.gaps, address: first.address)
        changed.group = first.group
        view.indexNowForTests(nodes: CodeNodes(nodes: [added, changed] + nodes.nodes.dropFirst(),
                                               registerNames: nodes.registerNames, groups: nodes.groups))
        view.selectFunction(at: 0)
        view.selectNode(0)
        XCTAssertTrue(view.newBannerIsShown)
        XCTAssertEqual(view.newBannerTitle, "New entry against r7")
        XCTAssertEqual(view.newBannerBullets, ["The entry is not in r7: this revision added it."])
        view.selectNode(1)
        XCTAssertEqual(view.newBannerBullets,
                       ["Its C reads otherwise than in r7. A comparison is drawn for functions only."])
        view.selectNode(0)
        XCTAssertFalse(view.newBannerIsShown, "left once, seen")
        view.selectFunction(at: 0)
        XCTAssertFalse(view.newBannerIsShown)
    }

    /// A revision that changes the node on screen puts its plate up there
    /// and then, without the node chosen again.
    func testAMarkUnderTheNodeOnScreenPutsThePlateUp() throws {
        let view = try pane(try artifact())
        view.indexNowForTests()
        let nodes = view.state.nodes
        view.selectFunction(at: 0)
        view.selectNode(0)
        XCTAssertFalse(view.newBannerIsShown)
        view.markRevisionChange(from: try artifact(), revision: 7)
        let first = nodes.nodes[0]
        var changed = CodeNodes.Node(kind: first.kind, name: first.name, c: first.c + "\n/* changed */",
                                     level: first.level, gaps: first.gaps, address: first.address)
        changed.group = first.group
        view.indexNowForTests(nodes: CodeNodes(nodes: [changed] + nodes.nodes.dropFirst(),
                                               registerNames: nodes.registerNames, groups: nodes.groups))
        XCTAssertEqual(view.state.node, 0)
        XCTAssertTrue(view.newBannerIsShown)
        XCTAssertEqual(view.newBannerTitle, "New entry against r7")
    }

    /// Leaving a New node for another chooses the other's row, and folding
    /// a group keeps it.
    func testTheChosenNodeKeepsItsRowWhenANewMarkGoesAndWhenAGroupFolds() throws {
        let view = try pane()
        view.setFunctionOrder(.groups)
        defer { view.setFunctionOrder(.address) }
        view.markNodeChanges(from: CodeNodes(artifact: try artifact(comment: "old"), moduleBytes: Data(count: 0x1000)))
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

/// By groups a peripheral stands in under its kind's heading as far as a
/// variable under Other does: both headings carry a chevron. In a module
/// the review did not divide, a variable stands in line with the functions.
@MainActor
final class CodeNodesGroupIndentTests: XCTestCase {
    func testAPeripheralUnderItsHeadingIsSetInAsANodeUnderOther() throws {
        let tests = CodeNodesNavigatorTests()
        let view = try tests.paneForTests()
        view.setFunctionOrder(.groups)
        defer { view.setFunctionOrder(.address) }
        let nodes = view.state.nodes.nodes
        let peripheral = try XCTUnwrap(nodes.firstIndex { $0.kind == .peripheral })
        let variable = try XCTUnwrap(nodes.firstIndex { $0.kind == .variable })
        if !view.state.isKindExpanded(.peripheral) { view.state.toggleKindExpanded(.peripheral) }
        let table = view.functionTableForTests
        let column = try XCTUnwrap(table.tableColumns.firstIndex { $0.identifier.rawValue == "function" })
        func indent(_ row: Int?) throws -> CGFloat {
            let row = try XCTUnwrap(row, "listed")
            let cell = try XCTUnwrap(table.view(atColumn: column, row: row, makeIfNecessary: true) as? CodeNavigatorCell)
            return cell.indent
        }
        // A module the review did not divide: a variable stands in line with
        // the functions, under no heading.
        XCTAssertTrue(view.state.nodes.groups.isEmpty, "the fixture has no review group")
        table.reloadData()
        XCTAssertEqual(try indent(view.state.row(ofNode: variable)), try indent(view.state.row(ofFunction: 0)))
        XCTAssertEqual(try indent(view.state.row(ofNode: variable)), CodeNavigatorCell.disclosureRoom)
        // Divided: the variable is under Other, as far in as the peripheral.
        let current = view.state.nodes
        view.indexNowForTests(nodes: CodeNodes(nodes: current.nodes, registerNames: current.registerNames,
                                               groups: [.init(name: "Elsewhere", description: nil, functions: [])]))
        if !view.state.isOtherExpanded { view.state.toggleOtherExpanded() }
        table.reloadData()
        XCTAssertEqual(try indent(view.state.row(ofNode: peripheral)), try indent(view.state.row(ofNode: variable)))
        XCTAssertGreaterThan(try indent(view.state.row(ofNode: peripheral)), CodeNavigatorCell.disclosureRoom)
    }
}

/// Show Usages: the Search tab lists a thing's places by what they do with
/// it, under a `usage` token that, taken away, gives the search back.
@MainActor
final class CodeUsagesTabTests: XCTestCase {
    /// Data at an address is a field of the structure a global there is
    /// typed with — an EC RAM field — or the global itself.
    func testTheUsagesOfDataAtAnAddressAreItsFieldsOrItsGlobals() throws {
        let json: [String: Any] = [
            "script_version": 13, "ghidra": "12.2",
            "symbols": [["address": "0x80400", "name": "gEcRam", "type": "EC_RAM", "source": "USER_DEFINED"],
                        ["address": "0x80000", "name": "gPowerState", "type": "UINT8", "source": "USER_DEFINED"],
                        ["address": "0x80100", "name": "gFanMode", "type": "FAN_MODE", "source": "USER_DEFINED"]],
            "types": [["name": "EC_RAM", "kind": "typedef", "size": 0x100,
                       "c": "typedef struct _EC_RAM {\n    UINT8 Fan;\n} EC_RAM;"],
                      ["name": "FAN_MODE", "kind": "typedef", "size": 1, "c": "typedef UINT8 FAN_MODE;"]],
            "functions": [["entry": "0x220", "name": "F", "c": "void F(void)\n{\n}\n",
                           "instructions": [["address": "0x220", "bytes": "C3", "text": "RET"]]]]]
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: JSONSerialization.data(withJSONObject: json))
        let bytes = Data(count: 0x1000)
        let manifest = AnalysisManifest(
            module: ModuleIdentity(sha256: SHA256Digest(data: bytes), size: bytes.count, name: "Ec", kind: "EC",
                                   language: "x86:LE:32:default", imageBase: "0x0"),
            recipe: AnalysisRecipe(id: "code-v13", exporter: 13, ghidra: "12.2", script: "ExportCode.java"),
            artifact: AnalysisArtifact(sha256: SHA256Digest(data: Data("a".utf8)), size: 1, mediaType: "application/json"),
            analyzedAt: "2026-11-30T00:00:00+00:00",
            stats: AnalysisStats(functions: 1, instructions: 1))
        let view = CodePaneView(manifest: manifest, artifact: artifact, moduleBytes: bytes, hexView: NSView())
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 500)
        view.layoutSubtreeIfNeeded()
        view.indexNowForTests()
        view.showUsages(ofDataAt: CodeAddress(0x8042A), name: "Fan")
        XCTAssertEqual(view.shownUsages?.subjects, [.field(type: "EC_RAM", offset: 0x2A)])
        XCTAssertEqual(view.shownUsages?.name, "EC_RAM.Fan")
        view.showUsages(ofDataAt: CodeAddress(0x80400), name: "HostCmd")
        XCTAssertEqual(view.shownUsages?.subjects, [.field(type: "EC_RAM", offset: 0)], "the first field too")
        view.showUsages(ofDataAt: CodeAddress(0x80000), name: "gPowerState")
        XCTAssertEqual(view.shownUsages?.subjects, [.global(CodeAddress(0x80000))])
        view.showUsages(ofDataAt: CodeAddress(0x80100), name: "gFanMode")
        XCTAssertEqual(view.shownUsages?.subjects, [.global(CodeAddress(0x80100))], "a scalar typedef is the global")
        view.showUsages(ofDataAt: CodeAddress(0x80400), width: 2, name: "HostCmd")
        XCTAssertEqual(view.shownUsages?.subjects, [.field(type: "EC_RAM", offset: 0), .field(type: "EC_RAM", offset: 1)],
                       "a row two bytes wide: every field it spans")
    }

    func testTheUsagesOfAGlobalAreListedByCategoryUnderAToken() throws {
        let c = "void ReadLid(void)\n{\n  gPowerState = 1;\n  if (gPowerState != 0) Off();\n}\n"
        let text = c as NSString
        var spans: [[Any]] = []
        var at = 0
        while true {
            let r = text.range(of: "gPowerState", options: [], range: NSRange(location: at, length: text.length - at))
            guard r.location != NSNotFound else { break }
            spans.append([r.location, r.length, "global", "0x80000"])
            at = NSMaxRange(r)
        }
        spans.append([text.range(of: "ReadLid").location, 7, "function", "0x220"])
        spans.append([text.range(of: "Off").location, 3, "function", "0x300"])
        let json: [String: Any] = [
            "script_version": 13, "ghidra": "12.2",
            "symbols": [["address": "0x80000", "name": "gPowerState", "type": "UINT8", "source": "USER_DEFINED"]],
            "blocks": [["name": "ram", "start": "0x80000", "end": "0x80FFF", "executable": false, "initialized": false]],
            "functions": [
                ["entry": "0x220", "name": "ReadLid", "c": c, "c_spans": spans,
                 "instructions": [["address": "0x220", "bytes": "56", "text": "PUSH ESI"]]],
                ["entry": "0x300", "name": "Off", "c": "void Off(void)\n{\n}\n",
                 "instructions": [["address": "0x300", "bytes": "C3", "text": "RET"]]]]]
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: JSONSerialization.data(withJSONObject: json))
        let bytes = Data(count: 0x1000)
        let manifest = AnalysisManifest(
            module: ModuleIdentity(sha256: SHA256Digest(data: bytes), size: bytes.count, name: "Ec", kind: "EC",
                                   language: "x86:LE:32:default", imageBase: "0x0"),
            recipe: AnalysisRecipe(id: "code-v13", exporter: 13, ghidra: "12.2", script: "ExportCode.java"),
            artifact: AnalysisArtifact(sha256: SHA256Digest(data: Data("a".utf8)), size: 1, mediaType: "application/json"),
            analyzedAt: "2026-11-30T00:00:00+00:00",
            stats: AnalysisStats(functions: 2, instructions: 2))
        let view = CodePaneView(manifest: manifest, artifact: artifact, moduleBytes: bytes, hexView: NSView())
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 500)
        view.layoutSubtreeIfNeeded()
        view.indexNowForTests()

        view.showUsages(of: .global(CodeAddress(0x80000)), name: "gPowerState")
        XCTAssertEqual(view.usageTokenForTests, "Usages: gPowerState")
        XCTAssertFalse(view.showsSearchQueryForTests)
        let results = view.usageResultsForTests
        XCTAssertEqual(results.map(\.category), ["Defined", "Written by", "Read by"])
        XCTAssertEqual(results[0].places.first?.name, "Variables")
        XCTAssertEqual(results[1].places.first?.lines, ["gPowerState = 1;"])
        XCTAssertEqual(results[2].places.first?.name, "ReadLid")

        view.showUsages(of: .function(CodeAddress(0x300)), name: "Off")
        XCTAssertEqual(view.usageResultsForTests.map(\.category), ["Defined", "Called by"])

        // The right-click menu on a name offers the same.
        view.selectFunction(at: 0)
        let place = (view.cTextViewForTests.string as NSString).range(of: "gPowerState = 1").location
        let menu = try XCTUnwrap(view.cMenu(at: place))
        XCTAssertTrue(menu.items.contains { $0.title == "Show Usages" }, "\(menu.items.map { $0.title })")

        view.cancelUsagesForTests()
        XCTAssertTrue(view.showsSearchQueryForTests, "the search is back")
        XCTAssertNil(view.usageTokenForTests)
    }
}

/// A node's C reads as a function's does: its names explain themselves, a
/// table's function is a link, and the usages and the search find them.
@MainActor
final class CodeNodeNavigationTests: XCTestCase {
    /// Copy Name, Show Usages and Add Annotation… are in the menu of every
    /// row of the list of code but a heading: a function, a type, an enum, a
    /// table, a group of variables, a peripheral. The usages of a record are
    /// those of all it defines.
    func testEveryRowOfTheCodeListHasTheSameCommands() throws {
        let json: [String: Any] = [
            "script_version": 13, "ghidra": "12.2", "program": ["language": "NDS32:LE:32:default"],
            "functions": [["entry": "0x220", "name": "SetFan", "c": "void SetFan(void)\n{\n}\n",
                           "instructions": [["address": "0x220", "bytes": "C3", "text": "RET"]]]]]
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: JSONSerialization.data(withJSONObject: json))
        func node(_ kind: CodeNodes.Kind, _ name: String, _ c: String, _ address: UInt64? = nil) -> CodeNodes.Node {
            CodeNodes.Node(kind: kind, name: name, c: c, level: .full, gaps: [], address: address.map { CodeAddress($0) })
        }
        let nodes = [
            node(.type, "FAN", "typedef struct _FAN {\n    /* 0x00 */ UINT8 Duty;\n} /* size 0x1 */ FAN;"),
            node(.peripheral, "PWM", "volatile UINT8 Dcr0; /* at 0xF000 */\nvolatile UINT8 Dcr1; /* at 0xF001 */", 0xF000),
            node(.variable, "Fan", "UINT8 gDuty; /* at 0x80000 */\nUINT8 gRpm; /* at 0x80001 */", 0x80000),
            node(.constant, "FAN_MODE", "typedef enum _FAN_MODE {\n    FanOff = 0,\n    FanOn = 1\n} FAN_MODE;"),
            node(.constant, "FanTable", "const UINT8 FanTable[2] = { /* at 0x800 */\n    1, 2\n};", 0x800)
        ]
        let bytes = Data(count: 0x1000)
        let manifest = AnalysisManifest(
            module: ModuleIdentity(sha256: SHA256Digest(data: bytes), size: bytes.count, name: "Ec", kind: "EC",
                                   language: "x86:LE:32:default", imageBase: "0x0"),
            recipe: AnalysisRecipe(id: "code-v13", exporter: 13, ghidra: "12.2", script: "ExportCode.java"),
            artifact: AnalysisArtifact(sha256: SHA256Digest(data: Data("b".utf8)), size: 1, mediaType: "application/json"),
            analyzedAt: "2026-12-17T00:00:00+00:00", stats: AnalysisStats(functions: 1, instructions: 1))
        let view = CodePaneView(manifest: manifest, artifact: artifact, moduleBytes: bytes, hexView: NSView())
        view.onAnnotate = { _, _ in }
        view.indexNowForTests(nodes: CodeNodes(nodes: nodes, registerNames: []))
        view.state.show(.groups)
        for kind in CodeNodes.Kind.allCases where !view.state.isKindExpanded(kind) { view.state.toggleKindExpanded(kind) }

        var seen = Set<Int>()
        var functions = 0
        for row in 0..<view.state.rowCount {
            let item = try XCTUnwrap(view.state.functionRow(at: row))
            let menu = NSMenu()
            view.fill(menu, forRow: row, of: view.functionTable)
            guard !item.isHeading else { XCTAssertTrue(menu.items.isEmpty); continue }
            XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title),
                           ["Copy Name", "Show Usages", "Add Annotation…"], "\(item)")
            if let node = item.node { seen.insert(node) } else { functions += 1 }
        }
        XCTAssertEqual(seen, Set(nodes.indices))
        XCTAssertEqual(functions, 1)

        let globals = { (addresses: [UInt64]) in addresses.map { CodeUsages.Subject.global(CodeAddress($0)) } }
        XCTAssertEqual(view.subjects(ofRecord: nodes[0].key), [.type("FAN")])
        XCTAssertEqual(view.subjects(ofRecord: nodes[1].key), globals([0xF000, 0xF001]))
        XCTAssertEqual(view.subjects(ofRecord: nodes[2].key), globals([0x80000, 0x80001]))
        XCTAssertEqual(Set(view.subjects(ofRecord: nodes[3].key)), [.type("FAN_MODE"), .constant("FanOff"), .constant("FanOn")])
        XCTAssertEqual(view.subjects(ofRecord: nodes[4].key), globals([0x800]))
        view.showUsages(ofRecord: nodes[2].key, name: "Fan")
        XCTAssertEqual(view.usageTokenForTests, "Usages: Fan")
        XCTAssertEqual(view.usageResultsForTests.first?.places.first?.lines.count, 2, "both variables")
    }

    func testATablesNamesLeadWhereAFunctionsDo() throws {
        let json: [String: Any] = [
            "script_version": 13, "ghidra": "12.2",
            "program": ["language": "NDS32:LE:32:default"],
            "blocks": [["name": "flash", "start": "0x0", "end": "0xFFF", "executable": true, "initialized": true]],
            "symbols": [["address": "0x800", "name": "PwrSeqTable", "type": "PWR_STEP[2]", "source": "USER_DEFINED"]],
            "types": [["name": "PWR_STEP", "path": "/PWR_STEP", "kind": "struct", "size": 8,
                       "c": "typedef struct _PWR_STEP {\n    /* 0x00 */ PWR_FN * Step;\n    /* 0x04 */ UINT32 Delay;\n} /* size 0x8 */ PWR_STEP;"]],
            "functions": [
                ["entry": "0x220", "name": "GpioEnableSyson", "c": "void GpioEnableSyson(void)\n{\n}\n",
                 "instructions": [["address": "0x220", "bytes": "C3", "text": "RET"]]]]]
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: JSONSerialization.data(withJSONObject: json))
        let bytes = Data(count: 0x1000)
        let manifest = AnalysisManifest(
            module: ModuleIdentity(sha256: SHA256Digest(data: bytes), size: bytes.count, name: "Ec", kind: "EC",
                                   language: "x86:LE:32:default", imageBase: "0x0"),
            recipe: AnalysisRecipe(id: "code-v13", exporter: 13, ghidra: "12.2", script: "ExportCode.java"),
            artifact: AnalysisArtifact(sha256: SHA256Digest(data: Data("a".utf8)), size: 1, mediaType: "application/json"),
            analyzedAt: "2026-11-30T00:00:00+00:00",
            stats: AnalysisStats(functions: 1, instructions: 1))
        let view = CodePaneView(manifest: manifest, artifact: artifact, moduleBytes: bytes, hexView: NSView())
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 500)
        view.layoutSubtreeIfNeeded()
        view.indexNowForTests(nodes: CodeNodes(artifact: artifact) { address, count in
            address.value == 0x800 && count == 16 ? [0x20, 0x02, 0, 0, 10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0] : nil
        })
        let nodes = view.state.nodes.nodes
        let table = try XCTUnwrap(nodes.firstIndex { $0.c.contains("GpioEnableSyson") }, "\(nodes.map(\.c))")
        view.selectNode(table)
        XCTAssertEqual(view.functionLabel.stringValue, "PwrSeqTable", "the header names the node")
        let shown = view.cTextViewForTests.string as NSString
        let tokens = view.shownCTokens
        let function = shown.range(of: "GpioEnableSyson")
        XCTAssertEqual(tokens.first { $0.start == function.location }?.link, .function(0), "the table's entry is a link")
        let type = shown.range(of: "PWR_STEP")
        XCTAssertTrue(view.cTextViewForTests.explainable.contains(type), "the type explains itself")

        // ⌘-click on the type goes to its definition, as on a call; Back returns.
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: .command,
                                                     timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 1))
        XCTAssertTrue(view.clickC(at: type.location + 1, event: event))
        let typeNode = try XCTUnwrap(nodes.firstIndex { $0.kind == .type && $0.name == "PWR_STEP" })
        XCTAssertEqual(view.state.node, typeNode)
        let selected = (view.cTextViewForTests.string as NSString).substring(with: view.cTextViewForTests.selectedRange())
        XCTAssertEqual(selected, "PWR_STEP", "the definition's name is selected")
        view.goBack()
        XCTAssertEqual(view.state.node, table)

        view.showUsages(of: .function(CodeAddress(0x220)), name: "GpioEnableSyson")
        let results = view.usageResultsForTests
        XCTAssertEqual(results.map(\.category), ["Defined", "Referenced by"])
        XCTAssertEqual(results[1].places.first?.name, nodes[table].name)
        XCTAssertEqual(view.usageMarksForTests[nodes[table].name], "node.constant.\(nodes[table].level)",
                       "the table wears its kind's sign")
        view.selectFunction(at: 0)
        XCTAssertEqual(view.functionLabel.stringValue, "GpioEnableSyson")

        // The table's popover leads to where it is defined, beside its usages.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let explained = try XCTUnwrap(view.currentModelForTest.explanation(ofGlobal: CodeAddress(0x800)))
        view.showExplanation(explained, relativeTo: NSRect(x: 10, y: 10, width: 10, height: 10), of: view)
        let popover = try XCTUnwrap(view.explanationPopover)
        XCTAssertEqual(popover.footButtons, ["Jump to Definition", "Show Usages"])
        try XCTUnwrap(popover.onGoToDefinition)()
        XCTAssertEqual(view.state.node, table, "the table's node, where its first line defines it")

        // A type's popover lists its usages too.
        let ofType = try XCTUnwrap(view.currentModelForTest.explanation(ofName: "PWR_STEP", kind: .type, link: nil))
        view.showExplanation(ofType, relativeTo: NSRect(x: 10, y: 10, width: 10, height: 10), of: view)
        XCTAssertTrue(try XCTUnwrap(view.explanationPopover).footButtons.contains("Show Usages"))

        // So does the menu of each row of the list: a function, a type, a table.
        func row(_ matches: (CodeReaderState.FunctionRow) -> Bool) throws -> Int {
            try XCTUnwrap((0..<view.state.rowCount).first { view.state.functionRow(at: $0).map(matches) == true })
        }
        view.state.show(.address)
        view.onAnnotate = { _, _ in }
        let list = view.functionTable
        func items(_ row: Int) -> [String] {
            let menu = NSMenu()
            view.fill(menu, forRow: row, of: list)
            return menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        }
        XCTAssertEqual(items(try row { $0.function == 0 }), ["Copy Name", "Show Usages", "Add Annotation…"])
        view.state.show(.groups)
        for (node, subject) in [(typeNode, CodeUsages.Subject.type("PWR_STEP")), (table, .global(CodeAddress(0x800)))] {
            if !(0..<view.state.rowCount).contains(where: { view.state.functionRow(at: $0)?.node == node }) {
                view.state.toggleKindExpanded(nodes[node].kind)
            }
            XCTAssertEqual(items(try row { $0.node == node }), ["Copy Name", "Show Usages", "Add Annotation…"])
            XCTAssertEqual(view.subjects(ofRecord: nodes[node].key), [subject])
        }

        // An annotation on a record heads its C, and what stands in the C is
        // still found under it; the card's double-click opens the record.
        view.selectFunction(at: 0)
        view.setNotes([CodeNote(id: "a1", title: "Order", note: "S5 to S0.",
                                location: CodeLocation(record: nodes[table].key), byPerson: true)])
        view.go(to: CodeLocation(record: nodes[table].key))
        XCTAssertEqual(view.state.node, table)
        XCTAssertTrue(view.decompiledText.hasPrefix("// ◆ a1 Order — S5 to S0.\n\n"), view.decompiledText)
        let called = (view.decompiledText as NSString).range(of: "GpioEnableSyson")
        XCTAssertEqual(view.usageTarget(at: called.location)?.0, .function(CodeAddress(0x220)))
        XCTAssertTrue(items(try row { $0.node == table }).contains("Open Annotation “Order”"))
        view.setNotes([])
        XCTAssertFalse(view.decompiledText.contains("◆"), "the note gone, the C is drawn without it")
    }
}

extension CodeUsagesTabTests {
    /// A search of the module gives the field back at once.
    func testEndingTheUsagesGivesTheSearchBack() throws {
        let view = CodePaneView(manifest: AnalysisManifest(
            module: ModuleIdentity(sha256: SHA256Digest(data: Data(count: 16)), size: 16, name: "Ec", kind: "EC",
                                   language: "x86:LE:32:default", imageBase: "0x0"),
            recipe: AnalysisRecipe(id: "code-v13", exporter: 13, ghidra: "12.2", script: "ExportCode.java"),
            artifact: AnalysisArtifact(sha256: SHA256Digest(data: Data("a".utf8)), size: 1, mediaType: "application/json"),
            analyzedAt: "2026-11-30T00:00:00+00:00", stats: AnalysisStats(functions: 0, instructions: 0)),
            artifact: try JSONDecoder().decode(CodeArtifact.self, from: Data(#"{"script_version": 13, "functions": []}"#.utf8)),
            moduleBytes: nil, hexView: NSView())
        view.showUsages(of: .type("T"), name: "T")
        XCTAssertFalse(view.showsSearchQueryForTests)
        view.endUsages()
        XCTAssertTrue(view.showsSearchQueryForTests)
        XCTAssertNil(view.usageTokenForTests)
    }
}
