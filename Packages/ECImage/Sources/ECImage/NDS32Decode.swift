import Foundation

/// The few Andes NDS32 instructions the image's own layout is read from:
/// constant loads, byte and word loads and stores, calls and jumps. Anything
/// else decodes as `.other` with its length, so a walk keeps its place.
///
/// NDS32 stores an instruction big-endian whatever the data's byte order; a
/// halfword with its top bit set is a 16-bit instruction, else the word is a
/// 32-bit one.
enum NDS32 {
    enum Op: Equatable {
        /// rt = value (sethi, movi, movi55, movpi45).
        case constant(rt: Int, value: UInt32)
        /// rt = ra | imm (ori).
        case or(rt: Int, ra: Int, imm: UInt32)
        /// rt = ra + imm (addi, addi333).
        case add(rt: Int, ra: Int, imm: Int32)
        /// rt = ra (mov55).
        case move(rt: Int, ra: Int)
        /// A load or a store of `size` bytes at [ra + imm].
        case load(rt: Int, ra: Int, imm: Int32, size: Int)
        case store(rt: Int, ra: Int, imm: Int32, size: Int)
        /// lw rt, [ra + (rb << sv)].
        case loadIndexed(rt: Int, ra: Int, rb: Int, shift: Int)
        case call(target: UInt64)
        /// A call through a register (jral, jral5).
        case callRegister(rb: Int)
        /// A jump through a register (jr, jr5): a switch, or a tail call. No return.
        case jumpRegister(rb: Int)
        case jump(target: UInt64)
        /// beqz/bnez on rt (the 16-bit forms).
        case branchZero(rt: Int, ifZero: Bool)
        case other
    }

    struct Instruction: Equatable {
        let address: UInt64
        let length: Int
        let op: Op
    }

    static func decode(_ bytes: Data, at offset: Int, base: UInt64 = 0) -> Instruction? {
        let start = bytes.startIndex + offset
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        let half = UInt16(bytes[start]) << 8 | UInt16(bytes[start + 1])
        let address = base + UInt64(offset)
        if half & 0x8000 != 0 {
            return Instruction(address: address, length: 2, op: decode16(half, address: address))
        }
        guard offset + 4 <= bytes.count else { return nil }
        let word = UInt32(half) << 16 | UInt32(bytes[start + 2]) << 8 | UInt32(bytes[start + 3])
        return Instruction(address: address, length: 4, op: decode32(word, address: address))
    }

    private static func signed(_ value: UInt32, bits: Int) -> Int32 {
        let shift = 32 - bits
        return Int32(bitPattern: value << UInt32(shift)) >> Int32(shift)
    }

    private static func decode32(_ w: UInt32, address: UInt64) -> Op {
        let opcode = (w >> 25) & 0x3F
        let rt = Int((w >> 20) & 0x1F)
        let ra = Int((w >> 15) & 0x1F)
        let imm15 = w & 0x7FFF
        switch opcode {
        case 0x23: return .constant(rt: rt, value: (w & 0xFFFFF) << 12)                       // sethi
        case 0x22: return .constant(rt: rt, value: UInt32(bitPattern: signed(w & 0xFFFFF, bits: 20)))  // movi
        case 0x2C: return .or(rt: rt, ra: ra, imm: imm15)                                      // ori
        case 0x28: return .add(rt: rt, ra: ra, imm: signed(imm15, bits: 15))                   // addi
        case 0x00: return .load(rt: rt, ra: ra, imm: signed(imm15, bits: 15), size: 1)         // lbi
        case 0x10: return .load(rt: rt, ra: ra, imm: signed(imm15, bits: 15), size: 1)         // lbsi
        case 0x01: return .load(rt: rt, ra: ra, imm: signed(imm15, bits: 15) << 1, size: 2)    // lhi
        case 0x02: return .load(rt: rt, ra: ra, imm: signed(imm15, bits: 15) << 2, size: 4)    // lwi
        case 0x08: return .store(rt: rt, ra: ra, imm: signed(imm15, bits: 15), size: 1)        // sbi
        case 0x09: return .store(rt: rt, ra: ra, imm: signed(imm15, bits: 15) << 1, size: 2)   // shi
        case 0x0A: return .store(rt: rt, ra: ra, imm: signed(imm15, bits: 15) << 2, size: 4)   // swi
        case 0x1C where w & 0xFF == 0x02:                                                      // lw (indexed)
            return .loadIndexed(rt: rt, ra: ra, rb: Int((w >> 10) & 0x1F), shift: Int((w >> 8) & 0x3))
        case 0x24:                                                                             // j / jal
            // A word that only looks like a jump — data in the code, or
            // another chip's image — may point below zero: not a target.
            let reach = Int64(address) + Int64(signed(w & 0xFFFFFF, bits: 24)) * 2
            guard reach >= 0 else { return .other }
            let target = UInt64(reach)
            return w & 0x0100_0000 != 0 ? .call(target: target) : .jump(target: target)
        case 0x25 where w & 0x1F == 0x01:                                                      // jral
            return .callRegister(rb: Int((w >> 10) & 0x1F))
        case 0x25 where w & 0x3F == 0x00:                                                      // jr, not ret
            return .jumpRegister(rb: Int((w >> 10) & 0x1F))
        case 0x27 where (w >> 16) & 0xF == 0x2: return .branchZero(rt: rt, ifZero: true)       // beqz
        case 0x27 where (w >> 16) & 0xF == 0x3: return .branchZero(rt: rt, ifZero: false)      // bnez
        default: return .other
        }
    }

    private static func decode16(_ h: UInt16, address: UInt64) -> Op {
        let w = UInt32(h)
        let rt3 = Int((w >> 6) & 0x7)
        let ra3 = Int((w >> 3) & 0x7)
        let imm3 = Int32(w & 0x7)
        switch (w >> 9) & 0x3F {                                     // the 333 forms
        case 0x10: return .load(rt: rt3, ra: ra3, imm: imm3 << 2, size: 4)     // lwi333
        case 0x12: return .load(rt: rt3, ra: ra3, imm: imm3 << 1, size: 2)     // lhi333
        case 0x13: return .load(rt: rt3, ra: ra3, imm: imm3, size: 1)          // lbi333
        case 0x14: return .store(rt: rt3, ra: ra3, imm: imm3 << 2, size: 4)    // swi333
        case 0x16: return .store(rt: rt3, ra: ra3, imm: imm3 << 1, size: 2)    // shi333
        case 0x17: return .store(rt: rt3, ra: ra3, imm: imm3, size: 1)         // sbi333
        case 0x0E: return .add(rt: rt3, ra: ra3, imm: imm3)                    // addi333
        default: break
        }
        if (w >> 10) & 0x1F == 0x00 {                                          // mov55
            return .move(rt: Int((w >> 5) & 0x1F), ra: Int(w & 0x1F))
        }
        if (w >> 10) & 0x1F == 0x01 {                                          // movi55
            return .constant(rt: Int((w >> 5) & 0x1F), value: UInt32(bitPattern: signed(w & 0x1F, bits: 5)))
        }
        if (w >> 9) & 0x3F == 0x07 {                                           // subi45
            let rt4 = Int((w >> 5) & 0xF)
            let rt = rt4 < 12 ? rt4 : rt4 + 4
            return .add(rt: rt, ra: rt, imm: -Int32(w & 0x1F))
        }
        if (w >> 9) & 0x3F == 0x3D {                                           // movpi45
            let rt4 = Int((w >> 5) & 0xF)
            return .constant(rt: rt4 < 12 ? rt4 : rt4 + 4, value: (w & 0x1F) + 16)
        }
        if (w >> 11) & 0xF == 0x8 { return .branchZero(rt: Int((w >> 8) & 0x7), ifZero: true) }    // beqz38
        if (w >> 11) & 0xF == 0x9 { return .branchZero(rt: Int((w >> 8) & 0x7), ifZero: false) }   // bnez38
        if w >> 5 == 0x6E9 { return .callRegister(rb: Int(w & 0x1F)) }        // jral5
        if w >> 5 == 0x6E8 { return .jumpRegister(rb: Int(w & 0x1F)) }        // jr5
        if (w >> 8) & 0x7F == 0x55 {                                           // j8
            return .jump(target: UInt64(truncatingIfNeeded: Int64(address) + Int64(signed(w & 0xFF, bits: 8)) * 2))
        }
        return .other
    }

    /// What an instruction `decode` calls `.other` does to memory and to the
    /// registers, for a walk that must not keep a constant past a write, nor
    /// miss a store (`ECStartup`).
    struct Effects: Equatable {
        enum Store: Equatable {
            /// The first byte is at [base + offset].
            case at(base: Int, offset: Int32)
            /// A store whose first byte this does not read.
            case somewhere
        }
        var store: Store?
        var writes: [Int] = []
        /// A conditional branch `decode` does not name.
        var branches = false
    }

    static func effects(_ bytes: Data, at offset: Int) -> Effects {
        let start = bytes.startIndex + offset
        guard offset >= 0, offset + 2 <= bytes.count else { return Effects() }
        let half = UInt32(bytes[start]) << 8 | UInt32(bytes[start + 1])
        if half & 0x8000 != 0 { return effects16(half) }
        guard offset + 4 <= bytes.count else { return Effects() }
        return effects32(half << 16 | UInt32(bytes[start + 2]) << 8 | UInt32(bytes[start + 3]))
    }

    /// The encodings are those of Ghidra's `nds32.sinc` and `lsmw.sinc`.
    private static func effects32(_ w: UInt32) -> Effects {
        if w == 0x4000_0009 { return Effects() }           // nop, written as srli r0,r0,0
        let rt = Int((w >> 20) & 0x1F), ra = Int((w >> 15) & 0x1F), rb = Int((w >> 10) & 0x1F)
        switch (w >> 25) & 0x3F {
        case 0x0C, 0x0D, 0x0E, 0x0F:                       // sbi.bi, shi.bi, swi.bi, sdi.bi: the base moves after
            return Effects(store: .at(base: ra, offset: 0), writes: [ra])
        case 0x0B:                                         // sdi
            return Effects(store: .at(base: ra, offset: signed(w & 0x7FFF, bits: 15) << 2))
        case 0x04, 0x05, 0x06, 0x07, 0x14, 0x15, 0x16:     // the loads that move their base
            return Effects(writes: [rt, ra])
        case 0x1C where w & 0x08 != 0:                     // sb, sh, sw, sd with an index, and their .bi
            return w & 0x04 != 0 ? Effects(store: .at(base: ra, offset: 0), writes: [ra]) : Effects(store: .somewhere)
        case 0x1C:
            return Effects(writes: w & 0x04 != 0 ? [rt, ra] : [rt])
        case 0x1D:                                         // lmw, smw: rt...rb, and fp, gp, lp, sp by a mask
            let moves = w & 0x04 != 0 ? [ra] : []
            guard w & 0x20 == 0 else {
                // A push is the stack's own use.
                if ra == stackPointer { return Effects(store: .at(base: ra, offset: 0)) }
                // Upwards from the base, or a word past it; downwards is not read.
                return Effects(store: w & 0x08 != 0 ? .somewhere : .at(base: ra, offset: w & 0x10 != 0 ? 4 : 0),
                               writes: moves)
            }
            let named = [(0x200, 28), (0x100, 29), (0x80, 30), (0x40, 31)].filter { w & UInt32($0.0) != 0 }.map(\.1)
            return Effects(writes: (rt <= rb && rt < 28 ? Array(rt...rb) : []) + named + moves)
        case 0x1E:                                         // lhi.gp, lhsi.gp, shi.gp, lwi.gp, swi.gp
            switch (w >> 17) & 0x7 {
            case 4, 5: return Effects(store: .at(base: globalPointer, offset: signed(w & 0x3FFFF, bits: 18) << 1))
            case 7: return Effects(store: .at(base: globalPointer, offset: signed(w & 0x1FFFF, bits: 17) << 2))
            default: return Effects(writes: [rt])
            }
        case 0x1F where w & 0x80000 == 0:                  // sbi.gp
            return Effects(store: .at(base: globalPointer, offset: signed(w & 0x7FFFF, bits: 19)))
        case 0x19, 0x1B: return Effects(store: .somewhere) // a coprocessor's stores
        case 0x26, 0x27, 0x2D: return Effects(branches: true)
        case 0x20 where w & 0x1F == 0x16 || w & 0x1F == 0x17:   // divsr, divr: the remainder too
            return Effects(writes: [rt, Int((w >> 5) & 0x1F)])
        case 0x21 where w & 0x3F == 0x28 || w & 0x3F == 0x29:   // mulsr64, mulr64: a pair
            return Effects(writes: [rt & ~1, rt | 1])
        case 0x32: return Effects(writes: w & 0x1F == 0x02 ? [rt] : [])   // mfsr; mtsr, isb, dsb, ... write none
        default: return Effects(writes: [rt])
        }
    }

    private static func effects16(_ w: UInt32) -> Effects {
        let rt3 = Int((w >> 6) & 0x7), ra3 = Int((w >> 3) & 0x7), high3 = Int((w >> 8) & 0x7)
        let four = Int((w >> 5) & 0xF), rt4 = four < 12 ? four : four + 4
        if w == 0x9200 { return Effects() }                                                 // nop16, as srli45 r0,0
        switch (w >> 5) & 0x3FF {
        case 0x2EA: return Effects(store: .somewhere, writes: Array(0..<32))                // ex9.it: from a table
        case 0x2ED: return Effects(writes: [Int(w & 0x1F)])                                 // add5.pc
        default: break
        }
        switch (w >> 9) & 0x3F {
        case 0x15: return Effects(store: .at(base: ra3, offset: 0), writes: [ra3])          // swi333.bi
        case 0x11: return Effects(writes: [rt3, ra3])                                       // lwi333.bi
        case 0x1B: return Effects(store: .at(base: Int(w & 0x1F), offset: 0))               // swi450
        case 0x1C...0x1F:                                                                   // lwi37, swi37: from fp
            return w & 0x80 != 0 ? Effects(store: .at(base: 28, offset: Int32(w & 0x7F) << 2)) : Effects(writes: [high3])
        case 0x38...0x3B:                                                                   // the same from sp
            return w & 0x80 != 0 ? Effects(store: .at(base: stackPointer, offset: 0)) : Effects(writes: [high3])
        case 0x04, 0x05, 0x06, 0x08, 0x09, 0x19, 0x1A: return Effects(writes: [rt4])
        case 0x0A...0x0D, 0x0F, 0x18, 0x3F: return Effects(writes: [rt3])
        case 0x30...0x33: return Effects(writes: [15])                                      // slts45 and its kin: ta
        case 0x35 where w & 0x1E0 != 0: return Effects(store: .somewhere, writes: Array(0..<32))   // ex9.it
        case 0x28...0x2F, 0x34: return Effects(branches: true)                              // beqs38, bnes38, beqzs8
        case 0x3E where w & 0x100 == 0: return Effects(store: .at(base: stackPointer, offset: 0))   // push25, pop25
        case 0x3E where w & 0x100 != 0:                                                     // movd44
            let pair = Int((w >> 4) & 0xF) * 2
            return Effects(writes: [pair, pair + 1])
        default: return Effects()
        }
    }

    /// Where the code goes on after a switch's table at `table`, which holds
    /// halfword distances from the table itself (`movi r15,table; lh
    /// r0,[r15+(r0<<1)]; add r15,r0,r15; jr5 r15`): the nearest case follows
    /// the last row. Nil when the bytes are no such table.
    static func switchTableEnd(_ bytes: Data, at table: Int) -> Int? {
        var end = Int.max, row = table
        while row < end {
            guard row + 2 <= bytes.count else { return nil }
            let start = bytes.startIndex + row
            let distance = Int(bytes[start]) | Int(bytes[start + 1]) << 8
            guard distance & 1 == 0, distance > row - table else { return nil }
            end = min(end, table + distance)
            row += 2
        }
        return end
    }

    /// Register constants along a straight walk: what `sethi`/`ori`/`movi`/
    /// `addi` leave in each register. Any other write is not followed — the
    /// walks here read set-up code, where the values are built that way.
    /// `gp`, the global pointer: r29.
    static let globalPointer = 29
    /// `sp`, the stack pointer: r31.
    static let stackPointer = 31

    struct Constants {
        private(set) var values: [Int: UInt32] = [:]

        /// The registers named hold no known constant any more.
        mutating func forget(_ registers: [Int]) {
            for register in registers { values[register] = nil }
        }

        /// What another way to the same place also says.
        mutating func keepCommon(_ other: Constants) {
            values = values.filter { other.values[$0.key] == $0.value }
        }

        mutating func step(_ op: Op) {
            switch op {
            case let .constant(rt, value): values[rt] = value
            case let .or(rt, ra, imm): values[rt] = values[ra].map { $0 | imm }
            case let .add(rt, ra, imm): values[rt] = values[ra].map { UInt32(bitPattern: Int32(bitPattern: $0) &+ imm) }
            case let .move(rt, ra): values[rt] = values[ra]
            case let .load(rt, _, _, _): values[rt] = nil
            case let .loadIndexed(rt, _, _, _): values[rt] = nil
            default: break
            }
        }

        subscript(_ register: Int) -> UInt32? { values[register] }

        func holds(_ value: UInt32) -> Bool { values.values.contains(value) }
    }
}
