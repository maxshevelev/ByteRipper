import Foundation

/// A review carried between two firmwares that are not builds of one another
/// (NM-D562 → NM-D711): no shift map exists, so where each function and datum
/// went is given from outside, as a list of pairs, and the carry places by it.
public struct SiblingPairs: Sendable, Equatable {
    /// How alike the two bodies are, and so how much of the function carries.
    public enum Level: String, Sendable, Equatable, CaseIterable {
        /// The same instructions but for the addresses: everything carries.
        case exact
        /// The same but for code and RAM addresses: everything carries, and
        /// every RAM address the body names must be in `data`.
        case ram
        /// Alike: name, signature and the plate with a line saying to check
        /// it; inner comments only where `instructions` places them.
        case similar
    }

    public struct Function: Sendable, Equatable {
        public let source: Int
        public let target: Int
        public var level: Level
    }

    /// A pair the list gave a level its bodies do not bear out, and why.
    public struct Downgrade: Sendable, Equatable {
        public let source: Int
        public let from: Level
        public let reason: String
    }

    public struct Refused: Error, CustomStringConvertible {
        public let description: String
    }

    public var functions: [Function]
    /// Data, RAM and image alike: source address → target address.
    public var data: [Int: Int]
    /// Per source entry, source instruction → target instruction.
    public var instructions: [Int: [Int: Int]]
    /// What `checked` found: data pairs whose sizes differ.
    public var sizeMismatches: [SizeMismatch] = []
    /// What `checked` left out: instruction pairs not inside their two
    /// functions' bodies.
    public var droppedInstructions: [(entry: Int, source: Int, target: Int)] = []
    /// The instructions each source function holds, by entry: a body need
    /// not be one stretch, and an address between its pieces is not its.
    public var sourceBodies: [Int: Set<Int>] = [:]
    /// Instruction pairs were given but the target's bodies were not known,
    /// so they were not checked against them.
    public var targetBodiesUnchecked = false

    public static func == (a: SiblingPairs, b: SiblingPairs) -> Bool {
        a.functions == b.functions && a.data == b.data && a.instructions == b.instructions && a.identity == b.identity
            && a.dataSizes == b.dataSizes && a.targetDataSizes == b.targetDataSizes && a.sizeMismatches == b.sizeMismatches
            && a.droppedInstructions.map { [$0.entry, $0.source, $0.target] } == b.droppedInstructions.map { [$0.entry, $0.source, $0.target] }
            && a.sourceSpaces == b.sourceSpaces && a.sharedNumbers == b.sharedNumbers && a.sharedBase == b.sharedBase && a.boardRegisters == b.boardRegisters
            && a.sourceBodies == b.sourceBodies && a.targetBodiesUnchecked == b.targetBodiesUnchecked
    }
    /// Addresses the same in both — the chip's registers.
    public var identity: [Range<Int>] = []
    /// The source's own address spaces: its image and its RAM.
    public var sourceSpaces: [Range<Int>] = []
    /// Registers whose meaning is the board's wiring: their name carries,
    /// not their type or comments.
    public var boardRegisters: [Range<Int>] = []
    /// Bare numbers that may name a place of another space than code: on an
    /// 8051 XDATA and code share their numbers (TOOL_CONTRACTS §18 W16). One
    /// in a text stays the source's, unless the text says `CODE` before it.
    public var sharedNumbers: [Range<Int>] = []
    /// Where XDATA's number 0 stands among the module's addresses.
    public var sharedBase = 0
    /// The size of each source datum `data` places, where its type tells
    /// it: a field or an element inside keeps its distance from the start.
    public var dataSizes: [Int: Int] = [:] { didSet { dataStarts = dataSizes.keys.filter { data[$0] != nil }.sorted() } }
    /// The starts of the paired data whose size is known, in order.
    private var dataStarts: [Int] = []
    /// The size of each target datum the target's review types, where its
    /// type tells it: a pair whose two sizes differ places no field.
    public var targetDataSizes: [Int: Int] = [:]

    /// Where a source datum, or a place inside one, is in the target.
    public func dataPlace(_ address: Int) -> Int? {
        if let place = data[address] { return place }
        // The last start before the address: Ghidra's data do not overlap.
        var low = 0, high = dataStarts.count
        while low < high {
            let middle = (low + high) / 2
            if dataStarts[middle] < address { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return nil }
        let start = dataStarts[low - 1]
        guard let size = dataSizes[start], address < start + size, let place = data[start] else { return nil }
        return place + (address - start)
    }

    /// A data pair whose two sizes differ.
    public struct SizeMismatch: Sendable, Equatable {
        public let source: Int
        public let target: Int
        public let sourceSize: Int
        public let targetSize: Int
    }

    /// The list as `ghidra_sibling_transfer` takes it: `functions` rows of
    /// `source_entry`, `target_entry`, `level`; `data` rows of
    /// `source_address`, `target_address`; `instructions` keyed by the
    /// source entry, each a list of `[source, target]` instruction addresses.
    /// A target named twice, or a source given two places, is refused.
    public static func parse(_ object: [String: Any]) throws -> SiblingPairs {
        func hex(_ value: Any?, _ what: String) throws -> Int {
            guard let value = SiblingTransfer.address(value) else { throw Refused(description: "\(what): not an address") }
            return value
        }
        var functions: [Function] = []
        var sources = Set<Int>(), targets: [Int: Int] = [:]
        for (index, row) in (object["functions"] as? [[String: Any]] ?? []).enumerated() {
            let source = try hex(row["source_entry"], "functions[\(index)].source_entry")
            let target = try hex(row["target_entry"], "functions[\(index)].target_entry")
            guard let text = row["level"] as? String, let level = Level(rawValue: text) else {
                throw Refused(description: "functions[\(index)].level: exact, ram or similar")
            }
            guard sources.insert(source).inserted else {
                throw Refused(description: "functions[\(index)]: \(SiblingTransfer.hex(source)) is paired twice")
            }
            if let other = targets[target] {
                throw Refused(description: "functions[\(index)]: \(SiblingTransfer.hex(target)) is the target of "
                              + "\(SiblingTransfer.hex(other)) too")
            }
            targets[target] = source
            functions.append(Function(source: source, target: target, level: level))
        }
        var data: [Int: Int] = [:], dataTargets: [Int: Int] = [:]
        for (index, row) in (object["data"] as? [[String: Any]] ?? []).enumerated() {
            let source = try hex(row["source_address"], "data[\(index)].source_address")
            let target = try hex(row["target_address"], "data[\(index)].target_address")
            if data[source] != nil {
                throw Refused(description: "data[\(index)]: \(SiblingTransfer.hex(source)) is given two places")
            }
            if let other = dataTargets[target] {
                throw Refused(description: "data[\(index)]: \(SiblingTransfer.hex(target)) is the place of "
                              + "\(SiblingTransfer.hex(other)) too")
            }
            data[source] = target
            dataTargets[target] = source
        }
        var instructions: [Int: [Int: Int]] = [:]
        for (key, value) in object["instructions"] as? [String: Any] ?? [:] {
            let entry = try hex(key, "instructions key \(key)")
            guard sources.contains(entry) else {
                throw Refused(description: "instructions: \(key) is no source_entry of `functions`")
            }
            var map: [Int: Int] = [:], placed = Set<Int>()
            for (index, item) in (value as? [Any] ?? []).enumerated() {
                guard let pair = item as? [Any], pair.count == 2 else {
                    throw Refused(description: "instructions[\(key)][\(index)]: [source, target]")
                }
                let from = try hex(pair[0], "instructions[\(key)][\(index)][0]")
                let to = try hex(pair[1], "instructions[\(key)][\(index)][1]")
                guard map[from] == nil, placed.insert(to).inserted else {
                    throw Refused(description: "instructions[\(key)][\(index)]: an instruction is paired twice")
                }
                map[from] = to
            }
            instructions[entry] = map
        }
        return SiblingPairs(functions: functions, data: data, instructions: instructions)
    }

    /// The levels the bodies bear out: an `exact` or `ram` pair whose bodies
    /// differ in length, or whose source names a RAM address `data` does not
    /// map, carries as `similar`.
    /// An `instructions` pair outside its two functions' bodies — the
    /// instructions each holds, which need not lie in one stretch — is left
    /// out and listed; a body not known is not checked.
    public func checked(sourceSizes: [Int: Int], targetSizes: [Int: Int], ramReferences: [Int: [Int]],
                        ram: Range<Int>, sourceBodies: [Int: Set<Int>] = [:],
                        targetBodies: [Int: Set<Int>] = [:]) throws -> (SiblingPairs, [Downgrade]) {
        var out = self
        out.sourceBodies = sourceBodies
        out.targetBodiesUnchecked = !instructions.isEmpty && targetBodies.isEmpty
        var downgrades: [Downgrade] = []
        // A datum whose two sizes differ: its start is placed, what is
        // inside it is not.
        for (source, size) in dataSizes {
            guard let target = data[source], let other = targetDataSizes[target], other != size else { continue }
            out.sizeMismatches.append(SizeMismatch(source: source, target: target, sourceSize: size, targetSize: other))
            out.dataSizes[source] = nil
        }
        out.sizeMismatches.sort { $0.source < $1.source }
        for function in functions {
            for (from, to) in (instructions[function.source] ?? [:]).sorted(by: { $0.key < $1.key }) {
                let inSource = sourceBodies[function.source].map { $0.contains(from) } ?? true
                let inTarget = targetBodies[function.target].map { $0.contains(to) } ?? true
                guard inSource, inTarget else {
                    out.instructions[function.source]?[from] = nil
                    out.droppedInstructions.append((function.source, from, to))
                    continue
                }
            }
        }
        for index in out.functions.indices where out.functions[index].level != .similar {
            let function = out.functions[index]
            var reason: String?
            if let size = sourceSizes[function.source], let other = targetSizes[function.target], size != other {
                reason = "the bodies differ in length: \(SiblingTransfer.hex(size)) and \(SiblingTransfer.hex(other))"
            } else if let unmapped = (ramReferences[function.source] ?? []).first(where: { ram.contains($0) && dataPlace($0) == nil }) {
                reason = "RAM \(SiblingTransfer.hex(unmapped)) has no row in `data`"
            }
            if let reason {
                downgrades.append(Downgrade(source: function.source, from: function.level, reason: reason))
                out.functions[index].level = .similar
            }
        }
        return (out, downgrades)
    }

    /// The pairing the carry places by: a similar pair is a changed function.
    public func result(targetEntries: Set<Int>) -> SiblingMatch.Result {
        let pairs = functions.map { function in
            SiblingMatch.Pair(source: function.source, target: function.target,
                              status: function.level == .similar ? .changed : .identical,
                              existsInTarget: targetEntries.contains(function.target), differences: [])
        }
        return SiblingMatch.Result(pairs: pairs, shifts: [], unsettled: [], targetOnly: [], relocatedData: [],
                                   changedData: [], extent: 0)
    }

    /// A datum's size from its type as Ghidra writes it: a built-in, a
    /// pointer, an array of either, or a type the program defines (`named`).
    public static func size(of type: String, named: [String: Int], pointer: Int = 4) -> Int? {
        var text = type.trimmingCharacters(in: .whitespaces)
        var count = 1
        while text.hasSuffix("]"), let open = text.lastIndex(of: "[") {
            guard let n = Int(text[text.index(after: open)..<text.index(before: text.endIndex)]) else { return nil }
            count *= n
            text = String(text[..<open]).trimmingCharacters(in: .whitespaces)
        }
        if text.hasSuffix("*") { return pointer * count }
        let builtIn: [String: Int] = [
            "byte": 1, "char": 1, "uchar": 1, "bool": 1, "sbyte": 1, "undefined": 1, "undefined1": 1,
            "word": 2, "short": 2, "ushort": 2, "undefined2": 2, "wchar_t": 2, "wchar16": 2,
            "dword": 4, "int": 4, "uint": 4, "long": 4, "ulong": 4, "float": 4, "undefined4": 4, "pointer": pointer,
            "qword": 8, "longlong": 8, "ulonglong": 8, "double": 8, "undefined8": 8,
            "UINT8": 1, "INT8": 1, "BOOLEAN": 1, "CHAR8": 1, "UINT16": 2, "INT16": 2, "CHAR16": 2,
            "UINT32": 4, "INT32": 4, "UINT64": 8, "INT64": 8]
        guard let one = builtIn[text] ?? named[text] else { return nil }
        return one * count
    }

    /// Every source address the list places, entries and instructions included.
    var points: [Int: Int] {
        var out: [Int: Int] = [:]
        for function in functions { out[function.source] = function.target }
        for (_, map) in instructions { out.merge(map) { a, _ in a } }
        return out
    }
}
