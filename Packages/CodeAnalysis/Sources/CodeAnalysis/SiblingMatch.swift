import Foundation

/// Two builds of one firmware, function by function: which of the source's
/// functions the target holds byte for byte, which only with their addresses
/// moved, which changed, and where each one is in the target — what carrying
/// a review from one build to the other rests on.
///
/// The shift between the builds is read from the bytes, never given: a
/// function long enough to be telling that occurs once in the target is an
/// anchor, anchors that agree on the shift make a run, and an address is
/// shifted by its run's. Between two runs that disagree the change in shift
/// happened somewhere; there both are tried. Past `extent` — a flash data
/// area, erased space — nothing moves.
///
/// A function is compared instruction by instruction at the source's own
/// instruction starts, the ones its analysis found: a decode that runs
/// straight through the bytes falls out of step on a table inside a body.
/// What may differ is what the shift moves — a branch's target, an address
/// inside the image — and it must differ by exactly the shift; everything
/// else, a RAM or register address, a constant, the registers, must be the
/// same. The instruction set is the `Architecture`'s.
public enum SiblingMatch {
    public struct Function: Equatable, Sendable {
        public let entry: Int
        /// The bytes from the entry the body takes.
        public let size: Int
        /// Where its instructions start, as its analysis found them; empty
        /// reads every byte as data.
        public let starts: [Int]

        public init(entry: Int, size: Int, starts: [Int]) {
            self.entry = entry
            self.size = size
            self.starts = starts
        }
    }

    public enum Status: String, Codable, Sendable, CaseIterable {
        /// The same bytes at the shifted place.
        case identical
        /// The same instructions, only what the shift moves moved with it.
        case relocated
        /// Mostly the same, with instructions that differ for real.
        case changed
        /// Not found in the target.
        case unpaired
    }

    public struct Pair: Equatable, Sendable {
        public let source: Int
        /// Where it is in the target; nil when it is unpaired.
        public let target: Int?
        public let status: Status
        /// The target's analysis has a function there.
        public let existsInTarget: Bool
        /// The source addresses of the instructions or bytes that differ for
        /// real, in a changed function: every one when it is `inStep`, at
        /// most `differenceLimit` otherwise.
        public let differences: [Int]
        /// A changed function compared in step: every instruction that differs
        /// is as long in both builds, and nine in ten of its instructions are
        /// the same, so every instruction but the `differences` is at its
        /// offset from the entry. Not so for one that grew or shrank.
        public var inStep: Bool = false
    }

    /// A stretch of the source moved by one amount; `end` is open.
    public struct Shift: Equatable, Sendable {
        public let start: Int
        public let end: Int
        public let delta: Int
    }

    /// A 32-bit word of data outside every function that differs between the
    /// builds: a pointer the shift moved, or a value that changed.
    public struct DataWord: Equatable, Sendable {
        public let source: Int
        public let target: Int
        public let relocated: Bool
    }

    public struct Result: Equatable, Sendable {
        public let pairs: [Pair]
        public let shifts: [Shift]
        /// Where the shift changes and the bytes do not say exactly where:
        /// both runs' amounts are tried there.
        public let unsettled: [Shift]
        /// Target functions no source function was paired with.
        public let targetOnly: [Int]
        public let relocatedData: [DataWord]
        public let changedData: [DataWord]
        /// Where the shift stops: at and past it nothing moved.
        public let extent: Int

        public func count(_ status: Status) -> Int { pairs.filter { $0.status == status }.count }
    }

    static let differenceLimit = 16
    /// The shortest body that can be an anchor: shorter ones occur by chance.
    static let anchorSize = 12

    /// What can change between builds in one instruction set.
    public enum Architecture: Sendable {
        /// Andes NDS32, big-endian, as an ITE EC's firmware.
        case nds32
    }

    /// `extent` is in the source's addresses: where its image ends, past
    /// which nothing moved.
    public static func match(source: [UInt8], functions: [Function], target: [UInt8], targetEntries: Set<Int>,
                             extent: Int, architecture: Architecture = .nds32) -> Result {
        let map = ShiftMap.read(source: source, functions: functions, target: target, extent: extent)
        let decoder = NDS32(imageSize: max(source.count, target.count))
        var pairs: [Pair] = []
        var covered: [Range<Int>] = []
        for function in functions.sorted(by: { $0.entry < $1.entry }) {
            covered.append(function.entry..<(function.entry + function.size))
            var best: (entry: Int, verdict: Verdict)?
            for entry in map.candidates(function.entry) where entry >= 0 && entry < target.count {
                let verdict = compare(function, at: entry, source: source, target: target, map: map,
                                      decoder: decoder)
                if best == nil || verdict.better(than: best!.verdict) { best = (entry, verdict) }
                if verdict.differences.isEmpty { break }
            }
            guard let best, best.verdict.agreement >= 0.5 else {
                // A body that grew or shrank falls out of step: where the
                // target's analysis has a function at a place the shift
                // gives, it is that function, changed.
                if let entry = map.candidates(function.entry).first(where: targetEntries.contains) {
                    pairs.append(Pair(source: function.entry, target: entry, status: .changed, existsInTarget: true,
                                      differences: Array((best?.verdict.differences ?? []).prefix(differenceLimit))))
                } else {
                    pairs.append(Pair(source: function.entry, target: nil, status: .unpaired, existsInTarget: false,
                                      differences: []))
                }
                continue
            }
            let status: Status = !best.verdict.differences.isEmpty ? .changed
                : best.verdict.sameBytes ? .identical : .relocated
            pairs.append(Pair(source: function.entry, target: best.entry, status: status,
                              existsInTarget: targetEntries.contains(best.entry),
                              differences: best.verdict.differences,
                              inStep: status == .changed && best.verdict.sameLengths && best.verdict.agreement >= 0.9))
        }
        let paired = Set(pairs.compactMap(\.target))
        let targetOnly = targetEntries.filter { !paired.contains($0) && $0 < extent }.sorted()
        let (relocated, changed) = data(outside: covered, source: source, target: target, map: map,
                                        decoder: decoder, extent: extent)
        return Result(pairs: pairs, shifts: map.shifts, unsettled: map.unsettled, targetOnly: targetOnly,
                      relocatedData: relocated, changedData: changed, extent: extent)
    }

    // MARK: - The shift

    struct ShiftMap {
        let shifts: [Shift]
        let unsettled: [Shift]
        let extent: Int

        /// Where a source address may be in the target: one place inside a
        /// run, two where the runs on either side disagree.
        func candidates(_ address: Int) -> [Int] {
            if address >= extent || shifts.isEmpty { return [address] }
            for gap in unsettled where gap.start <= address && address < gap.end {
                let before = shifts.last { $0.start <= gap.start }?.delta ?? gap.delta
                return Array(Set([address + before, address + gap.delta])).sorted()
            }
            let shift = shifts.last { $0.start <= address } ?? shifts[0]
            return [address + shift.delta]
        }

        /// Whether `target` is where `address` can be.
        func maps(_ address: Int, to target: Int) -> Bool { candidates(address).contains(target) }

        static func read(source: [UInt8], functions: [Function], target: [UInt8], extent: Int) -> ShiftMap {
            // Anchors: a body that occurs once in the target, found through an
            // index of the target's 4-byte prefixes.
            var index: [UInt32: [Int]] = [:]
            if target.count >= 4 {
                for at in 0...(target.count - 4) {
                    let key = UInt32(target[at]) << 24 | UInt32(target[at + 1]) << 16
                        | UInt32(target[at + 2]) << 8 | UInt32(target[at + 3])
                    index[key, default: []].append(at)
                }
            }
            var anchors: [(entry: Int, end: Int, delta: Int)] = []
            for function in functions where function.size >= anchorSize && function.entry + function.size <= source.count {
                let body = source[function.entry..<(function.entry + function.size)]
                let key = UInt32(body[body.startIndex]) << 24 | UInt32(body[body.startIndex + 1]) << 16
                    | UInt32(body[body.startIndex + 2]) << 8 | UInt32(body[body.startIndex + 3])
                let found = (index[key] ?? []).filter {
                    $0 + body.count <= target.count && target[$0..<($0 + body.count)].elementsEqual(body)
                }
                if found.count == 1 { anchors.append((function.entry, function.entry + function.size, found[0] - function.entry)) }
            }
            anchors.sort { $0.entry < $1.entry }
            // Runs of anchors that agree; a lone anchor among others is chance.
            var runs: [(start: Int, end: Int, delta: Int, count: Int)] = []
            for anchor in anchors {
                if let last = runs.last, last.delta == anchor.delta {
                    runs[runs.count - 1] = (last.start, anchor.end, last.delta, last.count + 1)
                } else {
                    runs.append((anchor.entry, anchor.end, anchor.delta, 1))
                }
            }
            // A lone anchor is not trusted to start a run of its own, but the
            // stretch it stands in is not trusted to the runs around it either.
            let lone = runs.filter { $0.count < 2 }
            runs = runs.filter { $0.count >= 2 }
            var merged: [(start: Int, end: Int, delta: Int)] = []
            var doubtful: [Shift] = []
            for run in runs {
                if let last = merged.last, last.delta == run.delta {
                    for other in lone where other.start >= last.end && other.end <= run.start && other.delta != run.delta {
                        doubtful.append(Shift(start: last.end, end: run.start, delta: other.delta))
                    }
                    merged[merged.count - 1] = (last.start, run.end, last.delta)
                } else {
                    merged.append((run.start, run.end, run.delta))
                }
            }
            guard !merged.isEmpty else { return ShiftMap(shifts: [], unsettled: [], extent: extent) }
            var shifts: [Shift] = []
            var unsettled: [Shift] = []
            for (index, run) in merged.enumerated() {
                let start = index == 0 ? 0 : run.start
                let end = index + 1 < merged.count ? run.end : extent
                shifts.append(Shift(start: start, end: end, delta: run.delta))
                if index + 1 < merged.count, run.end < merged[index + 1].start {
                    unsettled.append(Shift(start: run.end, end: merged[index + 1].start,
                                           delta: merged[index + 1].delta))
                }
            }
            return ShiftMap(shifts: shifts, unsettled: (unsettled + doubtful).sorted { $0.start < $1.start },
                            extent: extent)
        }
    }

    // MARK: - A function

    struct Verdict {
        var differences: [Int] = []
        var compared = 0
        var sameBytes = true
        /// Every instruction that differs is as long in both builds: what
        /// follows it stays at its offset.
        var sameLengths = true

        var agreement: Double { compared == 0 ? 0 : Double(compared - differences.count) / Double(compared) }

        func better(than other: Verdict) -> Bool {
            differences.count < other.differences.count
                || (differences.count == other.differences.count && sameBytes && !other.sameBytes)
        }
    }

    static func compare(_ function: Function, at entry: Int, source: [UInt8], target: [UInt8], map: ShiftMap,
                        decoder: NDS32) -> Verdict {
        var verdict = Verdict()
        let delta = entry - function.entry
        let end = function.entry + function.size
        guard end <= source.count, entry + function.size <= target.count else {
            verdict.compared = 1
            verdict.differences = [function.entry]
            return verdict
        }
        verdict.sameBytes = source[function.entry..<end].elementsEqual(target[entry..<(entry + function.size)])
        let starts = function.starts.filter { $0 >= function.entry && $0 < end }.sorted()
        let sourceCode = decoder.decode(source, starts: starts)
        let targetCode = decoder.decode(target, starts: starts.map { $0 + delta })
        var inInstructions = Set<Int>()
        for (index, start) in starts.enumerated() {
            verdict.compared += 1
            let a = sourceCode[index], b = targetCode[index]
            for byte in start..<(start + a.length) { inInstructions.insert(byte) }
            if !decoder.same(a, b, map: map) {
                verdict.differences.append(start)
                if a.length != b.length { verdict.sameLengths = false }
            }
        }
        // The bytes of the body no instruction holds: a table inside it.
        var byte = function.entry
        while byte < end {
            if inInstructions.contains(byte) { byte += 1; continue }
            verdict.compared += 1
            if source[byte] != target[byte + delta] {
                let word = byte & ~3
                if !pointerMoved(word, delta: delta, source: source, target: target, map: map, decoder: decoder) {
                    verdict.differences.append(byte)
                }
                byte = word + 4
                continue
            }
            byte += 1
        }
        return verdict
    }

    /// The little-endian word at `word` is an address inside the image in
    /// both builds, and the target's is where the source's moved to.
    static func pointerMoved(_ word: Int, delta: Int, source: [UInt8], target: [UInt8], map: ShiftMap,
                             decoder: NDS32) -> Bool {
        guard word >= 0, word + 4 <= source.count, word + delta + 4 <= target.count, word + delta >= 0 else { return false }
        let a = littleEndian(source, word), b = littleEndian(target, word + delta)
        return a < decoder.imageSize && b < decoder.imageSize && map.maps(a, to: b)
    }

    static func littleEndian(_ bytes: [UInt8], _ at: Int) -> Int {
        Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
    }

    // MARK: - Data

    static func data(outside functions: [Range<Int>], source: [UInt8], target: [UInt8], map: ShiftMap,
                     decoder: NDS32, extent: Int) -> (relocated: [DataWord], changed: [DataWord]) {
        let bodies = functions.sorted { $0.lowerBound < $1.lowerBound }
        var relocated: [DataWord] = [], changed: [DataWord] = []
        var inBody = Array(repeating: false, count: min(extent, source.count))
        for body in bodies {
            for byte in body where byte < inBody.count { inBody[byte] = true }
        }
        var byte = 0
        while byte < inBody.count {
            if inBody[byte] { byte += 1; continue }
            let places = map.candidates(byte).filter { $0 >= 0 && $0 < target.count }
            // Its place is past the target's end: nothing there to differ.
            if places.isEmpty { byte += 1; continue }
            if places.contains(where: { target[$0] == source[byte] }) { byte += 1; continue }
            let word = byte & ~3
            let deltas = places.map { $0 - byte }
            if let delta = deltas.first(where: {
                pointerMoved(word, delta: $0, source: source, target: target, map: map, decoder: decoder)
            }) {
                relocated.append(DataWord(source: word, target: word + delta, relocated: true))
                byte = word + 4
                continue
            }
            // Code outside every function: an instruction whose branch or
            // address moved.
            if let end = deltas.lazy.compactMap({
                decoder.movedInstruction(covering: byte, delta: $0, source: source, target: target, map: map)
            }).first {
                byte = end
                continue
            }
            changed.append(DataWord(source: word, target: word + deltas[0], relocated: false))
            byte = word + 4
        }
        return (relocated, changed)
    }

    // MARK: - NDS32

    struct NDS32 {
        let imageSize: Int

        enum Kind: Equatable {
            /// Compared byte for byte.
            case plain
            /// A PC-relative branch or call; `mask` keeps what is not the offset.
            case relative(target: Int, mask: UInt32)
            /// An address inside the image, whole or completed by a pair.
            case absolute(address: Int, mask: UInt32)
            /// A `movi` value that may be an address inside the image or a
            /// number that only looks like one (0xFFFF, 150000): the same
            /// value, or the value moved. The same value passes, so an
            /// address the target failed to move reads as moved here.
            case value(Int, mask: UInt32)
            /// A `sethi` into the image whose low part is not found: the page
            /// of an address. The same page passes, as a `value` does.
            case page(high: Int, mask: UInt32)
        }

        struct Instruction: Equatable {
            let address: Int
            let length: Int
            let word: UInt32
            var kind: Kind
        }

        static func signed(_ value: UInt32, _ bits: Int) -> Int {
            let value = Int(value)
            return value & (1 << (bits - 1)) != 0 ? value - (1 << bits) : value
        }

        /// The scale of a load or store's immediate, by its first byte.
        static let loadScale: [UInt8: Int] = [0x00: 1, 0x01: 1, 0x02: 2, 0x03: 2, 0x04: 4, 0x05: 4,
                                              0x10: 1, 0x11: 1, 0x12: 2, 0x13: 2, 0x14: 4, 0x15: 4,
                                              0x20: 1, 0x21: 1, 0x22: 2, 0x23: 2]
        static let postIncrement: Set<UInt8> = [0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x18, 0x19, 0x1A, 0x1B,
                                                0x1C, 0x1D, 0x28, 0x29, 0x2A, 0x2B]
        static let stores: Set<UInt8> = [0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x18, 0x19, 0x1A, 0x1B, 0x1C, 0x1D]

        func instruction(_ bytes: [UInt8], at pc: Int) -> Instruction {
            guard pc >= 0, pc + 2 <= bytes.count else { return Instruction(address: pc, length: 2, word: 0, kind: .plain) }
            let first = bytes[pc]
            if first & 0x80 != 0 {
                let half = UInt32(bytes[pc]) << 8 | UInt32(bytes[pc + 1])
                let branch = (0xC0...0xCF).contains(first) || first == 0xE8 || first == 0xE9
                    || ((0xD0...0xDF).contains(first) && first != 0xDD)
                let kind: Kind = branch ? .relative(target: pc + Self.signed(half & 0xFF, 8) * 2, mask: 0xFF00) : .plain
                return Instruction(address: pc, length: 2, word: half, kind: kind)
            }
            guard pc + 4 <= bytes.count else { return Instruction(address: pc, length: 4, word: 0, kind: .plain) }
            let word = UInt32(bytes[pc]) << 24 | UInt32(bytes[pc + 1]) << 16 | UInt32(bytes[pc + 2]) << 8 | UInt32(bytes[pc + 3])
            var kind: Kind = .plain
            switch first {
            case 0x48, 0x49: kind = .relative(target: pc + Self.signed(word & 0xFFFFFF, 24) * 2, mask: 0xFF00_0000)
            case 0x4C, 0x4D: kind = .relative(target: pc + Self.signed(word & 0x3FFF, 14) * 2, mask: 0xFFFF_C000)
            case 0x4E, 0x4F: kind = .relative(target: pc + Self.signed(word & 0xFFFF, 16) * 2, mask: 0xFFFF_0000)
            case 0x5A, 0x5B: kind = .relative(target: pc + Self.signed(word & 0xFF, 8) * 2, mask: 0xFFFF_FF00)
            case 0x44, 0x45:
                let value = Self.signed(word & 0xFFFFF, 20)
                if value >= 0x1000 && value < imageSize { kind = .value(value, mask: 0xFFF0_0000) }
            default: break
            }
            return Instruction(address: pc, length: 4, word: word, kind: kind)
        }

        /// The instructions at `starts`, a `sethi` into the image completed by
        /// the instruction after it that uses its register.
        func decode(_ bytes: [UInt8], starts: [Int]) -> [Instruction] {
            var code = starts.map { instruction(bytes, at: $0) }
            for index in code.indices where code[index].length == 4 {
                let word = code[index].word
                let first = UInt8(word >> 24)
                guard first == 0x46 || first == 0x47 else { continue }
                let high = Int(word & 0xFFFFF) << 12
                guard high < imageSize else { continue }
                let register = (word >> 20) & 0x1F
                code[index].kind = .page(high: high, mask: 0xFFF0_0000)
                for next in (index + 1)..<min(index + 7, code.count) where code[next].length == 4 {
                    let low = code[next].word
                    let op = UInt8(low >> 24)
                    let base = (low >> 15) & 0x1F, written = (low >> 20) & 0x1F
                    let isLoad = Self.loadScale[op] != nil, isPost = Self.postIncrement.contains(op)
                    if base == register && (isLoad || isPost || op == 0x50 || op == 0x51 || op == 0x58 || op == 0x59) {
                        let immediate = low & 0x7FFF
                        let address: Int
                        if op == 0x58 || op == 0x59 { address = high | Int(immediate) }
                        else if op == 0x50 || op == 0x51 { address = high + Self.signed(immediate, 15) }
                        else if isPost { address = high }
                        else { address = high + Self.signed(immediate, 15) * Self.loadScale[op]! }
                        code[index].kind = .absolute(address: address, mask: 0xFFF0_0000)
                        code[next].kind = .absolute(address: address, mask: 0xFFFF_8000)
                        break
                    }
                    if written == register && !Self.stores.contains(op) { break }
                }
            }
            return code
        }

        /// The two are the same instruction, but for what the shift moves.
        func same(_ a: Instruction, _ b: Instruction, map: ShiftMap) -> Bool {
            guard a.length == b.length else { return false }
            switch (a.kind, b.kind) {
            case let (.relative(x, mask), .relative(y, _)):
                return a.word & mask == b.word & mask && map.maps(x, to: y)
            case let (.absolute(x, mask), .absolute(y, _)):
                // The same value where the shift moves the address is the old
                // place: a change. Below 0x1000 a value is no address.
                return a.word & mask == b.word & mask && (map.maps(x, to: y) || (x == y && x < 0x1000))
            case let (.value(x, mask), .value(y, _)):
                return a.word & mask == b.word & mask && (x == y || map.maps(x, to: y))
            case let (.page(x, mask), .page(y, _)):
                return a.word & mask == b.word & mask
                    && (x == y || map.candidates(x).contains { $0 & ~0xFFF == y })
            default:
                return a.word == b.word
            }
        }

        /// An instruction outside every function, covering `byte`, whose only
        /// difference is a moved target: where it ends, or nil.
        func movedInstruction(covering byte: Int, delta: Int, source: [UInt8], target: [UInt8], map: ShiftMap) -> Int? {
            for start in [byte & ~1, (byte & ~1) - 2] where start >= 0 {
                let a = instruction(source, at: start), b = instruction(target, at: start + delta)
                guard start + a.length > byte else { continue }
                if case .plain = a.kind { continue }
                if same(a, b, map: map) { return start + a.length }
            }
            return nil
        }
    }
}
