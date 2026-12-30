import Foundation
import XCTest
@testable import ECImage

/// The flash routines of IT5508's shape, put together here instruction by
/// instruction: a wrapper that erases in a loop, one that hands on, one that
/// moves the address between registers and the stack, and the routine that
/// splits it into the chip's registers.
final class NDS32ValueFlowTests: XCTestCase {
    private let targets: [Range<UInt64>] = [0xF010D0..<0xF010D4, 0xF010D5..<0xF010D8]

    private func jal(_ at: Int, _ to: Int) -> [UInt8] {
        let word = UInt32(bitPattern: Int32(to - at) / 2) & 0xFF_FFFF | 0x4900_0000
        return [UInt8(word >> 24), UInt8(word >> 16 & 0xFF), UInt8(word >> 8 & 0xFF), UInt8(word & 0xFF)]
    }

    private func image() -> Data {
        var bytes = [UInt8](repeating: 0, count: 0x600)
        func put(_ at: Int, _ parts: [UInt8]...) { bytes.replaceSubrange(at..<at + parts.joined().count, with: parts.joined()) }
        // 0x100, erase a run: s3 = a0; the loop calls 0x200 with s0 + s3.
        put(0x100, [0xFC, 0x40], [0x84, 0xC0], [0x81, 0x20], [0x80, 0xE1], [0xE2, 0xC7], [0xE8, 0x08],
            [0x40, 0x03, 0x24, 0x00], jal(0x110, 0x200), [0x50, 0x63, 0x10, 0x00], [0xD5, 0xF8], [0xFC, 0xC0])
        // 0x200, erase a sector: a1 = a0 & 0xFFF000, a0 = 0, on to 0x300.
        put(0x200, [0xFC, 0x00], [0x46, 0x10, 0x0F, 0xFF], [0xFE, 0x46], [0x84, 0x41], [0x84, 0x00], jal(0x20C, 0x300), [0xFC, 0x80])
        // 0x300: a0 = a1 by way of s1, after a call that takes nothing of it.
        put(0x300, [0xFC, 0x40], [0x80, 0xE1], jal(0x304, 0x500), [0x80, 0x07], jal(0x30A, 0x400), [0xFC, 0xC0])
        // 0x340: the same over a word of the stack, a0 being built anew between.
        put(0x340, [0xFC, 0x01], [0xF0, 0x81], [0x84, 0x00], jal(0x346, 0x500), [0xF0, 0x01], jal(0x34C, 0x400), [0xFC, 0x81])
        // 0x400: bits 23-16 and 15-8 of a0 to 0xF010D6 and D5.
        put(0x400, [0x46, 0x10, 0x0F, 0x01], [0x40, 0x20, 0x40, 0x09], [0x92, 0x08], [0x96, 0x90], [0x54, 0x00, 0x00, 0xFC],
            [0x10, 0x20, 0x80, 0xD6], [0x10, 0x00, 0x80, 0xD5], [0xDD, 0x9E])
        // 0x500: a constant to the same register, whatever it is given.
        put(0x500, [0x46, 0x10, 0x0F, 0x01], [0x84, 0x07], [0x10, 0x00, 0x80, 0xD5], [0xDD, 0x9E])
        // 0x540: a jump away to a wait, right before a flash routine.
        put(0x540, [0xD5, 0x20])
        put(0x542, [0x46, 0x10, 0x0F, 0x01], [0x10, 0x00, 0x80, 0xD5], [0xDD, 0x9E])
        put(0x580, [0xDD, 0x9E])
        // 0x5A0, two arms: s0 = a1; if a0 is not 0, on to the flash routine
        // with a0; else a0 = s0 and past it.
        put(0x5A0, [0x80, 0xC1], [0xC8, 0x03], [0x80, 0x06], [0xD5, 0x03], jal(0x5A8, 0x400), [0xDD, 0x9E])
        // 0x5C0: the call behind an early return; 0x5D0: a jump to the flash
        // routine at the end; 0x5E0: both arguments kept by one instruction.
        put(0x5C0, [0xC8, 0x02], [0xDD, 0x9E], jal(0x5C4, 0x400), [0xDD, 0x9E])
        put(0x5D0, [0x80, 0x01], [0x48, 0xFF, 0xFF, 0x17])
        put(0x5E0, [0xFD, 0x30], jal(0x5E2, 0x500), [0x80, 0x07], jal(0x5E8, 0x400), [0xDD, 0x9E])
        return Data(bytes)
    }

    /// Nothing falls through a jump: what stands behind one is reached with
    /// other values.
    func testAValueDoesNotPassAJump() {
        XCTAssertFalse(reaches(0x540, 0), "a routine that jumps away, before a flash routine")
        XCTAssertTrue(reaches(0x542, 0))
        XCTAssertFalse(reaches(0x5A0, 1), "the other arm's value")
        XCTAssertTrue(reaches(0x5A0, 0))
    }

    func testTheWaysOutOfARoutine() {
        XCTAssertTrue(reaches(0x5C0, 0), "behind an early return")
        XCTAssertTrue(reaches(0x5D0, 1), "handed on by a jump")
        XCTAssertFalse(reaches(0x5D0, 0))
        XCTAssertTrue(reaches(0x5E0, 1), "the second of a pair")
        XCTAssertFalse(reaches(0x5E0, 0))
    }

    func testWhereABranchLeads() {
        func target(_ bytes: [UInt8]) -> Int? { NDS32.branchTarget(Data([UInt8](repeating: 0, count: 0x40) + bytes), at: 0x40) }
        XCTAssertEqual(target([0xC3, 0x40]), 0xC0)
        XCTAssertEqual(target([0xD2, 0x06]), 0x4C)
        XCTAssertEqual(target([0xDE, 0x04]), 0x48)
        XCTAssertEqual(target([0xE8, 0x08]), 0x50)
        XCTAssertEqual(target([0xCA, 0xFC]), 0x38)
        XCTAssertEqual(target([0x4C, 0x70, 0x7F, 0xF0]), 0x20)
        XCTAssertEqual(target([0x4E, 0x93, 0x00, 0x0C]), 0x58)
        XCTAssertEqual(target([0x5A, 0x08, 0x04, 0xF7]), 0x2E)
        XCTAssertNil(target([0xD5, 0x03]), "a jump")
        XCTAssertNil(target([0xDD, 0x9E]), "a return")
    }

    private func reaches(_ entry: UInt64, _ register: Int, depth: Int = NDS32ValueFlow.depth) -> Bool {
        var flow = NDS32ValueFlow(image: image(), base: 0, extent: 0x600, targets: targets)
        return flow.reaches(from: entry, register: register, depth: depth)
    }

    func testAnAddressIsFollowedThroughItsWrappers() {
        XCTAssertTrue(reaches(0x400, 0))
        XCTAssertTrue(reaches(0x300, 1))
        XCTAssertTrue(reaches(0x200, 0))
        XCTAssertTrue(reaches(0x100, 0), "three calls down")
        XCTAssertFalse(reaches(0x100, 0, depth: 2), "no further than it is told")
    }

    func testAnAddressKeptOnTheStackIsFollowed() {
        XCTAssertTrue(reaches(0x340, 0))
    }

    /// An image made to be long to read: 512 KB of calls to other places of
    /// itself, all six arguments kept over each. The reading ends.
    func testAnImageMadeOfCallsIsReadNoFurtherThanTheBudget() {
        let size = 0x80000, unit = 28
        var bytes: [UInt8] = []
        for register in 0...5 { bytes += [0x80 | UInt8((register + 6) >> 3), UInt8((register + 6) << 5 & 0xE0) | UInt8(register)] }
        for register in 0...5 { bytes += [0x80, UInt8(register << 5) | UInt8(register + 6)] }
        XCTAssertEqual(NDS32.decode(Data(bytes), at: 6)?.op, .move(rt: 9, ra: 3))
        XCTAssertEqual(NDS32.decode(Data(bytes), at: 18)?.op, .move(rt: 3, ra: 9))
        let moves = bytes
        bytes = []
        var at = 0
        while at + unit <= size {
            bytes += moves + jal(at + 24, (at &* 7919 + 28 * 13) % (size / 2) & ~1)
            at += unit
        }
        var flow = NDS32ValueFlow(image: Data(bytes), base: 0, extent: bytes.count, targets: targets)
        let started = Date()
        for entry in stride(from: 0, to: bytes.count, by: 2) {
            for register in 0...5 { XCTAssertFalse(flow.reaches(from: UInt64(entry), register: register)) }
        }
        let taken = Date().timeIntervalSince(started)
        XCTAssertGreaterThanOrEqual(flow.steps, NDS32ValueFlow.budget, "the image is as long to read as it is meant to be")
        XCTAssertLessThan(taken, 30)
    }

    /// What does not get there is no address: the length of the run, an
    /// argument overwritten, and one given to a routine that writes the
    /// registers with a value of its own.
    func testWhatDoesNotReachTheRegistersIsNone() {
        XCTAssertFalse(reaches(0x100, 1), "the length")
        XCTAssertFalse(reaches(0x200, 2), "built anew before the call")
        XCTAssertFalse(reaches(0x300, 0))
        XCTAssertFalse(reaches(0x500, 0), "the routine's own constant")
        XCTAssertFalse(reaches(0x5FE, 0), "the image's end")
        XCTAssertFalse(reaches(0x10000, 0), "outside the image")
    }
}

/// A real read of an IT5508 (`EC_IT5508_CHIP`, 512 KB): its erase of 0x77C00
/// goes through three routines (issue eff73d48).
final class IT5508FlashReferenceTests: XCTestCase {
    func testTheFlashPastTheReadIsFound() throws {
        guard let path = ProcessInfo.processInfo.environment["EC_IT5508_CHIP"], !path.isEmpty else {
            throw XCTSkip("EC_IT5508_CHIP names no image")
        }
        let firmware = try ECFirmware(slice: Data(contentsOf: URL(fileURLWithPath: path)))
        var flow = NDS32ValueFlow(image: firmware.image, base: firmware.family.flashBase, extent: firmware.extent,
                                  targets: [firmware.family.flashAddressRegisters] + firmware.family.furtherFlashAddressRegisters)
        let references = firmware.referencesPastExtent(&flow)
        XCTAssertLessThan(flow.steps, NDS32ValueFlow.budget / 10)
        XCTAssertTrue(references.contains(.init(address: 0x77C00, from: 0xE7D0)), "erased")
        XCTAssertTrue(references.contains(.init(address: 0x77C00, from: 0xE706)), "written")
        XCTAssertTrue(references.contains(.init(address: 0x76002, from: 0xC350)), "read")
        XCTAssertEqual(references.map(\.address).max(), 0x77C00)
    }
}
