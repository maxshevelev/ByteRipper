import XCTest
@testable import CodeAnalysis

/// The rule of `Design/TOOL_CONTRACTS.md` §7.2, case by case.
final class LibraryIdentityTests: XCTestCase {
    private var index = LibraryIndex()
    private var calls: [String: LibraryCalls] = [:]

    override func setUp() {
        index = LibraryIndex()
        calls = [:]
    }

    private func body(_ number: Int, size: Int = 0x20) -> LibraryBody {
        LibraryBody(size: size, full: String(format: "%016x", number), specific: String(format: "%016x", number))
    }

    /// An entry holding `body`, calling `callees` in that order from place 0.
    @discardableResult
    private func hold(_ body: LibraryBody, as id: String? = nil, calls callees: [String]? = [],
                      referenceBytes: String? = nil, globals: [LibraryGlobal]? = nil) -> String {
        let id = id ?? body.key, module = SHA256Digest(data: Data(id.utf8))
        index.entries[id] = LibraryIndexEntry(
            version: 1, entry: module, name: id, kind: "edk2",
            source: LibrarySource(module: module, address: "0x0", rev: 1, by: nil),
            variants: [LibraryVariant(body: body, module: module, referenceBytes: referenceBytes, globals: globals)])
        index.hold(body.key, by: id)
        calls[id] = callees.map { .placed(Dictionary(uniqueKeysWithValues: $0.enumerated().map { ($0.offset, [$0.element]) })) }
            ?? .unknown
        return id
    }

    private func function(_ address: UInt64, _ body: LibraryBody, calls: [UInt64] = [], mark: String? = nil,
                          declined: Set<String> = []) -> FunctionFacts {
        FunctionFacts(address: address, body: body.key,
                      calls: calls.enumerated().map { .init(place: $0.offset, to: $0.element) },
                      mark: mark, declined: declined)
    }

    private func identify(_ functions: [FunctionFacts], shortShapes: [String: [String]] = [:],
                          foreign: Set<String> = []) -> [UInt64: LibraryIdentity] {
        let forward = index.identify(functions, shortShapes: shortShapes, foreign: foreign) { id, _ in calls[id] ?? .unknown }
        let backward = index.identify(functions.reversed(), shortShapes: shortShapes, foreign: foreign) { id, _ in
            calls[id] ?? .unknown
        }
        XCTAssertEqual(forward, backward, "the order of the functions decides nothing")
        return forward
    }

    func testABodyTheRegistryHoldsIsItsEntryAndAnotherIsNone() {
        let id = hold(body(1))
        let answers = identify([function(0x10, body(1)), function(0x20, body(2))])
        XCTAssertEqual(answers[0x10]?.answer, .entry(id))
        XCTAssertEqual(answers[0x20]?.answer, LibraryIdentity.Answer.none)
    }

    func testAThunkHasNoEntry() {
        hold(body(1))
        let thunk = FunctionFacts(address: 0x10, standsForAnother: true, body: body(1).key)
        XCTAssertEqual(identify([thunk])[0x10]?.answer, LibraryIdentity.Answer.none)
    }

    func testDeclinedTakenOutAndForeignEntriesAreNotPossible() {
        let id = hold(body(1))
        XCTAssertEqual(identify([function(0x10, body(1), declined: [id])])[0x10]?.out[id], .declined)
        XCTAssertEqual(identify([function(0x10, body(1))], foreign: [id])[0x10]?.out[id], .otherLanguage)
        index.entries[id] = nil
        let gone = identify([function(0x10, body(1), mark: id)])[0x10]
        XCTAssertEqual(gone?.answer, LibraryIdentity.Answer.none)
        XCTAssertEqual(gone?.refuted, .takenOut)
    }

    func testReferencedBytesDecideOnlyWhereBothSidesKnowThem() {
        let id = hold(body(1), referenceBytes: "aa")
        var here = function(0x10, body(1))
        XCTAssertEqual(identify([here])[0x10]?.answer, .entry(id))
        here.referenceBytes = .digest("aa")
        XCTAssertEqual(identify([here])[0x10]?.answer, .entry(id))
        for other in [FunctionFacts.ReferenceBytes.digest("bb"), .none] {
            here.referenceBytes = other
            XCTAssertEqual(identify([here])[0x10]?.out[id], .referenceBytes)
        }
        let unlearned = hold(body(2))
        XCTAssertEqual(identify([function(0x20, body(2))])[0x20]?.answer, .entry(unlearned))
    }

    func testAGlobalOfAnotherTypeTakesTheEntryOut() {
        let id = hold(body(1), globals: [LibraryGlobal(offset: "0x4", name: "gTable", type: "TABLE *")])
        var here = function(0x10, body(1))
        guard case .global = identify([here])[0x10]?.out[id] else { return XCTFail("not known is doubt: the module's") }
        here.globals = [LibraryGlobal(offset: "0x4", name: "gTable", type: "TABLE *", shared: true)]
        XCTAssertEqual(identify([here])[0x10]?.answer, .entry(id))
        here.globals = [LibraryGlobal(offset: "0x4", name: "gMine", type: "OTHER *", shared: true)]
        guard case .global = identify([here])[0x10]?.out[id] else { return XCTFail("the global decides") }
    }

    /// SetMem's wrapper and ZeroMem's: one body, two entries, told apart by the callee.
    func testOneBodyTwoEntriesAreToldApartByWhatTheyCall() {
        let set = hold(body(1)), zero = hold(body(2))
        let setter = hold(body(9), as: "setter", calls: [set]), zeroer = hold(body(9), as: "zeroer", calls: [zero])
        let answers = identify([function(0x10, body(1)), function(0x20, body(2)),
                                function(0x30, body(9), calls: [0x10]), function(0x40, body(9), calls: [0x20]),
                                function(0x50, body(9), calls: [0x99])])
        XCTAssertEqual(answers[0x30]?.answer, .entry(setter))
        XCTAssertEqual(answers[0x40]?.answer, .entry(zeroer))
        XCTAssertEqual(answers[0x50]?.answer, LibraryIdentity.Answer.none)
        XCTAssertEqual(answers[0x50]?.out[setter], .call(place: 0, wanted: set, to: 0x99))
    }

    func testARefusedCalleeRefusesItsCallersAllTheWayUp() {
        let leaf = hold(body(1)), middle = hold(body(2), calls: [leaf]), top = hold(body(3), calls: [middle])
        let answers = identify([function(0x10, body(1), declined: [leaf]), function(0x20, body(2), calls: [0x10]),
                                function(0x30, body(3), calls: [0x20])])
        XCTAssertEqual(answers[0x20]?.out[middle], .call(place: 0, wanted: leaf, to: 0x10))
        XCTAssertEqual(answers[0x30]?.out[top], .call(place: 0, wanted: middle, to: 0x20))
    }

    func testFunctionsThatCallEachOtherKeepTheirEntries() {
        let one = body(1).key, two = body(2).key
        hold(body(1), calls: [two]); hold(body(2), calls: [one])
        let answers = identify([function(0x10, body(1), calls: [0x20]), function(0x20, body(2), calls: [0x10])])
        XCTAssertEqual(answers[0x10]?.answer, .entry(one))
        XCTAssertEqual(answers[0x20]?.answer, .entry(two))
    }

    func testACallToItselfAgreesWithAnEntryThatCallsItself() {
        let id = body(1).key
        hold(body(1), calls: [id])
        XCTAssertEqual(identify([function(0x10, body(1), calls: [0x10])])[0x10]?.answer, .entry(id))
    }

    func testAMissingCallTakesTheEntryOutAndAnExtraOneDoesNot() {
        let leaf = hold(body(1)), caller = hold(body(2), calls: [leaf])
        XCTAssertEqual(identify([function(0x20, body(2))])[0x20]?.out[caller], .call(place: 0, wanted: leaf, to: nil))
        let more = identify([function(0x10, body(1)), function(0x20, body(2), calls: [0x10, 0x99])])
        XCTAssertEqual(more[0x20]?.answer, .entry(caller))
    }

    func testAMarkChoosesAmongSeveralAndTheCallerFollows() {
        let first = hold(body(1), as: "first"), second = hold(body(1), as: "second")
        let caller = hold(body(2), calls: [second])
        let open = identify([function(0x10, body(1)), function(0x20, body(2), calls: [0x10])])
        XCTAssertEqual(open[0x10]?.answer, .several([first, second]))
        XCTAssertEqual(open[0x20]?.answer, .waits(caller, callee: 0x10))
        let marked = identify([function(0x10, body(1), mark: second), function(0x20, body(2), calls: [0x10])])
        XCTAssertEqual(marked[0x10]?.answer, .entry(second))
        XCTAssertEqual(marked[0x20]?.answer, .entry(caller))
        let other = identify([function(0x10, body(1), mark: first), function(0x20, body(2), calls: [0x10], mark: caller)])
        XCTAssertEqual(other[0x20]?.answer, LibraryIdentity.Answer.none)
        XCTAssertEqual(other[0x20]?.refuted, .call(place: 0, wanted: second, to: 0x10))
    }

    func testALinkWaitsForAChoiceFurtherDown() {
        hold(body(1), as: "first")
        let second = hold(body(1), as: "second")
        let middle = hold(body(2), calls: [second]), top = hold(body(3), calls: [middle])
        let answers = identify([function(0x10, body(1)), function(0x20, body(2), calls: [0x10]),
                                function(0x30, body(3), calls: [0x20])])
        XCTAssertEqual(answers[0x30]?.answer, .waits(top, callee: 0x10))
    }

    func testAMarkNeverOverrulesTheFacts() {
        let id = hold(body(1)), other = hold(body(2))
        let answer = identify([function(0x10, body(1), mark: other)])[0x10]
        XCTAssertEqual(answer?.refuted, .otherBody)
        XCTAssertEqual(answer?.answer, .entry(id))
        let declined = identify([function(0x10, body(1), mark: id, declined: [id])])[0x10]
        XCTAssertEqual(declined?.refuted, .declined)
    }

    func testAShortBodyIsItsEntryOnlyWithAMark() {
        let short = body(1, size: 1), own = LibraryBody(size: 1, full: short.full, specific: "00000000000000ff")
        let id = hold(own), caller = hold(body(2), calls: [own.key])
        let open = identify([function(0x10, short), function(0x20, body(2), calls: [0x10])])
        XCTAssertEqual(open[0x10]?.answer, .shortBody([id]))
        XCTAssertEqual(open[0x20]?.answer, .waits(caller, callee: 0x10), "it refutes nothing, and binds nothing yet")
        let bound = identify([function(0x10, short, mark: id), function(0x20, body(2), calls: [0x10])])
        XCTAssertEqual(bound[0x10]?.answer, .entry(id))
        XCTAssertEqual(bound[0x20]?.answer, .entry(caller))
    }

    func testAShortBodyIsFoundByItsMaskedInstructionsToo() {
        let id = hold(body(1, size: 2))
        var here = function(0x10, body(7, size: 2), mark: id)
        here.shortShape = "masked"
        XCTAssertEqual(identify([here], shortShapes: ["masked": [id]])[0x10]?.answer, .entry(id))
        XCTAssertEqual(identify([here])[0x10]?.refuted, .otherBody)
    }

    func testAnEntryWithoutItsCallsIsOfferedAndAMarkTakesIt() {
        let id = hold(body(1), calls: nil)
        XCTAssertEqual(identify([function(0x10, body(1), calls: [0x99])])[0x10]?.answer, .callsUnknown(id))
        XCTAssertEqual(identify([function(0x10, body(1), calls: [0x99], mark: id)])[0x10]?.answer, .entry(id))
        let caller = hold(body(2), calls: [id])
        let open = identify([function(0x10, body(1)), function(0x20, body(2), calls: [0x10])])
        XCTAssertEqual(open[0x20]?.answer, .waits(caller, callee: 0x10))
    }

    func testAnEntryOfAnotherLanguageIsForeign() {
        hold(body(1), as: "one")
        let module = index.entries["one"]!.source.module
        XCTAssertEqual(index.foreign(to: "x86:64", groups: [module: "x86:32"]), ["one"])
        XCTAssertEqual(index.foreign(to: "x86:32", groups: [module: "x86:32"]), [])
        XCTAssertEqual(index.foreign(to: "x86:32", groups: [:]), [], "not known: not counted")
        XCTAssertEqual(LibraryIndex.languageGroup("x86:LE:64:default"), "x86:64")
    }

    /// The same bytes in another maker's image of the same core address other
    /// registers: a routine of ITE's chips is no entry there (§18 W13).
    func testAnITERoutineIsForeignToAnotherMakersImage() {
        hold(body(1), as: "ite")
        hold(body(2), as: "keil")
        index.entries["ite"]?.kind = "ite"
        index.entries["keil"]?.kind = "toolchain"
        let groups = [index.entries["ite"]!.source.module: "8051:16", index.entries["keil"]!.source.module: "8051:16"]
        XCTAssertEqual(index.foreign(to: "8051:16", groups: groups, ecFamily: "ene-8051"), ["ite"])
        XCTAssertEqual(index.foreign(to: "8051:16", groups: groups, ecFamily: "ite-8051"), [])
        XCTAssertEqual(index.foreign(to: "8051:16", groups: groups), [], "an older export names no family")
        XCTAssertEqual(index.foreign(to: nil, groups: [:], ecFamily: "ene-8051"), ["ite"])
        XCTAssertTrue(LibraryIndex.takes(kind: "toolchain", ecFamily: "ene-8051"))
        XCTAssertFalse(LibraryIndex.takes(kind: "ite", ecFamily: "ene-8051"))
    }

    func testCalleesWithoutPlacesAreComparedAsAList() {
        let leaf = hold(body(1)), caller = hold(body(2))
        calls[caller] = .listed([leaf])
        let agree = identify([function(0x10, body(1)), function(0x20, body(2), calls: [0x99, 0x10])])
        XCTAssertEqual(agree[0x20]?.answer, .entry(caller))
        XCTAssertEqual(identify([function(0x20, body(2), calls: [0x99])])[0x20]?.out[caller],
                       .call(place: nil, wanted: leaf, to: nil))
    }

    func testAnAssertVariantIsItsEntry() {
        let id = hold(body(1))
        var here = function(0x10, body(5))
        here.variantOf = [id]
        XCTAssertEqual(identify([here])[0x10]?.answer, .entry(id))
    }

    func testCodeNamesItsCalleesByInstruction() throws {
        let code: [String: Any] = ["base": "0x100", "instructions": [
            ["address": "0x100", "bytes": "90"],
            ["address": "0x101", "bytes": "E8 00 00 00 00", "references": [["type": "UNCONDITIONAL_CALL", "to": "0x900", "entry": "leaf"]]]]]
        let data = try JSONSerialization.data(withJSONObject: code)
        XCTAssertEqual(LibraryCode.placedCallees(code: data), [1: ["leaf"]])
        XCTAssertNil(LibraryCode.placedCallees(code: Data("[]".utf8)))
    }
}
