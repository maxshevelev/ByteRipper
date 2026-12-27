import Foundation
import XCTest
@testable import CodeAnalysis

/// Where each thing the C names is used, by what the place does with it.
final class CodeUsagesTests: XCTestCase {
    private let c = """
    void Fan(UINT8 Level)
    {
      UINT8 Old;
      Old = gFan;
      gFan = Level;
      gFlags.Busy = 1;
      if (gFlags.Busy != 0) Old++;
      Apply((FAN_STATE *)&gFan, FAN_MAX);
    }
    """

    private func spans() -> [[Any]] {
        let text = c as NSString
        var found: [[Any]] = []
        func all(_ word: String, _ kind: String, _ target: String? = nil) {
            var at = 0
            while true {
                let r = text.range(of: word, options: [], range: NSRange(location: at, length: text.length - at))
                guard r.location != NSNotFound else { break }
                found.append(target.map { [r.location, r.length, kind, $0] } ?? [r.location, r.length, kind])
                at = r.location + r.length
            }
        }
        all("Fan(", "function", "0x100")
        found[found.count - 1][1] = 3
        all("Level", "parameter")
        all("Old", "local")
        all("gFan", "global", "0x80000")
        all("gFlags", "global", "0x80004")
        all("Apply", "function", "0x200")
        all("FAN_STATE", "type")
        all("FAN_MAX", "constant")
        return found
    }

    private func artifact() throws -> CodeArtifact {
        let text = c as NSString
        var fields: [[Any]] = []
        var at = 0
        while true {
            let r = text.range(of: "Busy", options: [], range: NSRange(location: at, length: text.length - at))
            guard r.location != NSNotFound else { break }
            fields.append([r.location, r.length, "FLAGS", 0])
            at = r.location + r.length
        }
        let json: [String: Any] = [
            "script_version": 13,
            "functions": [["entry": "0x100", "name": "Fan", "c": c, "c_spans": spans(), "c_fields": fields,
                           "instructions": [["address": "0x100", "bytes": "C3", "text": "RET"]]]]]
        return try JSONDecoder().decode(CodeArtifact.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// A name as an agent writes it: a function, a global, a type, a
    /// constant, `Type.field`, `Function:local`, an address.
    func testAQueryTakesANameAsTheCWritesIt() throws {
        var usages = CodeUsages()
        usages.add(function: try artifact().functions[0])
        let names = CodeUsages.Names(functions: ["Fan": CodeAddress(0x100), "Apply": CodeAddress(0x200)],
                                     globals: ["gFan": CodeAddress(0x80000), "gFlags": CodeAddress(0x80004)],
                                     types: ["FAN_STATE", "FLAGS"], constants: ["FAN_MAX"])
        let query = CodeIndexQuery(nodes: CodeNodes(nodes: [], registerNames: []), usages: usages, names: names)
        XCTAssertEqual(query.subject(named: "Apply"), .function(CodeAddress(0x200)))
        XCTAssertEqual(query.subject(named: " gFan "), .global(CodeAddress(0x80000)))
        XCTAssertEqual(query.subject(named: "FAN_STATE"), .type("FAN_STATE"))
        XCTAssertEqual(query.subject(named: "FAN_MAX"), .constant("FAN_MAX"))
        XCTAssertEqual(query.subject(named: "FLAGS.Busy"), .field(type: "FLAGS", offset: 0))
        XCTAssertNil(query.subject(named: "FLAGS.Idle"), "a field no C writes")
        XCTAssertEqual(query.subject(named: "Fan:Old"), .local(function: CodeAddress(0x100), name: "Old"))
        XCTAssertEqual(query.subject(named: "0x100:Level"), .local(function: CodeAddress(0x100), name: "Level"))
        XCTAssertNil(query.subject(named: "Fan:Nothing"))
        XCTAssertEqual(query.subject(named: "0x80004"), .global(CodeAddress(0x80004)))
        XCTAssertNil(query.subject(named: "Missing"))
        XCTAssertEqual(query.name(of: .local(function: CodeAddress(0x100), name: "Old")), "Fan:Old")
        XCTAssertEqual(query.name(of: .field(type: "FLAGS", offset: 0)), "FLAGS.Busy")
        XCTAssertEqual(query.name(of: .field(type: "FLAGS", offset: 4)), "FLAGS+0x4")
    }

    func testEachPlaceIsAReadAWriteACallOrTheDefinition() throws {
        let artifact = try artifact()
        var usages = CodeUsages()
        usages.add(function: artifact.functions[0])
        func kinds(_ subject: CodeUsages.Subject) -> [CodeUsages.Kind] { usages.usages(of: subject).map(\.kind) }

        XCTAssertEqual(kinds(.global(CodeAddress(0x80000))), [.write, .read, .read], "gFan = …; = gFan; &gFan")
        XCTAssertEqual(kinds(.global(CodeAddress(0x80004))), [.write, .read], "gFlags.Busy = 1 writes")
        XCTAssertEqual(kinds(.field(type: "FLAGS", offset: 0)), [.write, .read])
        XCTAssertEqual(kinds(.local(function: CodeAddress(0x100), name: "Old")), [.definition, .write, .write],
                       "declared, assigned, stepped")
        XCTAssertEqual(kinds(.local(function: CodeAddress(0x100), name: "Level")), [.definition, .read])
        XCTAssertEqual(kinds(.function(CodeAddress(0x100))), [.definition])
        XCTAssertEqual(kinds(.function(CodeAddress(0x200))), [.call])
        XCTAssertEqual(kinds(.type("FAN_STATE")), [.use])
        XCTAssertEqual(kinds(.constant("FAN_MAX")), [.use])

        let write = try XCTUnwrap(usages.usages(of: .global(CodeAddress(0x80000))).first)
        XCTAssertEqual(write.lineText, "  gFan = Level;")
        XCTAssertEqual(write.rangeInLine, 2..<6)
        XCTAssertEqual(write.place, .function(CodeAddress(0x100)))

        // Taken in again, a function replaces what it held.
        usages.add(function: artifact.functions[0])
        XCTAssertEqual(kinds(.global(CodeAddress(0x80000))).count, 3)
    }

    func testTheNodesHoldTheDefinitions() {
        let nodes = CodeNodes(nodes: [
            .init(kind: .type, name: "FLAGS", c: "typedef struct _FLAGS {\n    UINT8 Busy : 1;\n} FLAGS;",
                  level: .full, gaps: [], address: nil),
            .init(kind: .constant, name: "FAN_LEVEL", c: "typedef enum {\n    FAN_MAX = 7,\n    FAN_OFF = 0\n} FAN_LEVEL;",
                  level: .full, gaps: [], address: nil),
            .init(kind: .variable, name: "Variables",
                  c: "UINT8 gFan; /* at 0x80000 */\nFLAGS gFlags; /* at 0x80004 */",
                  level: .full, gaps: [], address: nil),
            .init(kind: .constant, name: "Table", c: "const STEP Table[2] = { /* at 0x2149C */\n    { GpioEnable, 10 },\n    { gFanStep, 0 }\n};",
                  level: .full, gaps: [], address: nil)], registerNames: [])
        var usages = CodeUsages()
        usages.add(nodes: nodes, names: .init(functions: ["GpioEnable": CodeAddress(0x500)],
                                              globals: ["gFanStep": CodeAddress(0x80010)]))
        let entry = usages.usages(of: .function(CodeAddress(0x500)))
        XCTAssertEqual(entry.map(\.kind), [.read], "a table's entry points at the function")
        XCTAssertEqual(entry.first?.place, .node(3))
        XCTAssertEqual(entry.first?.lineText, "    { GpioEnable, 10 },")
        XCTAssertEqual(usages.usages(of: .global(CodeAddress(0x80010))).map(\.kind), [.read])
        let type = usages.usages(of: .type("FLAGS"))
        XCTAssertEqual(type.map(\.kind), [.definition])
        XCTAssertEqual(type.first?.lineText, "} FLAGS;")
        XCTAssertEqual(usages.usages(of: .constant("FAN_MAX")).map(\.place), [.node(1)])
        XCTAssertEqual(usages.usages(of: .constant("FAN_OFF")).first?.lineText, "    FAN_OFF = 0")
        let fan = try? XCTUnwrap(usages.usages(of: .global(CodeAddress(0x80000))).first)
        XCTAssertEqual(fan?.kind, .definition)
        XCTAssertEqual(fan?.rangeInLine, 6..<10)
        XCTAssertEqual(usages.usages(of: .global(CodeAddress(0x80004))).first?.place, .node(2))
        let table = usages.usages(of: .global(CodeAddress(0x2149C)))
        XCTAssertEqual(table.map(\.kind), [.definition], "a table is defined on its first line")
        XCTAssertEqual(table.first.map { ($0.lineText as NSString).substring(with: NSRange(
            location: $0.rangeInLine.lowerBound, length: $0.rangeInLine.count)) }, "Table")
        XCTAssertEqual(table.first?.place, .node(3))
    }

    /// A datum is defined where its name stands, not where a value that is a
    /// name too does.
    func testADatumWithANameForItsValueIsDefinedAtItsOwnName() throws {
        let nodes = CodeNodes(nodes: [
            .init(kind: .constant, name: "gST",
                  c: "/* The system table */\nconst EFI_SYSTEM_TABLE * gST = NULL; /* at 0x32BB0 */",
                  level: .full, gaps: [], address: nil)], registerNames: [])
        var usages = CodeUsages()
        usages.add(nodes: nodes, names: .init(globals: ["gST": CodeAddress(0x32BB0)]))
        let found = usages.usages(of: .global(CodeAddress(0x32BB0)))
        XCTAssertEqual(found.map(\.kind), [.definition], "and its name is no read of itself")
        let usage = try XCTUnwrap(found.first)
        XCTAssertEqual((nodes.nodes[0].c as NSString).substring(with: usage.range), "gST")
        XCTAssertEqual((usage.lineText as NSString).substring(
            with: NSRange(location: usage.rangeInLine.lowerBound, length: usage.rangeInLine.count)), "gST")
    }

    /// Two subjects read as one: one subject's order, a shared place once.
    func testSeveralSubjectsAreOneList() {
        let nodes = CodeNodes(nodes: [
            .init(kind: .variable, name: "Variables", c: "UINT8 gA; /* at 0x80000 */\nUINT8 gB; /* at 0x80001 */",
                  level: .full, gaps: [], address: nil),
            .init(kind: .constant, name: "Table", c: "const STEP Table[2] = {\n    { gB, 1 },\n    { gA, 0 }\n};",
                  level: .full, gaps: [], address: nil)], registerNames: [])
        var usages = CodeUsages()
        usages.add(nodes: nodes, names: .init(globals: ["gA": CodeAddress(0x80000), "gB": CodeAddress(0x80001)]))
        let both = usages.usages(of: [.global(CodeAddress(0x80000)), .global(CodeAddress(0x80001))])
        XCTAssertEqual(both.map(\.kind), [.definition, .definition, .read, .read])
        XCTAssertEqual(both.filter { $0.kind == .read }.map(\.lineText), ["    { gB, 1 },", "    { gA, 0 }"],
                       "in the order of the C, not one subject after the other")
        XCTAssertEqual(usages.usages(of: [.global(CodeAddress(0x80000)), .global(CodeAddress(0x80000))]).count, 2,
                       "a subject twice is listed once")
    }

    func testAFieldIsDefinedOnItsTypesLine() {
        let nodes = CodeNodes(nodes: [
            .init(kind: .type, name: "STEP",
                  c: "typedef struct _STEP {\n    /* 0x00 */ STEP_Fn * Step; // step\n    /* 0x04 */ UINT8 Busy : 1;\n    /* 0x05 */ UINT8 Name[3];\n} STEP;",
                  level: .full, gaps: [], address: nil)], registerNames: [])
        var usages = CodeUsages()
        usages.add(nodes: nodes, names: .init())
        XCTAssertEqual(usages.usages(of: .field(type: "STEP", offset: 0)).first?.lineText.contains("Step;"), true)
        let busy = usages.usages(of: .field(type: "STEP", offset: 4)).first
        XCTAssertEqual(busy.map { ($0.lineText as NSString).substring(with: NSRange(location: $0.rangeInLine.lowerBound, length: $0.rangeInLine.count)) }, "Busy")
        let name = usages.usages(of: .field(type: "STEP", offset: 5)).first
        XCTAssertEqual(name.map { ($0.lineText as NSString).substring(with: NSRange(location: $0.rangeInLine.lowerBound, length: $0.rangeInLine.count)) }, "Name")
    }
}
