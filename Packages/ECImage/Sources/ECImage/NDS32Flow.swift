import Foundation

/// Where a value a routine is given goes: from an argument register, through
/// moves, sums, masks and shifts, a word of the stack and the calls it makes,
/// to a store at one of `targets`. For `ECFirmware.referencesPastExtent`: an
/// address the code hands to a wrapper of a wrapper of the flash routine is
/// followed to the registers that take it, and a time or a length handed to a
/// routine that writes the flash as well is not.
///
/// It reads each routine once, downwards. What a branch or a jump leads to
/// further on is read with what it brings there, and nothing falls through a
/// jump or a return. A way back is not read again.
struct NDS32ValueFlow {
    let image: Data
    let base: UInt64
    let extent: Int
    let targets: [Range<UInt64>]
    /// How many calls down a value is followed, and how many instructions of
    /// a routine are read.
    static let depth = 5, length = 128
    /// How many instructions all the walks of one reading may take together:
    /// an image made for it has as many routines as even addresses. Past it
    /// nothing more is said to reach a target. The longest of five real
    /// images takes 175 (`steps`).
    static let budget = 200_000
    private(set) var steps = 0

    private struct Question: Hashable { let entry: UInt64; let register: Int; let depth: Int }
    private var known: [Question: Bool] = [:]

    init(image: Data, base: UInt64, extent: Int, targets: [Range<UInt64>]) {
        (self.image, self.base, self.extent, self.targets) = (image, base, extent, targets)
    }

    /// Whether the routine at `entry` stores what it is given in `register`
    /// at one of the targets.
    mutating func reaches(from entry: UInt64, register: Int, depth: Int = Self.depth) -> Bool {
        guard steps < Self.budget else { return false }
        let question = Question(entry: entry, register: register, depth: depth)
        if let answer = known[question] { return answer }
        let answer = walk(entry, register, depth)
        known[question] = answer
        return answer
    }

    /// What is known at a place of a routine: the registers and the words of
    /// the stack that hold the value, and the constants.
    private struct State {
        var constants = NDS32.Constants()
        var carried: Set<Int>
        var stack: Set<Int> = []

        /// Two ways lead here: the value is where either brings it, a
        /// constant only what both do.
        mutating func join(_ other: State) {
            constants.keepCommon(other.constants)
            carried.formUnion(other.carried)
            stack.formUnion(other.stack)
        }

        /// A call leaves r6–r14 and the registers from fp on as they were.
        mutating func afterCall() {
            let lost = Array(0...5) + Array(15...27)
            constants.forget(lost)
            carried.subtract(lost)
        }

        mutating func write(_ register: Int, _ holds: Bool) { Self.keep(holds, register, &carried) }
        mutating func push(_ slot: Int, _ holds: Bool) { Self.keep(holds, slot, &stack) }

        private static func keep(_ holds: Bool, _ place: Int, _ places: inout Set<Int>) {
            if holds { places.insert(place) } else { places.remove(place) }
        }
    }

    private mutating func walk(_ entry: UInt64, _ register: Int, _ depth: Int) -> Bool {
        guard entry >= base, entry - base < UInt64(extent) else { return false }
        var offset = Int(entry - base)
        // The state the code comes on with, none past a jump or a return, and
        // those the branches bring to places further on.
        var present: State? = State(carried: [register])
        var ahead: [Int: State] = [:]
        func bring(_ state: State, to target: Int) {
            if ahead[target] == nil { ahead[target] = state } else { ahead[target]?.join(state) }
        }
        for _ in 0..<Self.length {
            if present == nil {
                guard let next = ahead.keys.filter({ $0 >= offset }).min() else { return false }
                offset = next
            }
            if let kept = ahead.removeValue(forKey: offset) {
                if present == nil { present = kept } else { present?.join(kept) }
            }
            steps += 1
            guard steps < Self.budget, var state = present, offset < extent,
                  let instruction = NDS32.decode(image, at: offset, base: base) else { return false }
            let effects = instruction.op == .other ? NDS32.effects(image, at: offset) : NDS32.Effects()
            var goesOn = true
            switch instruction.op {
            case let .store(rt, ra, imm, _):
                if state.carried.contains(rt), let value = state.constants[ra],
                   case let at = UInt64(truncatingIfNeeded: Int64(value) + Int64(imm)),
                   targets.contains(where: { $0.contains(at) }) { return true }
                if ra == NDS32.stackPointer { state.push(Int(imm), state.carried.contains(rt)) }
            case let .load(rt, ra, imm, _):
                state.write(rt, ra == NDS32.stackPointer && state.stack.contains(Int(imm)))
            case let .loadIndexed(rt, _, _, _), let .constant(rt, _):
                state.write(rt, false)
            case let .move(rt, ra), let .or(rt, ra, _), let .add(rt, ra, _):
                // The stack pointer moved: its words have other places now.
                if rt == NDS32.stackPointer { state.stack = [] }
                state.write(rt, state.carried.contains(ra))
            case let .call(callee):
                if callee != entry, handsOn(state, to: callee, depth) { return true }
                state.afterCall()
            case .callRegister:
                state.afterCall()
            case let .jump(target):
                let to = Int64(bitPattern: target) - Int64(bitPattern: base)
                if to > Int64(offset), to - Int64(offset) <= 0x100 {
                    bring(state, to: Int(to))
                } else if target != entry, handsOn(state, to: target, depth) {
                    // Another routine's end, or a loop's beginning.
                    return true
                }
                goesOn = false
            case .jumpRegister:
                goesOn = false
            case .branchZero:
                break
            case .other:
                if NDS32.isReturn(image, at: offset) {
                    goesOn = false
                } else if let slot = NDS32.stackSlot(image, at: offset) {
                    if slot.isStore { state.push(slot.offset, state.carried.contains(slot.register)) }
                    else { state.write(slot.register, state.stack.contains(slot.offset)) }
                } else if let pair = NDS32.pairMove(image, at: offset) {
                    let held = [0, 1].map { state.carried.contains(pair.from + $0) }
                    for half in 0...1 { state.write(pair.to + half, held[half]) }
                } else {
                    let holds = NDS32.sources(image, at: offset).contains { state.carried.contains($0) }
                    for register in effects.writes { state.write(register, holds) }
                }
            }
            state.constants.step(instruction.op)
            state.constants.forget(effects.writes)
            if let target = NDS32.branchTarget(image, at: offset), target > offset { bring(state, to: target) }
            offset += instruction.length
            present = goesOn && !(state.carried.isEmpty && state.stack.isEmpty) ? state : nil
        }
        return false
    }

    /// Whether a routine given what the arguments hold brings it to a target.
    private mutating func handsOn(_ state: State, to callee: UInt64, _ depth: Int) -> Bool {
        guard depth > 0 else { return false }
        for argument in 0...5 where state.carried.contains(argument) {
            if reaches(from: callee, register: argument, depth: depth - 1) { return true }
        }
        return false
    }
}

extension NDS32 {
    /// The registers an instruction `decode` calls `.other` makes its result
    /// of, where it is a sum, a mask, a shift or a widening. None for others:
    /// what a comparison or a load gives is not the value. The list holds what
    /// the flash routines read so far use and is not complete; one it leaves
    /// out loses the value, and never makes one.
    static func sources(_ bytes: Data, at offset: Int) -> [Int] {
        let start = bytes.startIndex + offset
        guard offset >= 0, offset + 2 <= bytes.count else { return [] }
        let half = UInt32(bytes[start]) << 8 | UInt32(bytes[start + 1])
        if half & 0x8000 != 0 {
            let rt3 = Int(half >> 6 & 0x7), ra3 = Int(half >> 3 & 0x7), rb3 = Int(half & 0x7)
            let four = Int(half >> 5 & 0xF), rt4 = four < 12 ? four : four + 4
            switch half >> 9 & 0x3F {
            case 0x04, 0x05: return [rt4, Int(half & 0x1F)]                 // add45, sub45
            case 0x06, 0x08, 0x09: return [rt4]                            // addi45, srai45, srli45
            case 0x0A: return [ra3]                                        // slli333
            case 0x0B where rb3 < 4: return [ra3]                          // zeb33, zeh33, seb33, seh33
            case 0x0B where rb3 == 7 && ra3 == 7: return [rt3]             // fexti33 of eight bits
            case 0x0C, 0x0D: return [ra3, rb3]                             // add333, sub333
            case 0x0F: return [ra3]                                        // subi333
            case 0x3F where rb3 == 6 || rb3 == 7: return [rt3, ra3]        // and33, or33
            default: return []
            }
        }
        guard offset + 4 <= bytes.count else { return [] }
        let w = half << 16 | UInt32(bytes[start + 2]) << 8 | UInt32(bytes[start + 3])
        let ra = Int(w >> 15 & 0x1F), rb = Int(w >> 10 & 0x1F)
        switch w >> 25 & 0x3F {
        case 0x2A: return [ra]                                             // andi
        case 0x20:
            switch w & 0x1F {
            case 0x00, 0x01, 0x02, 0x04: return [ra, rb]                   // add, sub, and, or
            case 0x08, 0x09, 0x0A, 0x10, 0x11, 0x13: return [ra]           // slli, srli, srai, seb, seh, zeh
            default: return []
            }
        default: return []
        }
    }

    /// The word of the stack `lwi37.sp` or `swi37.sp` names.
    static func stackSlot(_ bytes: Data, at offset: Int) -> (register: Int, offset: Int, isStore: Bool)? {
        let start = bytes.startIndex + offset
        guard offset >= 0, offset + 2 <= bytes.count, bytes[start] & 0xF8 == 0xF0 else { return nil }
        let low = Int(bytes[start + 1])
        return (Int(bytes[start] & 0x7), (low & 0x7F) << 2, low & 0x80 != 0)
    }

    /// `movd44`: two registers from two others.
    static func pairMove(_ bytes: Data, at offset: Int) -> (to: Int, from: Int)? {
        let start = bytes.startIndex + offset
        guard offset >= 0, offset + 2 <= bytes.count, bytes[start] == 0xFD else { return nil }
        return (Int(bytes[start + 1] >> 4) * 2, Int(bytes[start + 1] & 0xF) * 2)
    }

    /// Where a conditional branch leads, as an offset in `bytes`; nil for any
    /// other instruction, a branch that calls included.
    static func branchTarget(_ bytes: Data, at offset: Int) -> Int? {
        let start = bytes.startIndex + offset
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        if bytes[start] & 0x80 != 0 {
            switch bytes[start] {
            case 0xC0...0xCF,                                              // beqz38, bnez38
                 0xD0...0xD4, 0xD6...0xDC, 0xDE, 0xDF, 0xE8, 0xE9:         // beqs38, bnes38, beqzs8, bnezs8
                return offset + Int(Int8(bitPattern: bytes[start + 1])) * 2
            default: return nil
            }
        }
        guard offset + 4 <= bytes.count else { return nil }
        let half = Int32(bytes[start + 2]) << 8 | Int32(bytes[start + 3])
        switch bytes[start] >> 1 {
        case 0x26: return offset + Int((half << 18) >> 18) * 2               // beq, bne
        case 0x27 where 2...7 ~= bytes[start + 1] & 0xF:                   // beqz, bnez, bgez, bltz, bgtz, blez
            return offset + Int((half << 16) >> 16) * 2
        case 0x2D: return offset + Int(Int8(bitPattern: bytes[start + 3])) * 2   // beqc, bnec
        default: return nil
        }
    }

    /// `ret`, `ret5`, and `pop25`, which returns.
    static func isReturn(_ bytes: Data, at offset: Int) -> Bool {
        let start = bytes.startIndex + offset
        guard offset >= 0, offset + 2 <= bytes.count else { return false }
        let half = UInt32(bytes[start]) << 8 | UInt32(bytes[start + 1])
        if half & 0x8000 != 0 { return half & 0xFF80 == 0xFC80 || half >> 5 == 0x6EC }
        guard offset + 4 <= bytes.count else { return false }
        let w = half << 16 | UInt32(bytes[start + 2]) << 8 | UInt32(bytes[start + 3])
        return w >> 25 & 0x3F == 0x25 && w & 0x3F == 0x20
    }
}
