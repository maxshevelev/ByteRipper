@testable import CodeAnalysis
import XCTest

/// Two builds made by hand: eight bytes put in at 0x300 move what follows,
/// a call across the insertion moves its target, one constant changes.
final class SiblingMatchTests: XCTestCase {
    /// A body of plain 16-bit instructions no other body repeats.
    func plain(_ seed: UInt8, _ count: Int) -> [UInt8] {
        (0..<count).flatMap { [0x80 | (seed & 0x3F), UInt8(truncatingIfNeeded: $0 &* 7 &+ Int(seed))] }
    }

    func builds() -> (source: [UInt8], target: [UInt8], functions: [SiblingMatch.Function]) {
        var source = [UInt8](repeating: 0xFF, count: 0x800)
        var target = source
        var functions: [SiblingMatch.Function] = []
        func put(_ bytes: [UInt8], at source0: Int, target target0: Int, starts: [Int]? = nil, targetBytes: [UInt8]? = nil) {
            source.replaceSubrange(source0..<(source0 + bytes.count), with: bytes)
            let other = targetBytes ?? bytes
            target.replaceSubrange(target0..<(target0 + other.count), with: other)
            functions.append(.init(entry: source0, size: bytes.count,
                                   starts: starts ?? Array(stride(from: source0, to: source0 + bytes.count, by: 2))))
        }
        // Anchors before the insertion, and after it.
        put(plain(1, 8), at: 0x100, target: 0x100)
        put(plain(2, 8), at: 0x140, target: 0x140)
        put(plain(3, 8), at: 0x400, target: 0x408)
        put(plain(4, 8), at: 0x440, target: 0x448)
        // A call from before the insertion to past it: its offset moves by 8.
        put([0x49, 0x00, 0x01, 0x00, 0x92, 0x00], at: 0x200, target: 0x200, starts: [0x200, 0x204],
            targetBytes: [0x49, 0x00, 0x01, 0x04, 0x92, 0x00])
        // A constant that changed.
        put([0x40, 0x01, 0x00, 0x38, 0x92, 0x00], at: 0x480, target: 0x488, starts: [0x480, 0x484],
            targetBytes: [0x40, 0x01, 0x00, 0x3A, 0x92, 0x00])
        // A pointer to 0x440 in data past the functions, and a value.
        source.replaceSubrange(0x600..<0x608, with: [0x40, 0x04, 0, 0, 0x11, 0, 0, 0])
        target.replaceSubrange(0x608..<0x610, with: [0x48, 0x04, 0, 0, 0x12, 0, 0, 0])
        return (source, target, functions)
    }

    func testTheShiftAndTheStatuses() {
        let (source, target, functions) = builds()
        let result = SiblingMatch.match(source: source, functions: functions, target: target,
                                        targetEntries: [0x100, 0x140, 0x200, 0x408, 0x448], extent: 0x700)
        XCTAssertEqual(result.shifts.map(\.delta), [0, 8])
        func pair(_ entry: Int) -> SiblingMatch.Pair? { result.pairs.first { $0.source == entry } }
        XCTAssertEqual(pair(0x100)?.status, .identical)
        XCTAssertEqual(pair(0x400)?.target, 0x408)
        XCTAssertEqual(pair(0x200)?.status, .relocated, "the call's target moved with the shift")
        XCTAssertEqual(pair(0x480)?.status, .changed)
        XCTAssertEqual(pair(0x480)?.target, 0x488)
        XCTAssertEqual(pair(0x480)?.differences, [0x480])
        XCTAssertEqual(pair(0x480)?.existsInTarget, false, "the target's analysis has no function there")
        XCTAssertEqual(result.relocatedData, [.init(source: 0x600, target: 0x608, relocated: true)])
        XCTAssertEqual(result.changedData, [.init(source: 0x604, target: 0x60C, relocated: false)])
        XCTAssertEqual(result.targetOnly, [])
    }

    /// A call whose target did not move by the shift is a real change.
    func testACallToAnotherPlaceIsAChange() {
        let (source, built, functions) = builds()
        var target = built
        target.replaceSubrange(0x200..<0x204, with: [0x49, 0x00, 0x01, 0x00])
        let result = SiblingMatch.match(source: source, functions: functions, target: target,
                                        targetEntries: [], extent: 0x700)
        XCTAssertEqual(result.pairs.first { $0.source == 0x200 }?.status, .changed)
    }

    /// An address built by sethi and ori moves with the shift; a RAM address
    /// does not.
    func testAnAddressInsideTheImageMovesARAMAddressDoesNot() {
        let decoder = SiblingMatch.NDS32(imageSize: 0x30000)
        // sethi $r0, 0x0  ; ori $r0, $r0, 0x440
        let a: [UInt8] = [0x46, 0x00, 0x00, 0x00, 0x58, 0x00, 0x04, 0x40]
        let b: [UInt8] = [0x46, 0x00, 0x00, 0x00, 0x58, 0x00, 0x04, 0x48]
        let map = SiblingMatch.ShiftMap(shifts: [.init(start: 0, end: 0x400, delta: 0), .init(start: 0x400, end: 0x800, delta: 8)],
                                        unsettled: [], extent: 0x800)
        let x = decoder.decode(a, starts: [0, 4]), y = decoder.decode(b, starts: [0, 4])
        XCTAssertTrue(decoder.same(x[0], y[0], map: map) && decoder.same(x[1], y[1], map: map))
        // sethi $r0, 0x80 (0x80000, RAM): the low part must be the same.
        let ram: [UInt8] = [0x46, 0x00, 0x00, 0x80, 0x58, 0x00, 0x04, 0x40]
        let moved: [UInt8] = [0x46, 0x00, 0x00, 0x80, 0x58, 0x00, 0x04, 0x48]
        let r = decoder.decode(ram, starts: [0, 4]), s = decoder.decode(moved, starts: [0, 4])
        XCTAssertFalse(decoder.same(r[1], s[1], map: map))
    }

    /// The same address in a stretch the shift moves points at the old
    /// place: a change, not a move.
    func testAnAddressTheTargetDidNotMoveIsAChange() {
        let decoder = SiblingMatch.NDS32(imageSize: 0x30000)
        let map = SiblingMatch.ShiftMap(shifts: [.init(start: 0, end: 0x4000, delta: 0),
                                                 .init(start: 0x4000, end: 0x8000, delta: 8)],
                                        unsettled: [], extent: 0x8000)
        // sethi $r0, 0 ; ori $r0, $r0, 0x4040: the shift moves 0x4040.
        let a: [UInt8] = [0x46, 0x00, 0x00, 0x00, 0x58, 0x00, 0x40, 0x40]
        let x = decoder.decode(a, starts: [0, 4])
        XCTAssertFalse(decoder.same(x[1], x[1], map: map))
        // 0x2040, in a stretch that does not move, is the same.
        let b: [UInt8] = [0x46, 0x00, 0x00, 0x00, 0x58, 0x00, 0x20, 0x40]
        let y = decoder.decode(b, starts: [0, 4])
        XCTAssertTrue(decoder.same(y[1], y[1], map: map))
    }

    /// Where the shift changes and the bytes do not say where, a pointer
    /// moved by either amount is a move.
    func testAPointerInAnUnsettledStretchTakesEitherShift() {
        let map = SiblingMatch.ShiftMap(shifts: [.init(start: 0, end: 0x300, delta: 0), .init(start: 0x380, end: 0x800, delta: 8)],
                                        unsettled: [.init(start: 0x300, end: 0x380, delta: 8)], extent: 0x800)
        var source = [UInt8](repeating: 0xFF, count: 0x800), target = source
        // At 0x340 a pointer to 0x400: the target holds it 8 further on.
        source.replaceSubrange(0x340..<0x344, with: [0x00, 0x04, 0, 0])
        target.replaceSubrange(0x348..<0x34C, with: [0x08, 0x04, 0, 0])
        let (relocated, changed) = SiblingMatch.data(outside: [], source: source, target: target, map: map,
                                                     decoder: .init(imageSize: 0x800), extent: 0x800)
        XCTAssertEqual(relocated, [.init(source: 0x340, target: 0x348, relocated: true)])
        XCTAssertEqual(changed, [])
    }

    /// A constant that changed in place keeps the body in step; a 16-bit
    /// instruction that became a 32-bit one moves what follows, and does not.
    func testAChangeInPlaceIsInStepAndAGrowthIsNot() {
        let (source, target, functions) = builds()
        var long = functions
        // 0x480's body made long enough for one difference in ten.
        var a = source, b = target
        let body: [UInt8] = (0..<20).flatMap { [0x92, UInt8($0)] }
        a.replaceSubrange(0x484..<(0x484 + body.count), with: body)
        b.replaceSubrange(0x48C..<(0x48C + body.count), with: body)
        let index = long.firstIndex { $0.entry == 0x480 }!
        long[index] = .init(entry: 0x480, size: 4 + body.count, starts: [0x480] + Array(stride(from: 0x484, to: 0x484 + body.count, by: 2)))
        let inPlace = SiblingMatch.match(source: a, functions: long, target: b, targetEntries: [], extent: 0x700)
        XCTAssertEqual(inPlace.pairs.first { $0.source == 0x480 }?.inStep, true)
        // The changed constant's instruction replaced by a 16-bit one.
        b.replaceSubrange(0x488..<0x48C, with: [0x92, 0x00, 0x92, 0x00])
        let grown = SiblingMatch.match(source: a, functions: long, target: b, targetEntries: [], extent: 0x700)
        XCTAssertEqual(grown.pairs.first { $0.source == 0x480 }?.inStep, false)
    }
}
