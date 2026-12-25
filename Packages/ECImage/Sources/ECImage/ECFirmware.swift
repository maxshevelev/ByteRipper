import Foundation
import PlatformKit

/// An EC firmware image read from a slice of a dump: where the linked image
/// ends, its identity, and what of the slice is not the image.
///
/// The identity is the SHA-256 of [0, extent) with the bytes the EC rewrites
/// in its own flash set to the family's values, so a BIOS copy and a read of
/// the chip of the same firmware are one module. The extent is where the
/// start-up code's `.data` copy source ends — the end of what the linker
/// placed — and, when that code cannot be read, the last byte that is not
/// erased (`ExtentSource.heuristic`).
public struct ECFirmware: Equatable, Sendable {
    public enum ExtentSource: String, Codable, Sendable {
        /// The end of the `.data` copy the reset code makes.
        case crt0
        /// The last byte that is not 0xFF, rounded up to 4.
        case heuristic
    }

    /// A byte the EC rewrites: where, what the slice holds, what the identity
    /// takes.
    public struct MaskedByte: Codable, Equatable, Sendable {
        public let offset: Int
        public let actual: UInt8
        public let normalised: UInt8
    }

    public let family: ECChipFamily
    public let sliceSize: Int
    public let extent: Int
    public let extentSource: ExtentSource
    /// The SHA-256 of the whole slice as read.
    public let rawSHA256: String
    /// The module's identity: [0, extent) normalised.
    public let sha256: String
    public let masked: [MaskedByte]
    /// True when bytes past the image are the EC's run-time data — a read of
    /// the chip, not a copy in a BIOS update.
    public let chipRead: Bool
    public let version: String?
    /// The image as Ghidra gets it: [0, extent), normalised.
    public let image: Data
    /// What the reset code does, when it was read.
    public let startup: ECStartup?

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case notEC
        case tailNotErased(firstAt: Int, extent: Int)

        public var description: String {
            switch self {
            case .notEC:
                return "not an EC firmware image of a known family"
            case let .tailNotErased(at, extent):
                return String(format: "the slice holds bytes past the image's end (0x%X) at 0x%X, outside the "
                              + "area the EC keeps its run-time data in: neither an erased BIOS copy nor a "
                              + "read of the chip", extent, at)
            }
        }
    }

    public static func isEC(_ data: Data) -> Bool { ECChipFamily.family(of: data) != nil }

    public init(slice data: Data) throws {
        let data = Data(data)   // zero-based indices
        guard let family = ECChipFamily.family(of: data) else { throw Failure.notEC }
        self.family = family
        sliceSize = data.count
        rawSHA256 = Self.hex(data)
        version = family.version(of: data)

        // The reset code is read for NDS32 only: an 8051 image's extent is
        // where its bytes end.
        let startup = family.architecture == .nds32 ? ECStartup(data, family: family) : nil
        let extent: Int
        if let startup, let end = startup.dataSourceEnd {
            extent = end
            extentSource = .crt0
        } else {
            let limit = min(data.count, family.runtimeAreaStart)
            var last = limit - 1
            while last >= 0, data[last] == 0xFF { last -= 1 }
            extent = min(data.count, (last + 1 + 3) & ~3)
            extentSource = .heuristic
        }
        self.extent = extent
        self.startup = startup

        // Past the image: erased in a BIOS copy; in a chip read, the EC's
        // run-time data and nothing between.
        var firstWritten: Int?
        for at in extent..<data.count where data[at] != 0xFF {
            firstWritten = at
            break
        }
        if let first = firstWritten {
            guard first >= family.runtimeAreaStart else {
                throw Failure.tailNotErased(firstAt: first, extent: extent)
            }
            chipRead = true
        } else {
            chipRead = false
        }

        var image = data.prefix(extent)
        var masked: [MaskedByte] = []
        for (offset, value) in family.rewrittenBytes.sorted(by: { $0.key < $1.key }) where offset < extent {
            masked.append(MaskedByte(offset: offset, actual: image[offset], normalised: value))
            image[offset] = value
        }
        self.masked = masked
        self.image = Data(image)
        sha256 = Self.hex(self.image)
    }

    /// The name a module gets: the version string, in the letters a module's
    /// name may have.
    public var moduleName: String {
        let text = version ?? "EC-\(sha256.prefix(8))"
        let name = String(text.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || "._-".unicodeScalars.contains($0)
                ? Character($0) : "-"
        })
        return name.isEmpty ? "EC" : name
    }

    /// A constant the code builds that points past the image's extent, into
    /// the flash the dump has or beyond it: `address`, and `from`, the instruction
    /// that completes it (the `ori`/`addi` after a `sethi`, or the load or
    /// store whose base and offset reach it).
    public struct FlashReference: Codable, Equatable, Sendable {
        public let address: Int
        public let from: Int
    }

    /// Every such reference, found by a straight walk of the code — from
    /// the vectors' end to the `.data` copy's source, or the extent — with
    /// the register constants `sethi`/`ori`/`movi`/`addi` leave.
    ///
    /// A value past the extent is a reference only when the code uses it as
    /// a flash address, which the walk proves three ways:
    ///
    /// - dereferenced: a load or a store through the register holding it,
    ///   before the next control transfer the decoder knows (a call, a jump,
    ///   a `beqz`/`bnez`), which ends what the walk can say of a register;
    /// - passed to a flash routine: at a direct call, an argument register
    ///   (r0–r5) still holds it, and the callee writes the flash address
    ///   registers (`flashAddressRegisters`, ECINDAR) in its first
    ///   instructions, or calls a routine that does (`storesFlashAddress`);
    /// - passed split into bytes to a flash routine that takes it so
    ///   (`storesFlashBytes`): r0, r1, r2 hold bytes whose `r0 << 16 | r1 << 8 | r2` lies past the extent — the order the
    ///   routine at 0x1E596 writes them to ECINDAR2, 1, 0 (0x16A0C on
    ///   IT8227E: `(2, 0xA6, 0)` to 0x71CE, which reads 0x2A600). The `from`
    ///   is the call.
    ///
    /// Then the instruction that completed the value (the `ori`/`addi` after
    /// a `sethi`, or the `movi`) is a `from`, and so is a load or store that
    /// reached it. A value the code moves on through an instruction the
    /// decoder does not follow (a `mov`, an `add` of two registers) before
    /// the call is lost: 0x2BC00 at 0x11D10, a base of a loop's addresses. A value that is only built — `movi a1,0x249f0` at 0x15424,
    /// 150000 passed to the timer routine at 0x20E36 — is no reference, and
    /// neither is an address handed on through a routine that only keeps it
    /// for another to write: the walk cannot tell that from a count. Sorted
    /// by address, then by `from`.
    public var referencesPastExtent: [FlashReference] {
        guard family.architecture == .nds32 else { return [] }
        let base = Int(family.flashBase)
        // Past the slice too: a chip's flash may be longer than what was read
        // of it, and ends before the data RAM.
        let target = (base + extent)..<max(base + sliceSize, Int(family.ram.lowerBound))
        let end = startup?.dataSource.map { min(Int($0), extent) } ?? extent
        var constants = NDS32.Constants()
        var found = Set<[Int]>()
        var routines: [UInt64: Bool] = [:], byteRoutines: [UInt64: Bool] = [:]
        // The register a past-extent value was completed in, and where.
        var built: [Int: (address: Int, from: Int)] = [:]
        var pending: (register: Int, address: Int, from: Int)?
        var offset = 0x100
        while offset < end, let instruction = NDS32.decode(image, at: offset, base: family.flashBase) {
            let op = instruction.op
            if let held = pending {
                let extends: Bool
                switch op {
                case let .or(rt, ra, _), let .add(rt, ra, _): extends = ra == held.register && rt == held.register
                default: extends = false
                }
                if !extends { built[held.register] = (held.address, held.from) }
                pending = nil
            }
            switch op {
            case let .load(_, ra, imm, _), let .store(_, ra, imm, _):
                if let value = constants[ra], let source = built[ra], source.address == Int(value) {
                    let at = Int(Int64(value) + Int64(imm))
                    if target.contains(at) {
                        found.insert([at, Int(instruction.address)])
                        found.insert([source.address, source.from])
                    }
                }
            case let .call(callee):
                let isFlash: Bool
                if let known = routines[callee] {
                    isFlash = known
                } else {
                    isFlash = storesFlashAddress(at: callee, depth: 1)
                    routines[callee] = isFlash
                }
                if isFlash, let high = constants[0], let middle = constants[1], let low = constants[2],
                   high <= 0xFF, middle <= 0xFF, low <= 0xFF,
                   byteRoutines[callee] ?? storesFlashBytes(at: callee, depth: 1) {
                    byteRoutines[callee] = true
                    let at = Int(high << 16 | middle << 8 | low)
                    if target.contains(at) { found.insert([at, Int(instruction.address)]) }
                }
                if isFlash {
                    for register in 0...5 {
                        if let source = built[register], constants[register].map(Int.init) == source.address {
                            found.insert([source.address, source.from])
                        }
                    }
                }
            default: break
            }
            switch op {
            case .jumpRegister:
                // A switch's table stands in the code: read as instructions,
                // its rows give values nobody builds (0x0344, 0x0378 of
                // NM-D711's at 0xFF94 read as `movi r0,0x37803`).
                let next = offset + instruction.length
                if constants.holds(UInt32(truncatingIfNeeded: base + next)),
                   let after = NDS32.switchTableEnd(image, at: next), after <= end {
                    offset = after - instruction.length
                }
                constants = NDS32.Constants()
                built = [:]
            case .call, .callRegister, .jump, .branchZero:
                constants = NDS32.Constants()
                built = [:]
            default: break
            }
            constants.step(op)
            switch op {
            case let .constant(rt, _), let .or(rt, _, _), let .add(rt, _, _):
                built[rt] = nil
                if let value = constants[rt], target.contains(Int(value)) {
                    pending = (rt, Int(value), Int(instruction.address))
                }
            case let .load(rt, _, _, _), let .loadIndexed(rt, _, _, _):
                built[rt] = nil
            default: break
            }
            offset += instruction.length
        }
        return found.sorted { $0[0] != $1[0] ? $0[0] < $1[0] : $0[1] < $1[1] }
            .map { FlashReference(address: $0[0], from: $0[1]) }
    }

    /// Whether the routine at `entry` stores to the flash address registers
    /// in its first 64 instructions, up to its first jump — or, with `depth`
    /// left, calls a routine that does: the EC's own flash read and write
    /// routines (0x20E6, 0x2400, 0x1E596 on IT8227E) load the address into
    /// ECINDAR before anything else, and their wrappers (0x71CE, 0x11D4A)
    /// call them first.
    func storesFlashAddress(at entry: UInt64, depth: Int) -> Bool {
        let base = Int(family.flashBase)
        guard entry >= family.flashBase, Int(entry) - base < extent else { return false }
        var constants = NDS32.Constants()
        var offset = Int(entry) - base
        for _ in 0..<64 {
            guard offset < extent, let instruction = NDS32.decode(image, at: offset, base: family.flashBase) else { break }
            switch instruction.op {
            case let .store(_, ra, imm, _):
                if let value = constants[ra],
                   family.flashAddressRegisters.contains(UInt64(truncatingIfNeeded: Int64(value) + Int64(imm))) { return true }
            case let .call(callee):
                if depth > 0, callee != entry, storesFlashAddress(at: callee, depth: depth - 1) { return true }
                constants = NDS32.Constants()
            case .callRegister, .jumpRegister, .jump: return false
            default: break
            }
            constants.step(instruction.op)
            offset += instruction.length
        }
        return false
    }

    /// Whether the routine at `entry` takes a flash address as bytes: stores
    /// the r0, r1 and r2 it was called with to ECINDAR2, 1 and 0 in its first
    /// 64 instructions, or hands them on to one that does. A routine that
    /// takes a command or a count there is not one: `f(5, 0, 0)` is no 0x50000.
    func storesFlashBytes(at entry: UInt64, depth: Int) -> Bool {
        let base = Int(family.flashBase)
        guard entry >= family.flashBase, Int(entry) - base < extent else { return false }
        var constants = NDS32.Constants()
        var given: Set<Int> = [0, 1, 2], stored: Set<Int> = []
        var offset = Int(entry) - base
        for _ in 0..<64 {
            guard offset < extent, let instruction = NDS32.decode(image, at: offset, base: family.flashBase) else { break }
            switch instruction.op {
            case let .store(rt, ra, imm, 1):
                if given.contains(rt), let value = constants[ra],
                   Int64(value) + Int64(imm) == Int64(family.flashAddressRegisters.lowerBound) + Int64(2 - rt) {
                    stored.insert(rt)
                    if stored.count == 3 { return true }
                }
            case let .call(callee):
                return depth > 0 && callee != entry && given.count == 3 && storesFlashBytes(at: callee, depth: depth - 1)
            case let .jump(target):
                // A short way ahead, over the busy flash's wait (NM-F701's 0x1D0C2).
                guard target > instruction.address, target - instruction.address <= 0x40 else { return false }
                offset = Int(target) - base
                continue
            case .callRegister, .jumpRegister: return false
            case let .constant(rt, _), let .or(rt, _, _), let .add(rt, _, _), let .move(rt, _),
                 let .load(rt, _, _, _), let .loadIndexed(rt, _, _, _):
                given.remove(rt)
            default: break
            }
            constants.step(instruction.op)
            offset += instruction.length
        }
        return false
    }

    /// The layout the review pass names, read from the image.
    public var layout: ECLayout { ECLayout(image, family: family, startup: startup) }

    static func hex(_ data: Data) -> String {
        Platform.sha256Hex(of: data)
    }
}

/// What the reset code does, read from its instructions: the `.data` copy
/// (source, target, length) and the call it ends in, `main`.
public struct ECStartup: Codable, Equatable, Sendable {
    public let resetEntry: UInt64
    public let dataSource: UInt64?
    public let dataTarget: UInt64?
    public let dataLength: UInt64?
    /// The last direct call before the reset code's endless loop.
    public let main: UInt64?
    /// What the reset code leaves in `gp` (r29) when it calls `main`: the
    /// base the code addresses its globals from. Nil when it sets none.
    public let globalPointer: UInt64?

    public var dataSourceEnd: Int? {
        guard let dataSource, let dataLength else { return nil }
        return Int(dataSource + dataLength)
    }

    /// Nil when the first vector is not a jump into the image.
    init?(_ data: Data, family: ECChipFamily) {
        guard let first = NDS32.decode(data, at: 0), case let .jump(reset) = first.op,
              reset < UInt64(data.count) else { return nil }
        resetEntry = reset
        var constants = NDS32.Constants()
        var tested: Int?
        var source: UInt64?
        var target: UInt64?
        var length: UInt64?
        var lastCall: UInt64?
        var main: UInt64?
        var gp: UInt32?
        var offset = Int(reset)
        for _ in 0..<400 {
            guard let instruction = NDS32.decode(data, at: offset) else { break }
            switch instruction.op {
            case let .branchZero(rt, true):
                tested = rt
            case let .load(_, ra, imm, _) where source == nil:
                // The first load from a constant address in the image, past
                // the vectors: the copy's source, its length the register the
                // copy was guarded by.
                if let base = constants[ra] {
                    let at = UInt64(truncatingIfNeeded: Int64(base) + Int64(imm))
                    if at >= 0x100, at < UInt64(data.count), let tested, let count = constants[tested], count > 0 {
                        source = at
                        length = UInt64(count)
                    }
                }
            case let .store(_, ra, imm, _) where source != nil && target == nil:
                if let base = constants[ra] {
                    let at = UInt64(truncatingIfNeeded: Int64(base) + Int64(imm))
                    if family.ram.contains(at) { target = at }
                }
            case let .call(callee):
                lastCall = callee
            case let .callRegister(rb):
                lastCall = constants[rb].map(UInt64.init)
            case let .jump(to) where to == instruction.address:
                main = lastCall
            default:
                break
            }
            constants.step(instruction.op)
            if main != nil { break }
            gp = constants[NDS32.globalPointer]
            offset += instruction.length
        }
        if let source, let length, Int(source + length) <= data.count, target != nil {
            dataSource = source
            dataTarget = target
            dataLength = length
        } else {
            dataSource = nil
            dataTarget = nil
            dataLength = nil
        }
        self.main = main
        globalPointer = main == nil ? nil : gp.map(UInt64.init)
    }
}
