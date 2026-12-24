import Foundation
import XCTest
@testable import CodeAnalysis

/// `Design/TOOL_CONTRACTS.md` §7.1 and §7.6: a new entry names what its
/// function calls so that §7.2 finds the function to be that entry.
final class NewEntryCalleeTests: XCTestCase {
    private var root: URL!
    private var store: ContentStore!
    private let recipe = AnalysisRecipe(id: "code-v10-types2-ghidra-12.2", exporter: 10, ghidra: "12.2", script: "ExportCode.java")
    private let caller = LibraryBody(size: 0x15, full: "00000000000000aa", specific: "0000000000000001")
    private let callee = LibraryBody(size: 0x16, full: "00000000000000bb", specific: "0000000000000002")
    private let third = LibraryBody(size: 0x17, full: "00000000000000cc", specific: "0000000000000003")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("NewEntryCalleeTests-\(UUID().uuidString)", isDirectory: true)
        store = try ContentStore(root: root)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func module(_ name: String) -> ModuleIdentity {
        ModuleIdentity(sha256: SHA256Digest(data: Data(name.utf8)), size: 4, name: name, kind: "pe32", language: "x86:LE:64:default")
    }

    private func artifact(_ functions: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "script_version": 10, "ghidra": "12.2", "program": ["language": "x86:LE:64:default", "image_base": "0x0"],
            "blocks": [["start": "0x0", "end": "0xFFFF"]], "functions": functions], options: .sortedKeys)
    }

    private func function(_ body: LibraryBody, _ name: String, at entry: UInt64, _ instruction: [String: Any]) -> [String: Any] {
        var row = instruction
        row["address"] = String(format: "0x%llX", entry)
        return ["entry": String(format: "0x%llX", entry), "name": name, "name_source": "USER_DEFINED", "c": "text of \(name)",
                "body": body.key, "instructions": [row]]
    }

    private func relative(_ to: UInt64, _ next: UInt64) -> String {
        let far = UInt32(truncatingIfNeeded: to &- next)
        return (0..<4).map { String(format: "%02X", (far >> (8 * UInt32($0))) & 0xFF) }.joined(separator: " ")
    }

    private func call(_ to: UInt64, at: UInt64) -> [String: Any] {
        ["bytes": "E8 " + relative(to, at + 5), "text": String(format: "CALL 0x%llx", to), "mnemonic": "CALL",
         "references": [["to": String(format: "0x%llX", to), "type": "UNCONDITIONAL_CALL"]]]
    }

    private func takeAddress(_ to: UInt64, at: UInt64) -> [String: Any] {
        ["bytes": "4C 8D 05 " + relative(to, at + 7), "text": String(format: "LEA R8,[0x%llx]", to), "mnemonic": "LEA",
         "references": [["to": String(format: "0x%llX", to), "type": "DATA"]]]
    }

    private let plain: [String: Any] = ["bytes": "C3", "text": "RET", "mnemonic": "RET"]

    private func offer(_ body: LibraryBody, _ name: String, at entry: String, calls callees: [(String, LibraryBody)]) -> LibraryProposal {
        LibraryProposal(body: body, name: name, kind: "edk2", address: entry,
                        entry: Data(#"{"schema":1,"name":"\#(name)","kind":"edk2"}"#.utf8),
                        callees: callees.map { LibraryCallee(name: $0.0, body: $0.1.key) })
    }

    private func links(_ name: String) throws -> [String?] {
        let manifest = try XCTUnwrap(try store.analysis(module: module(name).sha256))
        let read = try JSONSerialization.jsonObject(with: try store.object(manifest.artifact.sha256)) as? [String: Any]
        return try XCTUnwrap(read?["functions"] as? [[String: Any]]).map { $0["registry"] as? String }
    }

    private func publish(_ name: String, _ proposals: [LibraryProposal], _ functions: [[String: Any]]) throws {
        let data = try artifact(functions)
        try store.putCodedEntries(module: module(name).sha256, rev: 1, by: "agent", proposals: proposals, artifact: data)
        try store.putAnalysis(module: module(name), recipe: recipe, artifact: data, replace: true)
    }

    /// Issue 16e70f04: a callback given to CreateEventEx.
    func testAFunctionThatGivesACallbackIsTheEntryMadeFromIt() throws {
        try publish("A", [offer(caller, "Constructor", at: "0x100", calls: [("Notify", callee)]),
                          offer(callee, "Notify", at: "0x200", calls: [])],
                    [function(caller, "Constructor", at: 0x100, takeAddress(0x200, at: 0x100)), function(callee, "Notify", at: 0x200, plain)])
        XCTAssertEqual(try links("A"), [caller.key, callee.key])
        // Elsewhere with the same callback, and with another one.
        try publish("B", [], [function(caller, "FUN", at: 0x300, takeAddress(0x500, at: 0x300)), function(callee, "FUN", at: 0x500, plain)])
        XCTAssertEqual(try links("B"), [caller.key, callee.key])
        try publish("C", [], [function(caller, "FUN", at: 0x300, takeAddress(0x500, at: 0x300)), function(third, "FUN", at: 0x500, plain)])
        XCTAssertEqual(try links("C"), [nil, nil], "another callback is another function")
    }

    /// A callback the registry does not hold is no datum of the library.
    func testACodeWhoseCallbackIsNoEntryIsNotMade() throws {
        let gives = function(caller, "Constructor", at: 0x100, takeAddress(0x200, at: 0x100))
        func build(_ callee: String?) -> Data? {
            LibraryCode.build(function: gives, functions: [0x100, 0x200], number: { _ in callee }, inImage: { _ in true }, label: { _ in nil })
        }
        XCTAssertNil(build(nil))
        XCTAssertEqual(LibraryCode.placedCallees(code: try XCTUnwrap(build("notify"))), [0: ["notify"]])
    }

    /// An image not based at zero names a callback with a plain number.
    func testAPushedAddressIsACalleeInAnImageWithABase() throws {
        let push: [String: Any] = ["entry": "0xFFF30100", "instructions": [
            ["address": "0xFFF30100", "bytes": "68 00 02 F3 FF", "text": "PUSH 0xfff30200", "references": [["to": "0xFFF30200", "type": "DATA"]]]]]
        let code = try XCTUnwrap(LibraryCode.build(function: push, absolute: true, functions: [0xFFF3_0200], number: { _ in "notify" },
                                                   inImage: { _ in true }, label: { _ in nil }))
        XCTAssertEqual(LibraryCode.placedCallees(code: code), [0: ["notify"]])
    }

    /// An entry from before names its callback as a datum: its link stays.
    func testAnEntryThatNamesItsCallbackAsADatumKeepsItsLinks() throws {
        let gives = function(caller, "Constructor", at: 0x100, takeAddress(0x200, at: 0x100))
        try publish("A", [offer(caller, "Constructor", at: "0x100", calls: [("Notify", callee)]), offer(callee, "Notify", at: "0x200", calls: [])],
                    [gives, function(callee, "Notify", at: 0x200, plain)])
        var index = try store.libraryIndex()
        let old = try XCTUnwrap(LibraryCode.build(function: gives, number: { _ in nil }, inImage: { _ in true }, label: { _ in "Notify" }))
        index.entries[caller.key]?.variants[0].code = try store.putObject(old)
        try store.seedIndex(index)
        try publish("B", [], [function(caller, "FUN", at: 0x300, takeAddress(0x500, at: 0x300)), function(callee, "FUN", at: 0x500, plain)])
        XCTAssertEqual(try links("B"), [caller.key, callee.key])
    }

    /// `MOV R8D,0x400` in an image based at zero is a number, though a function starts there.
    func testANumberInAnImageBasedAtZeroIsNoCallee() {
        let number: [String: Any] = ["address": "0x100", "text": "MOV R8D,0x400", "references": [["to": "0x400", "type": "PARAM"]]]
        XCTAssertEqual(LibraryCode.calls([number], functions: [0x400]), [])
        XCTAssertEqual(LibraryCode.calls([number], functions: [0x400], absolute: true), [.init(place: 0, to: 0x400)])
        let field: [String: Any] = ["address": "0x100", "text": "MOV RAX,[RDI + 0x400]"]
        XCTAssertEqual(LibraryCode.calls([field], functions: [0x400]), [])
    }

    private func pair() -> [[String: Any]] {
        [function(caller, "Marker", at: 0x100, call(0x200, at: 0x100)), function(callee, "Print", at: 0x200, call(0x100, at: 0x200))]
    }

    /// An older entry with the bytes of `Print`, which calls something else.
    private func older() throws {
        try publish("Older", [offer(callee, "PrintOlder", at: "0x200", calls: [("Other", third)]), offer(third, "Other", at: "0x300", calls: [])],
                    [function(callee, "PrintOlder", at: 0x200, call(0x300, at: 0x200)), function(third, "Other", at: 0x300, plain)])
        XCTAssertEqual(try links("Older"), [callee.key, third.key])
    }

    private func pairID() throws -> String {
        try XCTUnwrap(try store.libraryIndex().entries.first { $0.value.name == "Print" }?.key)
    }

    /// Issue f1cef2d6.
    func testTwoNewFunctionsThatCallEachOtherAreLinkedWhereOneHasAnOlderEntrysBytes() throws {
        try older()
        try publish("A", [offer(caller, "Marker", at: "0x100", calls: [("Print", callee)]),
                          offer(callee, "Print", at: "0x200", calls: [("Marker", caller)])], pair())
        XCTAssertNotEqual(try pairID(), callee.key)
        XCTAssertEqual(try links("A"), [caller.key, try pairID()])
        XCTAssertEqual(try links("Older"), [callee.key, third.key])
    }

    /// A caller, what it calls and what that calls, all with older entries of
    /// the same bytes that differ only at the end of the chain.
    func testANewChainLeavesTheOlderEntriesOfItsBytes() throws {
        let end = LibraryBody(size: 0x18, full: "00000000000000dd", specific: "0000000000000004")
        func chain(_ last: LibraryBody) -> [[String: Any]] {
            [function(caller, "Top", at: 0x100, call(0x200, at: 0x100)), function(callee, "Middle", at: 0x200, call(0x300, at: 0x200)),
             function(last, "End", at: 0x300, plain)]
        }
        func offers(_ suffix: String, _ last: LibraryBody) -> [LibraryProposal] {
            [offer(caller, "Top" + suffix, at: "0x100", calls: [("Middle", callee)]),
             offer(callee, "Middle" + suffix, at: "0x200", calls: [("End", last)]), offer(last, "End" + suffix, at: "0x300", calls: [])]
        }
        try publish("A", offers("Old", third), chain(third))
        let before = try store.libraryIndex(), history = try store.libraryHistory(id: caller.key)
        XCTAssertEqual(try links("A"), [caller.key, callee.key, third.key])
        try publish("B", offers("New", end), chain(end))
        let after = try store.libraryIndex()
        for (id, entry) in before.entries { XCTAssertEqual(after.entries[id], entry, id) }
        XCTAssertEqual(try store.libraryHistory(id: caller.key), history)
        XCTAssertEqual(after.entries.count, 6)
        let made = Dictionary(uniqueKeysWithValues: after.entries.map { ($0.value.name, $0.key) })
        XCTAssertEqual(try links("B"), ["TopNew", "MiddleNew", "EndNew"].map { made[$0] })
        XCTAssertEqual(try links("A"), [caller.key, callee.key, third.key])
    }

    /// The id of a new entry is drawn again while an entry, a record or a
    /// history has it, and the entries of one publish never share one.
    func testANewEntryNeverTakesAnIdThatIsTaken() throws {
        try older()
        let index = try store.libraryIndex()
        let proposal = offer(callee, "Print", at: "0x200", calls: [("Marker", caller)])
        let first = LibraryIndex.calleeID(body: callee.key, callees: [caller.key])
        func drawn(_ taken: Set<String>) -> String? {
            LibraryEntering([proposal, offer(caller, "Marker", at: "0x100", calls: [])], in: index,
                            isTaken: { taken.contains($0) || index.entries[$0] != nil }, object: store.object).ids["0x200"]
        }
        XCTAssertEqual(drawn([]), first)
        let second = try XCTUnwrap(drawn([first]))
        XCTAssertNotEqual(second, first)
        XCTAssertNil(index.entries[second])
    }

    /// Two functions of the same bytes in one publish: each caller names its own.
    /// Told by number, 0x200 is before 0x1000, and as text after it.
    func testCallersOfTwoFunctionsOfTheSameBytesNameTheirOwn() throws {
        for second in [UInt64(0x280), 0x1000] {
            try tearDownWithError()
            try setUpWithError()
            try callersOfTwoFunctionsOfTheSameBytes(second)
        }
    }

    private func callersOfTwoFunctionsOfTheSameBytes(_ second: UInt64) throws {
        let there = String(format: "0x%llX", second)
        let one = LibraryBody(size: 0x19, full: "00000000000000ee", specific: "0000000000000005")
        let other = LibraryBody(size: 0x1A, full: "00000000000000ff", specific: "0000000000000006")
        func at(_ proposal: LibraryProposal, _ address: String) -> LibraryProposal {
            var proposal = proposal
            proposal.callees = proposal.callees?.map { LibraryCallee(name: $0.name, body: $0.body, address: address) }
            return proposal
        }
        try publish("A", [
            at(offer(one, "First", at: "0x100", calls: [("SetWrapper", callee)]), "0x200"),
            at(offer(other, "Second", at: "0x180", calls: [("ZeroWrapper", callee)]), there),
            at(offer(callee, "SetWrapper", at: "0x200", calls: [("Set", caller)]), "0x300"),
            at(offer(callee, "ZeroWrapper", at: there, calls: [("Zero", third)]), "0x380"),
            offer(caller, "Set", at: "0x300", calls: []), offer(third, "Zero", at: "0x380", calls: [])],
            [function(one, "First", at: 0x100, call(0x200, at: 0x100)), function(other, "Second", at: 0x180, call(second, at: 0x180)),
             function(callee, "SetWrapper", at: 0x200, call(0x300, at: 0x200)), function(callee, "ZeroWrapper", at: second, call(0x380, at: second)),
             function(caller, "Set", at: 0x300, plain), function(third, "Zero", at: 0x380, plain)])
        let made = Dictionary(uniqueKeysWithValues: try store.libraryIndex().entries.map { ($0.value.name, $0.key) })
        XCTAssertEqual(made.count, 6)
        XCTAssertEqual(try links("A"), ["First", "Second", "SetWrapper", "ZeroWrapper", "Set", "Zero"].map { made[$0] })
    }

    /// The module's own function with an entry's bytes that calls something
    /// else, and that nobody offered: its caller is refused, and it is named.
    func testACallerOfAFunctionThatOnlyHasAnEntrysBytesIsNotTaken() throws {
        try older()
        var calls = offer(caller, "Caller", at: "0x100", calls: [("PrintMine", callee)])
        calls.callees = [LibraryCallee(name: "PrintMine", body: callee.key, address: "0x200")]
        let answer = try store.putCodedEntries(module: module("A").sha256, rev: 1, by: "agent", proposals: [calls])
        XCTAssertEqual(answer.notLibrary?.map(\.why), ["callee"])
        XCTAssertEqual(answer.notLibrary?.first?.callees, ["PrintMine"])
        XCTAssertNil(try store.libraryIndex().entries[caller.key])
    }

    /// A callee linked to the older entry, beside a new function of the same bytes.
    func testAMarkedCalleeBesideANewFunctionOfItsBytesIsTheMarkedOne() throws {
        try older()
        let index = try store.libraryIndex()
        let callsOld = LibraryProposal(body: caller, name: "Caller", kind: "edk2", address: "0x100", entry: Data("{}".utf8),
                                       callees: [LibraryCallee(name: "PrintOlder", body: callee.key, entry: callee.key)])
        let new = offer(callee, "Print", at: "0x200", calls: [("Self", caller)])
        let entering = LibraryEntering([callsOld, new], in: index, isTaken: { index.entries[$0] != nil }, object: store.object)
        XCTAssertNotEqual(entering.ids["0x200"], callee.key)
        XCTAssertEqual(callsOld.calls(in: index, entering: entering), [callee.key])
    }

    /// The store such a publish of an earlier build left: neither entry has
    /// code, one names the older entry, and the module holds both functions.
    func testTheWalkGivesThePairOfAnEarlierPublishItsCode() throws {
        try older()
        try publish("A", [offer(caller, "Marker", at: "0x100", calls: [("Print", callee)]),
                          offer(callee, "Print", at: "0x200", calls: [("Marker", caller)])], pair())
        let id = try pairID()
        var index = try store.libraryIndex()
        for each in [caller.key, id] { index.entries[each]?.variants[0].code = nil }
        index.entries[caller.key]?.variants[0].callees = [callee.key]
        try store.seedIndex(index)
        let data = try artifact(pair()), digest = try store.putObject(data)
        let manifest = AnalysisManifest(module: module("A"), recipe: recipe,
                                        artifact: AnalysisArtifact(sha256: digest, size: data.count, mediaType: "application/json"),
                                        analyzedAt: "2026-12-23T00:00:00Z", stats: ArtifactStats.count(in: data))
        try store.withLock { try store.placeFile(try store.encoder.encode(manifest), at: store.manifestURL(try XCTUnwrap(manifest.key))) }
        try Data(#"{"id":"the-store","schema":1}"#.utf8).write(to: root.appendingPathComponent("store.json"))
        let done = try store.raiseForm(apply: true)
        XCTAssertEqual(done.hindrances, [])
        XCTAssertEqual(done.learned, 2)
        XCTAssertEqual(try links("A"), [caller.key, id])
        XCTAssertEqual(try links("Older"), [callee.key, third.key])
    }
}
