import Foundation
import XCTest
@testable import CodeAnalysis

final class SequenceMatchTests: XCTestCase {
    /// The blocks and opcodes difflib gives for the same two lists.
    func testItMatchesAsDifflibDoes() {
        let match = SequenceMatch(Array("abxcd"), Array("abcyd"))
        XCTAssertEqual(match.matchingBlocks.map { [$0.a, $0.b, $0.size] }, [[0, 0, 2], [3, 2, 1], [4, 4, 1], [5, 5, 0]])
        XCTAssertEqual(match.opcodes.map { "\($0.tag.rawValue) \($0.a) \($0.b)" },
                       ["equal 0..<2 0..<2", "delete 2..<3 2..<2", "equal 3..<4 2..<3", "insert 4..<4 3..<4", "equal 4..<5 4..<5"])
        // Of two longest stretches, the first in `a`.
        let tie = SequenceMatch([1, 2, 9, 1, 2], [1, 2])
        XCTAssertEqual(tie.matchingBlocks.first.map { [$0.a, $0.b, $0.size] }, [0, 0, 2])
    }
}

final class SimilarMatchTests: XCTestCase {
    typealias I = SimilarMatch.Instruction
    typealias R = SimilarMatch.Reference
    let spaces = SimilarMatch.Spaces(ram: 0x80000..<0x83000, registers: 0xF00000..<0xF10000)

    func testNumbersAreReadAsTheRegexReadsThem() {
        XCTAssertEqual(SimilarMatch.numbers(in: "a1,-0x80").map(\.value), [-0x80])
        XCTAssertEqual(SimilarMatch.numbers(in: "a0,[a1 + 0x4ff]").map(\.value), [0x4FF])
        XCTAssertEqual(SimilarMatch.numbers(in: "a0,s0,0x17").map(\.value), [0x17])
        XCTAssertEqual(SimilarMatch.numbers(in: "x-5, 12a, a12").map(\.value), [5])
        XCTAssertEqual(SimilarMatch.masked("lbi a1,[a0 + 0x4ff]"), "lbi a1,[a0 + A]")
        XCTAssertEqual(SimilarMatch.masked("movi a1,-0x80"), "movi a1,A")
        XCTAssertEqual(SimilarMatch.Matcher.operation("sbi333 a1,[a0 + 0x0]"), "sbi")
        XCTAssertEqual(SimilarMatch.Matcher.operation("lbi a1,[a0 + 0x0]"), "lbi")
    }

    /// The whole match over two RAM places: the datum is paired and the
    /// functions that differ by it alone are `ram`.
    func testADatumIsPairedAcrossTwoRAMs() {
        func twin(_ entry: Int, _ address: Int, _ register: Int) -> SimilarMatch.Function {
            SimilarMatch.Function(entry: entry, instructions: [
                I(address: entry, text: "push25 s0,0x0", references: []),
                I(address: entry + 4, text: "lbi a1,[a0 + 0x0]", references: [R(to: register, type: "READ")]),
                I(address: entry + 8, text: "sbi a1,[a0 + 0x0]", references: [R(to: address, type: "WRITE")]),
                I(address: entry + 12, text: "movi a0,0x\(String(entry, radix: 16))", references: []),
                I(address: entry + 16, text: "pop25 s0,0x0", references: [])])
        }
        let result = SimilarMatch.match(
            source: .init(functions: [twin(0x100, 0x80100, 0xF01000), twin(0x200, 0x80100, 0xF01004)], image: [], extent: 0),
            target: .init(functions: [twin(0x100, 0x100100, 0xF01000), twin(0x200, 0x100100, 0xF01004)], image: [], extent: 0),
            spaces: .init(ram: 0x80000..<0x83000, targetRAM: 0x100000..<0x10F800, registers: 0xF00000..<0xF10000))
        XCTAssertEqual(result.data.map { [$0.source, $0.target, $0.votes] }, [[0x80100, 0x100100, 2]])
        XCTAssertEqual(result.functions.map(\.level), [.ram, .ram])
    }

    /// Two firmwares may have their RAM at different places (TOOL_CONTRACTS
    /// §18 W11): each side's references are read by its own.
    func testEachSideHasItsOwnRAM() {
        let one = body(0x1000, registers: [], ram: [0x80010], constant: 0x55)
        let other = body(0x2000, registers: [], ram: [0x100010], constant: 0x55)
        let apart = SimilarMatch.Spaces(ram: 0x80000..<0x83000, targetRAM: 0x100000..<0x10F800,
                                        registers: 0xF00000..<0xF10000)
        let source = SimilarMatch.bodies([one], ram: apart.ram, spaces: apart)
        let target = SimilarMatch.bodies([other], ram: apart.targetRAM, spaces: apart)
        XCTAssertEqual(source[0x1000]?.ram.count, 1)
        XCTAssertEqual(target[0x2000]?.ram.count, 1)
        XCTAssertEqual(SimilarMatch.bodies([other], ram: apart.ram, spaces: apart)[0x2000]?.ram.count, 0)
        XCTAssertEqual(spaces.targetRAM, spaces.ram)
    }

    /// A body that reads and writes registers and RAM, so it has features.
    func body(_ entry: Int, registers: [Int], ram: [Int], constant: Int, calls: [Int] = [], padding: Int = 0) -> SimilarMatch.Function {
        var instructions: [I] = []
        var at = entry
        func add(_ text: String, _ references: [R] = []) { instructions.append(I(address: at, text: text, references: references)); at += 4 }
        add("push25 s0,0x0")
        for register in registers { add("lbi a1,[a0 + 0x0]", [R(to: register, type: "READ")]) }
        for address in ram { add("sbi a1,[a0 + 0x0]", [R(to: address, type: "WRITE")]) }
        add("movi a1,\(SiblingTransfer.hex(constant).lowercased())")
        for _ in 0..<padding { add("addi a0,a0,0x1") }
        for callee in calls { add("jal 0x\(String(callee, radix: 16))", [R(to: callee, type: "UNCONDITIONAL_CALL")]) }
        add("pop25 s0,0x0")
        return SimilarMatch.Function(entry: entry, instructions: instructions)
    }

    func testFeaturesPairTheBestBothWaysAndTheCallsPlaceTheRest() {
        // Source: Main calls Leaf, three instructions with nothing to tell it
        // by but its place; Other is alike to nothing. Target: the same at
        // other addresses, Main a little longer.
        let source = [
            body(0x100, registers: [0xF01105, 0xF01101], ram: [0x80100, 0x80104], constant: 0x1234, calls: [0x200]),
            body(0x200, registers: [], ram: [], constant: 0x10),
            body(0x300, registers: [0xF02000], ram: [0x80300], constant: 0x777)
        ]
        let target = [
            body(0x1100, registers: [0xF01105, 0xF01101], ram: [0x80100, 0x80104], constant: 0x1234, calls: [0x1200], padding: 1),
            body(0x1200, registers: [], ram: [], constant: 0x99),
            body(0x1300, registers: [0xF03000], ram: [0x80500], constant: 0x555)
        ]
        let result = SimilarMatch.match(source: .init(functions: source, image: [], extent: 0),
                                        target: .init(functions: target, image: [], extent: 0), spaces: spaces)
        let pairs = Dictionary(uniqueKeysWithValues: result.functions.map { ($0.source, ($0.target, $0.foundBy)) })
        XCTAssertEqual(pairs[0x100]?.0, 0x1100)
        XCTAssertEqual(pairs[0x100]?.1, .features)
        XCTAssertEqual(pairs[0x200]?.0, 0x1200, "the call at the same place")
        XCTAssertEqual(pairs[0x200]?.1, .callee)
        XCTAssertNil(pairs[0x300], "nothing like it")
        XCTAssertEqual(result.sourceUnpaired, [0x300])
        // The two RAM addresses both write in one role stayed: one pair is
        // one vote, and RAM needs two.
        XCTAssertTrue(result.data.isEmpty, "\(result.data)")
    }

    func testARejectedPairIsNeverProposedAndAConfirmedOneIsKept() {
        let source = [body(0x100, registers: [0xF01105], ram: [0x80100], constant: 0x1234)]
        let target = [body(0x1100, registers: [0xF01105], ram: [0x80100], constant: 0x1234),
                      body(0x1200, registers: [0xF02000], ram: [0x80200], constant: 0x99)]
        let rejected = SimilarMatch.match(source: .init(functions: source, image: [], extent: 0),
                                          target: .init(functions: target, image: [], extent: 0), spaces: spaces,
                                          options: .init(rejected: [[0x100, 0x1100]]))
        XCTAssertTrue(rejected.functions.isEmpty, "\(rejected.functions)")
        let confirmed = SimilarMatch.match(source: .init(functions: source, image: [], extent: 0),
                                           target: .init(functions: target, image: [], extent: 0), spaces: spaces,
                                           options: .init(confirmed: [(0x100, 0x1200)]))
        XCTAssertEqual(confirmed.functions.map { [$0.source, $0.target] }, [[0x100, 0x1200]])
        XCTAssertEqual(confirmed.functions.first?.foundBy, .confirmed)
        let wrong = SimilarMatch.match(source: .init(functions: source, image: [], extent: 0),
                                       target: .init(functions: target, image: [], extent: 0), spaces: spaces,
                                       options: .init(confirmed: [(0x100, 0x1204), (0x104, 0x1100), (0x100, 0x1200), (0x100, 0x1100)]))
        XCTAssertEqual(wrong.confirmedIgnored.map(\.reason), ["the target has no function there", "the source has no function there",
                                                               "the source is confirmed with another target"])
    }

    func testTheSameInstructionsAreExactAndAMovedRAMAddressMakesThemRam() {
        // Two pairs with the same instructions; RAM 0x80100 moved to 0x80200
        // in both, so two votes place it, and the pairs are `ram`.
        func twin(_ entry: Int, _ address: Int, _ register: Int) -> SimilarMatch.Function {
            SimilarMatch.Function(entry: entry, instructions: [
                I(address: entry, text: "push25 s0,0x0", references: []),
                I(address: entry + 4, text: "lbi a1,[a0 + 0x0]", references: [R(to: register, type: "READ")]),
                I(address: entry + 8, text: "sbi a1,[a0 + 0x0]", references: [R(to: address, type: "WRITE")]),
                I(address: entry + 12, text: "movi a0,0x\(String(entry, radix: 16))", references: []),
                I(address: entry + 16, text: "pop25 s0,0x0", references: [])])
        }
        let source = [twin(0x100, 0x80100, 0xF01000), twin(0x200, 0x80100, 0xF01004)]
        let target = [twin(0x100, 0x80200, 0xF01000), twin(0x200, 0x80200, 0xF01004)]
        let result = SimilarMatch.match(source: .init(functions: source, image: [], extent: 0),
                                        target: .init(functions: target, image: [], extent: 0), spaces: spaces)
        XCTAssertEqual(result.functions.map(\.foundBy), [.sameInstructions, .sameInstructions])
        XCTAssertEqual(result.data.map { [$0.source, $0.target, $0.votes] }, [[0x80100, 0x80200, 2]])
        XCTAssertEqual(result.functions.map(\.level), [.ram, .ram])
        // Confirmed by a reviewer, the same bodies keep their level and score.
        let confirmed = SimilarMatch.match(source: .init(functions: source, image: [], extent: 0),
                                           target: .init(functions: target, image: [], extent: 0), spaces: spaces,
                                           options: .init(confirmed: [(0x100, 0x100), (0x200, 0x200)]))
        XCTAssertEqual(confirmed.functions.map(\.foundBy), [.confirmed, .confirmed])
        XCTAssertEqual(confirmed.functions.map(\.level), [.ram, .ram])
        XCTAssertEqual(confirmed.functions.map(\.score), [1, 1])
    }

    /// `PwrBootRetryInit` against `PmcPm2Cmd8A_SetProfileFlag`: store 1 to a
    /// RAM byte, call — a template, the same instructions in two unrelated
    /// functions. It pairs only where its call goes to a pair already made.
    func testATemplateBodyPairsOnlyThroughItsCalls() {
        func template(_ entry: Int, _ address: Int, _ callee: Int) -> SimilarMatch.Function {
            SimilarMatch.Function(entry: entry, instructions: [
                I(address: entry, text: "push25 s0,0x0", references: []),
                I(address: entry + 4, text: "movi55 a1,0x1", references: []),
                I(address: entry + 6, text: "sbi a1,[a0 + 0x\(String(address & 0xFFF, radix: 16))]", references: [R(to: address, type: "WRITE")]),
                I(address: entry + 10, text: "jal 0x\(String(callee, radix: 16))", references: [R(to: callee, type: "UNCONDITIONAL_CALL")]),
                I(address: entry + 14, text: "pop25 s0,0x0", references: [])])
        }
        let leafA = body(0x900, registers: [0xF01105], ram: [0x80100], constant: 0x1234)
        let leafB = body(0x1900, registers: [0xF01105], ram: [0x80100], constant: 0x1234)
        let other = body(0x1A00, registers: [0xF02000], ram: [0x80900], constant: 0x4321)
        // The source's template calls the leaf; the target's only template
        // calls something else: no pair, though the instructions agree.
        let unrelated = SimilarMatch.match(
            source: .init(functions: [template(0x100, 0x80630, 0x900), leafA], image: [], extent: 0),
            target: .init(functions: [template(0x1100, 0x80EE6, 0x1A00), leafB, other], image: [], extent: 0), spaces: spaces)
        XCTAssertNil(unrelated.functions.first { $0.source == 0x100 }, "\(unrelated.functions)")
        // The target's template calls the leaf's partner: a pair.
        let related = SimilarMatch.match(
            source: .init(functions: [template(0x100, 0x80630, 0x900), leafA], image: [], extent: 0),
            target: .init(functions: [template(0x1100, 0x80EE6, 0x1900), leafB, other], image: [], extent: 0), spaces: spaces)
        XCTAssertEqual(related.functions.first { $0.source == 0x100 }?.target, 0x1100)
    }

    /// The prototype's snapshot of NM-D562 and NM-D711, read from their owners:
    /// the port gives what the prototype gave.
    func testTheSnapshotMatchesThePrototype() throws {
        guard let root = ProcessInfo.processInfo.environment["SIMILAR_MATCH_SNAPSHOT"] else {
            throw XCTSkip("SIMILAR_MATCH_SNAPSHOT is not set")
        }
        func side(_ name: String) throws -> SimilarMatch.Side {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "\(root)/\(name).json"))) as! [String: Any]
            let functions = (object["functions"] as! [[String: Any]]).map { row -> SimilarMatch.Function in
                let entry = SiblingTransfer.address(row["entry"])!
                let instructions = (row["instructions"] as! [[String: Any]]).map { item -> I in
                    I(address: SiblingTransfer.address(item["address"])!, text: item["text"] as! String,
                      references: (item["refs"] as! [[Any]]).map { R(to: SiblingTransfer.address($0[0])!, type: $0[1] as! String) })
                }
                return SimilarMatch.Function(entry: entry, instructions: instructions)
            }
            let image = [UInt8](try Data(contentsOf: URL(fileURLWithPath: "\(root)/\(name).bin")))
            return SimilarMatch.Side(functions: functions, image: image, extent: image.count)
        }
        let started = Date()
        let result = SimilarMatch.match(source: try side("d562"), target: try side("d711"), spaces: spaces)
        let seconds = Date().timeIntervalSince(started)
        let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "\(root)/proto-pairs.json"))) as! [String: [Any]]
        let got = Dictionary(uniqueKeysWithValues: result.functions.map { ($0.source, $0.target) })
        let want = Dictionary(uniqueKeysWithValues: expected.map { (SiblingTransfer.address($0.key)!, SiblingTransfer.address($0.value[0])!) })
        let missing = want.filter { got[$0.key] != $0.value }.keys.sorted().map(SiblingTransfer.hex)
        let extra = got.filter { want[$0.key] != $0.value }.keys.sorted().map(SiblingTransfer.hex)
        XCTAssertEqual(missing, [], "pairs the prototype found that the port did not")
        XCTAssertEqual(extra, [], "pairs the port found that the prototype did not")
        let data = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "\(root)/proto-data.json"))) as! [String: [Any]]
        let gotData = Dictionary(uniqueKeysWithValues: result.data.map { ($0.source, $0.target) })
        let wantData = Dictionary(uniqueKeysWithValues: data.map { (SiblingTransfer.address($0.key)!, SiblingTransfer.address($0.value[0])!) })
        XCTAssertEqual(wantData.filter { gotData[$0.key] != $0.value }.keys.sorted().map(SiblingTransfer.hex), [], "data missing")
        XCTAssertEqual(gotData.filter { wantData[$0.key] != $0.value }.keys.sorted().map(SiblingTransfer.hex), [], "data extra")
        print("SIMILAR \(result.functions.count) pairs, \(result.data.count) data, \(String(format: "%.2f", seconds)) s")
        let again = SimilarMatch.match(source: try side("d562"), target: try side("d711"), spaces: spaces)
        XCTAssertEqual(again.functions, result.functions, "deterministic")
        XCTAssertEqual(again.data, result.data)
    }
}
