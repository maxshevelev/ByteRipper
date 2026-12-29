import Foundation

/// The functions and data of two firmwares for one chip that are not builds
/// of one another (NM-D562 → NM-D711): different compilers and settings, so
/// almost no body hashes alike, and where each function went is found from
/// what it does — the registers and RAM it touches, its constants, its place
/// among calls and pointer tables.
///
/// Deterministic, and reads no name: a name is the review's, and the review
/// is what the result is for. The result is a pair list in the form
/// `ghidra_sibling_transfer` takes, each pair with its score and evidence.
public enum SimilarMatch {
    /// One instruction as the artifact or the owner lists it.
    public struct Instruction: Sendable, Equatable {
        public let address: Int
        public let text: String
        /// Where it refers, and how: Ghidra's reference type
        /// (`READ`, `WRITE`, `DATA`, `PARAM`, `UNCONDITIONAL_CALL`, …).
        public let references: [Reference]

        public init(address: Int, text: String, references: [Reference]) {
            self.address = address
            self.text = text
            self.references = references
        }
    }

    public struct Reference: Sendable, Equatable {
        public let to: Int
        public let type: String

        public init(to: Int, type: String) {
            self.to = to
            self.type = type
        }
    }

    public struct Function: Sendable, Equatable {
        public let entry: Int
        public let instructions: [Instruction]

        public init(entry: Int, instructions: [Instruction]) {
            self.entry = entry
            self.instructions = instructions
        }
    }

    /// One firmware: its functions, and its image's bytes up to `extent`,
    /// where the flash data no instruction holds begins.
    public struct Side: Sendable {
        public let functions: [Function]
        public let image: [UInt8]
        public let extent: Int

        public init(functions: [Function], image: [UInt8], extent: Int) {
            self.functions = functions
            self.image = image
            self.extent = min(extent, image.count)
        }
    }

    /// The chip's spaces: its RAM, and its registers, which are the same
    /// place in both firmwares.
    public struct Spaces: Sendable {
        public let ram: Range<Int>
        /// The target's RAM, where its image puts it elsewhere.
        public let targetRAM: Range<Int>
        public let registers: Range<Int>

        public init(ram: Range<Int>, targetRAM: Range<Int>? = nil, registers: Range<Int>) {
            self.ram = ram
            self.targetRAM = targetRAM ?? ram
            self.registers = registers
        }
    }

    public struct Options: Sendable {
        /// Pairs a reviewer confirmed: fixed before anything is matched.
        public var confirmed: [(source: Int, target: Int)] = []
        /// Pairs a reviewer rejected: never proposed.
        public var rejected: Set<[Int]> = []

        public init(confirmed: [(source: Int, target: Int)] = [], rejected: Set<[Int]> = []) {
            self.confirmed = confirmed
            self.rejected = rejected
        }
    }

    /// How a pair was found.
    public enum FoundBy: String, Sendable, CaseIterable {
        /// A reviewer's confirmed pair.
        case confirmed
        /// The same instructions but for the addresses, and no other body so.
        case sameInstructions = "same_instructions"
        /// Operand features, the best both ways and clear of the next.
        case features
        /// The call at the same place in a paired caller.
        case callee
        /// The one caller left of a paired callee on each side.
        case caller
        /// The same slot of a paired table of function pointers.
        case table
        /// The table rows it points at: what tells twin bodies apart.
        case tableRows = "table_rows"
    }

    public struct Pair: Sendable, Equatable {
        public let source: Int
        public let target: Int
        public var level: SiblingPairs.Level
        public let score: Double
        public let foundBy: FoundBy
        /// Each feature's likeness, 0…1: `registers`, `constants`, `ram`,
        /// `calls`, `shape`.
        public let evidence: [String: Double]
    }

    public struct DataPair: Sendable, Equatable {
        public let source: Int
        public let target: Int
        /// The paired functions that refer to the two in one role; 0 for a
        /// datum placed between two neighbours that moved alike.
        public let votes: Int
    }

    /// A confirmed pair that could not be taken, and why.
    public struct Ignored: Sendable, Equatable {
        public let source: Int
        public let target: Int
        public let reason: String
    }

    public struct Result: Sendable {
        public var functions: [Pair]
        public var confirmedIgnored: [Ignored]
        public var data: [DataPair]
        public var sourceUnpaired: [Int]
        public var targetUnpaired: [Int]

        /// The pair list `ghidra_sibling_transfer` takes, with the score and
        /// evidence beside each row.
        public var pairsObject: [String: Any] {
            let hex: (Int) -> String = { SiblingTransfer.hex($0) }
            return [
                "functions": functions.map { pair -> [String: Any] in
                    ["source_entry": hex(pair.source), "target_entry": hex(pair.target), "level": pair.level.rawValue,
                     "score": SimilarMatch.rounded(pair.score, 3), "found_by": pair.foundBy.rawValue,
                     "evidence": pair.evidence]
                },
                "data": data.map { ["source_address": hex($0.source), "target_address": hex($0.target), "votes": $0.votes] }
            ]
        }
    }

    public static func match(source: Side, target: Side, spaces: Spaces, options: Options = Options()) -> Result {
        Matcher(source: source, target: target, spaces: spaces, options: options).run()
    }

    public static func rounded(_ value: Double, _ places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (value * scale).rounded(.toNearestOrEven) / scale
    }
}

// MARK: - A body's features

extension SimilarMatch {
    struct Key: Hashable {
        let address: Int
        let type: String
    }

    struct Body {
        let entry: Int
        let count: Int
        let instructions: [Instruction]
        /// Callees, in the order of the calls.
        let calls: [Int]
        var callers: [Int] = []
        /// Registers by access; how an address is formed is the compiler's.
        let registers: [Key: Int]
        let ram: [Key: Int]
        /// Immediates that are no address and not trivially small.
        let constants: [Int: Int]
        /// The operations, their encodings' widths left out.
        let shape: [String: Int]
        /// Image data it refers to.
        let imageReferences: Set<Int>
        /// The instructions with the addresses masked.
        let tokens: [String]
    }

    static let dataTypes: Set<String> = ["READ", "WRITE", "DATA", "PARAM"]
    static let formsAddress: Set<String> = ["ori", "addi", "addi333", "addi45"]

    static func bodies(_ functions: [Function], ram space: Range<Int>, spaces: Spaces) -> [Int: Body] {
        let entries = Set(functions.map(\.entry))
        var out: [Int: Body] = [:]
        for function in functions {
            let instructions = function.instructions
            var calls: [Int] = [], registers: [Key: Int] = [:], ram: [Key: Int] = [:]
            var constants: [Int: Int] = [:], shape: [String: Int] = [:], images = Set<Int>(), tokens: [String] = []
            for (index, instruction) in instructions.enumerated() {
                let mnemonic = mnemonicOf(instruction.text)
                shape[String(mnemonic.reversed().drop { $0.isNumber }.reversed()), default: 0] += 1
                for reference in instruction.references {
                    let to = reference.to, type = reference.type
                    if type.hasSuffix("CALL") && entries.contains(to) {
                        calls.append(to)
                    } else if to >= spaces.registers.lowerBound {
                        if type != "DATA" { registers[Key(address: to, type: type), default: 0] += 1 }
                    } else if space.contains(to) {
                        if type == "READ" || type == "WRITE" { ram[Key(address: to, type: type), default: 0] += 1 }
                    } else if dataTypes.contains(type) && !entries.contains(to) {
                        images.insert(to)
                    }
                }
                let forms = mnemonic == "sethi" || index + 1 < instructions.count
                    && !instructions[index + 1].references.isEmpty && formsAddress.contains(mnemonic)
                if instruction.references.isEmpty, let space = instruction.text.firstIndex(of: " "), !forms {
                    for number in numbers(in: instruction.text[instruction.text.index(after: space)...])
                    where abs(number.value) > 8 && number.value != 0xFF && number.value != 0xFFFF {
                        constants[number.value, default: 0] += 1
                    }
                }
                tokens.append(instruction.references.isEmpty ? instruction.text : masked(instruction.text))
            }
            out[function.entry] = Body(entry: function.entry, count: instructions.count, instructions: instructions,
                                       calls: calls, registers: registers, ram: ram, constants: constants, shape: shape,
                                       imageReferences: images, tokens: tokens)
        }
        for body in out.values {
            for callee in body.calls { out[callee]?.callers.append(body.entry) }
        }
        return out
    }

    static func mnemonicOf(_ text: String) -> String {
        String(text.prefix { $0 != " " })
    }

    struct Number {
        let range: Range<String.Index>
        let value: Int
    }

    static func isWordCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "_")
    }

    /// The numbers an operand list holds, a leading minus with them, as
    /// `(?<![A-Za-z0-9_$.])(-?)(0x[0-9A-Fa-f]+|[0-9]+)(?![A-Za-z0-9_])` finds them.
    static func numbers<S: StringProtocol>(in text: S) -> [Number] where S.Index == String.Index {
        var out: [Number] = []
        var index = text.startIndex
        func before(_ at: String.Index) -> Character? { at > text.startIndex ? text[text.index(before: at)] : nil }
        while index < text.endIndex {
            var start = index
            var negative = false
            if text[index] == "-" {
                negative = true
                start = text.index(after: index)
                guard start < text.endIndex, text[start].isNumber else { index = text.index(after: index); continue }
            } else if !text[index].isNumber {
                index = text.index(after: index); continue
            }
            var first = negative ? index : start
            if negative, let previous = before(first), isWordCharacter(previous) || previous == "$" || previous == "." {
                // `x-5`: the minus belongs to no number; the digits stand alone.
                negative = false
                first = start
            }
            if let previous = before(first), isWordCharacter(previous) || previous == "$" || previous == "." {
                // Inside a word: skip the rest of it.
                index = text.index(after: start)
                while index < text.endIndex, isWordCharacter(text[index]) { index = text.index(after: index) }
                continue
            }
            var end = start
            var value: Int?
            let rest = text[start...]
            if rest.hasPrefix("0x"), let digitsStart = text.index(start, offsetBy: 2, limitedBy: text.endIndex) {
                var cursor = digitsStart
                while cursor < text.endIndex, text[cursor].isHexDigit { cursor = text.index(after: cursor) }
                if cursor > digitsStart { end = cursor; value = Int(text[digitsStart..<cursor], radix: 16) }
            }
            if value == nil {
                var cursor = start
                while cursor < text.endIndex, text[cursor].isASCII, text[cursor].isNumber { cursor = text.index(after: cursor) }
                end = cursor
                value = Int(text[start..<cursor])
            }
            if end < text.endIndex, isWordCharacter(text[end]) {
                // A number running into a word is no number (`0x1fg`, `12a`):
                // try again from the next character, as the regex does.
                index = text.index(after: first)
                continue
            }
            if let value { out.append(Number(range: first..<end, value: negative ? -value : value)) }
            index = end
        }
        return out
    }

    /// The text with every number in it replaced by `A`.
    static func masked(_ text: String) -> String {
        var out = text
        for number in numbers(in: text).reversed() { out.replaceSubrange(number.range, with: "A") }
        return out
    }
}

// MARK: - Likeness

extension SimilarMatch {
    static func weightedJaccard<K: Hashable>(_ x: [K: Int], _ y: [K: Int]) -> Double? {
        var both = 0, either = 0
        for (key, a) in x {
            let b = y[key] ?? 0
            both += min(a, b)
            either += max(a, b)
        }
        for (key, b) in y where x[key] == nil { either += b }
        return either > 0 ? Double(both) / Double(either) : nil
    }

    static func cosine(_ x: [String: Int], _ y: [String: Int]) -> Double {
        var dot = 0.0
        for (key, a) in x { dot += Double(a * (y[key] ?? 0)) }
        let nx = sqrt(x.values.reduce(0.0) { $0 + Double($1 * $1) })
        let ny = sqrt(y.values.reduce(0.0) { $0 + Double($1 * $1) })
        return nx > 0 && ny > 0 ? dot / (nx * ny) : 0
    }

    /// How alike two bodies are, 0…1, and what says so.
    static func score(_ a: Body, _ b: Body) -> (Double, [String: Double]) {
        guard a.count >= 4, b.count >= 4 else { return (0, [:]) }
        let ratio = Double(min(a.count, b.count)) / Double(max(a.count, b.count))
        guard ratio >= 0.5 else { return (0, [:]) }
        var parts: [(Double, Double)] = []
        var evidence: [String: Double] = [:]
        if let r = weightedJaccard(a.registers, b.registers) { parts.append((3, r)); evidence["registers"] = rounded(r, 2) }
        if let c = weightedJaccard(a.constants, b.constants) { parts.append((2, c)); evidence["constants"] = rounded(c, 2) }
        if let m = weightedJaccard(a.ram, b.ram) { parts.append((1.5, m)); evidence["ram"] = rounded(m, 2) }
        let calls = 1 - Double(abs(a.calls.count - b.calls.count)) / Double(max(1, a.calls.count, b.calls.count))
        parts.append((1, calls)); evidence["calls"] = rounded(calls, 2)
        let shape = cosine(a.shape, b.shape)
        parts.append((1, shape)); evidence["shape"] = rounded(shape, 2)
        parts.append((0.5, ratio))
        let weight = parts.reduce(0) { $0 + $1.0 }
        var s = parts.reduce(0) { $0 + $1.0 * $1.1 } / weight
        // Shape alone is no identity: at least one kind of operand feature.
        let kinds = ["registers", "constants", "ram"].filter { (evidence[$0] ?? 0) >= 0.5 }.count
        if kinds == 0 { s *= 0.6 }
        return (s, evidence)
    }
}

// MARK: - Pointer tables

extension SimilarMatch {
    struct Table {
        let start: Int
        let stride: Int
        let entries: [Int]
    }

    /// Runs of three or more slots, one stride apart, each holding a
    /// function's entry.
    static func tables(_ image: [UInt8], extent: Int, entries: Set<Int>) -> [Table] {
        var words: [Int: Int] = [:]
        var offset = 0
        while offset + 4 <= extent {
            let word = Int(image[offset]) | Int(image[offset + 1]) << 8 | Int(image[offset + 2]) << 16 | Int(image[offset + 3]) << 24
            if word != 0 && entries.contains(word) { words[offset] = word }
            offset += 2
        }
        let starts = words.keys.sorted()
        var out: [Table] = [], used = Set<Int>()
        for stride in [4, 8, 12, 16] {
            for start in starts where words[start - stride] == nil {
                var run = [start]
                while words[run[run.count - 1] + stride] != nil { run.append(run[run.count - 1] + stride) }
                if run.count >= 3 && !run.contains(where: used.contains) {
                    out.append(Table(start: start, stride: stride, entries: run.map { words[$0]! }))
                    used.formUnion(run)
                }
            }
        }
        return records(out)
    }

    /// Short runs of one length set one distance apart are the rows of one
    /// table of records: joined in row order.
    static func records(_ runs: [Table]) -> [Table] {
        let runs = runs.sorted { ($0.start, $0.stride) < ($1.start, $1.stride) }
        var out: [Table] = [], i = 0
        while i < runs.count {
            let first = runs[i]
            var j = i + 1, gap = 0
            if j < runs.count && runs[j].stride == first.stride && runs[j].entries.count == first.entries.count {
                gap = runs[j].start - first.start
                while j < runs.count && runs[j].stride == first.stride && runs[j].entries.count == first.entries.count
                        && runs[j].start - runs[j - 1].start == gap { j += 1 }
            }
            if j - i >= 3 {
                out.append(Table(start: first.start, stride: gap, entries: runs[i..<j].flatMap(\.entries)))
            } else {
                out.append(contentsOf: runs[i..<j])
            }
            i = j
        }
        return out
    }
}

// MARK: - The matcher

extension SimilarMatch {
    /// A slot of a sequence of entries: the partner of a paired one, or the
    /// unpaired one itself, which matches nothing on the other side.
    enum Slot: Hashable {
        case paired(Int)
        case open(Int)
    }

    final class Matcher {
        let a: [Int: Body]
        let b: [Int: Body]
        let aOrder: [Int]
        let bOrder: [Int]
        let source: Side
        let target: Side
        let spaces: Spaces
        let options: Options
        var pairs: [Int: Int] = [:]
        var paired: [Int: Int] = [:]   // target → source
        var found: [Int: FoundBy] = [:]
        var ignored: [Ignored] = []
        var scores: [Int: (Double, [String: Double])] = [:]
        let threshold = 0.62, margin = 0.08, propagation = 0.45, twinMargin = 0.02

        init(source: Side, target: Side, spaces: Spaces, options: Options) {
            self.source = source
            self.target = target
            self.spaces = spaces
            self.options = options
            a = SimilarMatch.bodies(source.functions, ram: spaces.ram, spaces: spaces)
            b = SimilarMatch.bodies(target.functions, ram: spaces.targetRAM, spaces: spaces)
            aOrder = a.keys.sorted()
            bOrder = b.keys.sorted()
        }

        func score(_ x: Int, _ y: Int) -> (Double, [String: Double]) {
            let key = x << 32 | y
            if let known = scores[key] { return known }
            guard let p = a[x], let q = b[y] else { return (0, [:]) }
            let value = SimilarMatch.score(p, q)
            scores[key] = value
            return value
        }

        func allowed(_ x: Int, _ y: Int) -> Bool {
            pairs[x] == nil && paired[y] == nil && !options.rejected.contains([x, y])
        }

        func pair(_ x: Int, _ y: Int, _ how: FoundBy) {
            pairs[x] = y
            paired[y] = x
            found[x] = how
        }

        func run() -> Result {
            for anchor in options.confirmed {
                let reason: String? = a[anchor.source] == nil ? "the source has no function there"
                    : b[anchor.target] == nil ? "the target has no function there"
                    : pairs[anchor.source] != nil ? "the source is confirmed with another target"
                    : paired[anchor.target] != nil ? "the target is confirmed with another source" : nil
                if let reason {
                    ignored.append(Ignored(source: anchor.source, target: anchor.target, reason: reason))
                } else {
                    pair(anchor.source, anchor.target, .confirmed)
                }
            }
            sameInstructions()
            features()
            propagate()
            while shortTemplates() { propagate() }
            let data = dataMap()
            return result(data: data)
        }

        /// Shorter than this, a body's instructions with the addresses
        /// masked are a template — store a byte, call — unless it holds a
        /// constant or a register of its own.
        static let short = 8

        static func template(_ body: Body) -> Bool {
            body.count < short && body.constants.isEmpty && body.registers.isEmpty
        }

        /// The same instructions but for the addresses, and no other body so
        /// on either side; a template waits for `shortTemplates`.
        func sameInstructions() {
            var x: [[String]: [Int]] = [:], y: [[String]: [Int]] = [:]
            for entry in aOrder where a[entry]!.count >= 4 && !Self.template(a[entry]!) && pairs[entry] == nil {
                x[a[entry]!.tokens, default: []].append(entry)
            }
            for entry in bOrder where b[entry]!.count >= 4 && !Self.template(b[entry]!) && paired[entry] == nil {
                y[b[entry]!.tokens, default: []].append(entry)
            }
            for (tokens, sources) in x where sources.count == 1 {
                guard let targets = y[tokens], targets.count == 1, allowed(sources[0], targets[0]) else { continue }
                pair(sources[0], targets[0], .sameInstructions)
            }
        }

        /// Templates with the same instructions pair where every call goes to
        /// a pair already made, and only one target fits so.
        func shortTemplates() -> Bool {
            var x: [[String]: [Int]] = [:], y: [[String]: [Int]] = [:]
            for entry in aOrder where a[entry]!.count >= 4 && Self.template(a[entry]!) && pairs[entry] == nil {
                x[a[entry]!.tokens, default: []].append(entry)
            }
            for entry in bOrder where b[entry]!.count >= 4 && Self.template(b[entry]!) && paired[entry] == nil {
                y[b[entry]!.tokens, default: []].append(entry)
            }
            var made = false
            for (tokens, sources) in x.sorted(by: { $0.value.lexicographicallyPrecedes($1.value) }) {
                let targets = y[tokens] ?? []
                for source in sources {
                    let calls = a[source]!.calls
                    let fits = targets.filter { target in
                        allowed(source, target) && !calls.isEmpty && b[target]!.calls.count == calls.count
                            && zip(calls, b[target]!.calls).allSatisfy { pairs[$0] == $1 }
                    }
                    if fits.count == 1 {
                        pair(source, fits[0], .sameInstructions)
                        made = true
                    }
                }
            }
            return made
        }

        /// Every free source body against every free target body: the best
        /// both ways, clear of the next — by a margin, or by far.
        func features() {
            var best: [Int: [(Double, Int)]] = [:]
            // Each target's column over every free source, not only those
            // that rank it among their best: a rival is a rival.
            var reverse: [Int: [(Double, Int)]] = [:]
            for x in aOrder where pairs[x] == nil {
                var candidates: [(Double, Int)] = []
                for y in bOrder where paired[y] == nil && !options.rejected.contains([x, y]) {
                    let s = score(x, y).0
                    if s > 0.3 {
                        candidates.append((s, y))
                        reverse[y, default: []].append((s, x))
                    }
                }
                candidates.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
                best[x] = Array(candidates.prefix(5))
            }
            for y in reverse.keys { reverse[y]!.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 } }
            var accepted: [(Int, Int)] = []
            for x in best.keys.sorted() {
                guard let first = best[x]?.first else { continue }
                let (s, y) = first
                let second = best[x]!.count > 1 ? best[x]![1].0 : 0
                let back = reverse[y]!
                let reverseSecond = back.count > 1 ? back[1].0 : 0
                let clear = s >= threshold && s - second >= margin && s - reverseSecond >= margin
                let apart = s >= 0.45 && second <= 0.6 * s && reverseSecond <= 0.6 * s
                if (clear || apart) && back[0].1 == x { accepted.append((x, y)) }
            }
            for (x, y) in accepted where allowed(x, y) { pair(x, y, .features) }
        }

        /// The free bodies of each side as alike to the pair as its own two
        /// are, or clearly more alike.
        func family(_ x: Int, _ y: Int) -> (Int, Int) {
            let s = score(x, y).0
            let countX = a[x]!.count, countY = b[y]!.count
            var sources = 0, targets = 0
            for o in aOrder where pairs[o] == nil {
                let t = score(o, y).0
                if t > s + twinMargin || abs(a[o]!.count - countX) <= 2 && t >= s - twinMargin { sources += 1 }
            }
            for o in bOrder where paired[o] == nil {
                let t = score(x, o).0
                if t > s + twinMargin || abs(b[o]!.count - countY) <= 2 && t >= s - twinMargin { targets += 1 }
            }
            return (sources, targets)
        }

        func unique(_ x: Int, _ y: Int) -> Bool {
            family(x, y) == (1, 1)
        }

        /// A body with twins is told apart by its call site only when both
        /// sides hold as many twins and each of the two has that one caller.
        func placedByCall(_ x: Int, _ y: Int) -> Bool {
            let (sources, targets) = family(x, y)
            if sources == 1 && targets == 1 { return true }
            return sources == targets && Set(a[x]!.callers).count == 1 && Set(b[y]!.callers).count == 1
        }

        /// Two sequences of entries matched in order: entries already paired
        /// are fixed points; a stretch between two of them pairs slot by slot
        /// when both sides hold as many there, and otherwise only the slots
        /// next to a fixed point (`edge`), which the bodies must bear out.
        func aligned(_ x: [Int], _ y: [Int]) -> [(Int, Int, Bool)] {
            let mapped = x.map { pairs[$0].map(Slot.paired) ?? .open($0) }
            let codes = SequenceMatch(mapped, y.map(Slot.paired)).opcodes
            var out: [(Int, Int, Bool)] = []
            for (k, code) in codes.enumerated() where code.tag == .replace {
                if code.a.count == code.b.count {
                    out += zip(x[code.a], y[code.b]).map { ($0, $1, false) }
                    continue
                }
                if k > 0 && codes[k - 1].tag == .equal { out.append((x[code.a.lowerBound], y[code.b.lowerBound], true)) }
                if k + 1 < codes.count && codes[k + 1].tag == .equal {
                    out.append((x[code.a.upperBound - 1], y[code.b.upperBound - 1], true))
                }
            }
            return out
        }

        func propagate() {
            let sourceTables = SimilarMatch.tables(source.image, extent: source.extent, entries: Set(aOrder))
            let targetTables = SimilarMatch.tables(target.image, extent: target.extent, entries: Set(bOrder))
            var changed = true
            while changed {
                changed = false
                // Tables of function pointers: a table pairs with the one that
                // holds the most of its paired entries in the same places.
                var rows: [Int: (Int, Int)] = [:]
                for table in sourceTables {
                    var best: (hits: Int, table: Table)?
                    let mapped = table.entries.map { pairs[$0].map(Slot.paired) ?? .open($0) }
                    for other in targetTables {
                        let hits = SequenceMatch(mapped, other.entries.map(Slot.paired)).matchingBlocks.reduce(0) { $0 + $1.size }
                        if hits > 0 && hits > (best?.hits ?? 0) { best = (hits, other) }
                    }
                    guard let best, best.hits * 2 >= table.entries.filter({ pairs[$0] != nil }).count else { continue }
                    if best.table.stride == table.stride {
                        for block in SequenceMatch(mapped, best.table.entries.map(Slot.paired)).matchingBlocks {
                            for k in 0..<block.size {
                                rows[table.start + (block.a + k) * table.stride] =
                                    (best.table.start + (block.b + k) * table.stride, table.stride)
                            }
                        }
                    }
                    for (x, y, edge) in aligned(table.entries, best.table.entries) {
                        guard allowed(x, y), a[x] != nil, b[y] != nil else { continue }
                        if edge && (score(x, y).0 < propagation || !unique(x, y)) { continue }
                        if !placedByCall(x, y) && score(x, y).0 < propagation { continue }
                        pair(x, y, .table)
                        changed = true
                    }
                }
                // Calls at the same places in a paired caller.
                for x in pairs.keys.sorted() {
                    let y = pairs[x]!
                    for (callee, other, edge) in aligned(a[x]!.calls, b[y]!.calls) {
                        guard allowed(callee, other) else { continue }
                        if edge && (score(callee, other).0 < propagation || !unique(callee, other)) { continue }
                        guard placedByCall(callee, other) else { continue }
                        if a[callee]!.count <= 3 && b[other]!.count <= 3 || score(callee, other).0 >= propagation {
                            pair(callee, other, .callee)
                            changed = true
                        }
                    }
                }
                // Twins told apart by the table rows they point at.
                let strides = Set(rows.values.map(\.1)).sorted()
                func place(_ address: Int) -> Int? {
                    // Flash data past both images' bytes is one place on one chip.
                    if address >= source.extent && address >= target.extent { return address }
                    for d in stride(from: 0, to: 32, by: 2) {
                        if let row = rows[address - d], d < row.1 { return row.0 + d }
                    }
                    // The row just before a paired one: a run's base, which
                    // the code indexes from 1.
                    for d in stride(from: 0, to: 32, by: 2) {
                        for size in strides where d < size {
                            if let row = rows[address - d + size], row.1 == size { return row.0 - size + d }
                        }
                    }
                    return nil
                }
                for x in aOrder where pairs[x] == nil && !a[x]!.imageReferences.isEmpty {
                    let want = a[x]!.imageReferences.map(place)
                    guard !want.contains(where: { $0 == nil }) else { continue }
                    let places = Set(want.compactMap { $0 })
                    let hits = bOrder.filter {
                        allowed(x, $0) && b[$0]!.imageReferences == places && score(x, $0).0 >= propagation
                    }
                    if hits.count == 1 {
                        pair(x, hits[0], .tableRows)
                        changed = true
                    }
                }
                // The one caller left on each side of a paired callee.
                for x in pairs.keys.sorted() {
                    let y = pairs[x]!
                    let sources = Set(a[x]!.callers.filter { pairs[$0] == nil }).sorted()
                    let targets = Set(b[y]!.callers.filter { paired[$0] == nil }).sorted()
                    guard sources.count == 1, targets.count == 1, allowed(sources[0], targets[0]) else { continue }
                    if score(sources[0], targets[0]).0 >= propagation && placedByCall(sources[0], targets[0]) {
                        pair(sources[0], targets[0], .caller)
                        changed = true
                    }
                }
            }
        }

        func result(data: [Int: (Int, Int)]) -> Result {
            var functions: [Pair] = []
            for x in pairs.keys.sorted() {
                let y = pairs[x]!
                let how = found[x]!
                let (s, evidence) = score(x, y)
                // However a pair was found — a reviewer's confirmation too —
                // the same instructions earn their level and a full score.
                let same = a[x]!.tokens == b[y]!.tokens
                // A template's instructions alike say little: placed by a call
                // or a table, it keeps its score and stays among the weakest.
                let full = same && (how == .confirmed || how == .sameInstructions || !Self.template(a[x]!))
                functions.append(Pair(source: x, target: y, level: level(x, y, same: same, data: data),
                                      score: full ? 1 : s, foundBy: how, evidence: evidence))
            }
            return Result(functions: functions, confirmedIgnored: ignored,
                          data: data.keys.sorted().map { DataPair(source: $0, target: data[$0]!.0, votes: data[$0]!.1) },
                          sourceUnpaired: aOrder.filter { pairs[$0] == nil },
                          targetUnpaired: bOrder.filter { paired[$0] == nil })
        }

        /// `exact`: the same instructions, RAM addresses too; `ram`: the same
        /// but for RAM, every RAM address mapped by the data; else `similar`.
        func level(_ x: Int, _ y: Int, same: Bool, data: [Int: (Int, Int)]) -> SiblingPairs.Level {
            guard same else { return .similar }
            var moved = false
            for (p, q) in zip(a[x]!.instructions, b[y]!.instructions) {
                guard p.references.count == q.references.count else { return .similar }
                for (r, s) in zip(p.references, q.references) where spaces.ram.contains(r.to) || spaces.targetRAM.contains(s.to) {
                    if r.to == s.to { continue }
                    guard data[r.to]?.0 == s.to else { return .similar }
                    moved = true
                }
            }
            return moved ? .ram : .exact
        }
    }
}
