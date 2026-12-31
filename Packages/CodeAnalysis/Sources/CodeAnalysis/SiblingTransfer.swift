import Foundation

/// A review carried from one build of a firmware to another: the writes that
/// put the source's published review into the target's program at the places
/// `SiblingMatch` paired, as the owner's own write calls take them.
///
/// Nothing the target already has is overwritten. An item is written when the
/// target lacks it, or — on a later run — still holds what the previous run
/// carried; one the target holds otherwise is a conflict, listed and left. A
/// later run carries only what the source changed since the revision the
/// previous run carried from.
///
/// A function that changed gets its name, its signature and a plate saying it
/// changed; nothing inside it is placed, since an offset in it no longer says
/// where. A comment whose text names an address the shift moved is carried as
/// it is, and listed.
public enum SiblingTransfer {
    /// One write of the owner: its path under `/v1/`, its body, and what and
    /// where it writes, for the answer.
    public struct Write: @unchecked Sendable {
        public let path: String
        public let body: [String: Any]
        public let what: String
        public let place: String
    }

    public struct Conflict: Encodable, Equatable, Sendable {
        public let what: String
        public let place: String
        public let source: String
        public let target: String
    }

    /// A type a review gave: not Ghidra's `undefined4` or `undefined1[128]`,
    /// which says only that nobody has, and which no decompiler takes back as a variable's type.
    static func reviewType(_ type: Any?) -> String? {
        guard let type = type as? String,
              type.range(of: "^undefined[0-9]*( ?\\[[0-9]+\\])*$", options: .regularExpression) == nil else { return nil }
        return type
    }

    /// How a function lists a temporary nobody has named: Ghidra works out the
    /// hash that is its storage only as it is named. nil for any other storage.
    static func unnamedTemporary(_ storage: String) -> String? {
        guard storage.hasPrefix("HASH:"), let size = storage.split(separator: ":").last else { return nil }
        return "HASH:00000000:\(size)"
    }

    /// The local the target's review named where a temporary of the source is
    /// first used: the same value under another hash, or in a register. Only
    /// a temporary is looked for so; every other storage says which it is. One
    /// that another local of the source (`taken`, their storages at that use)
    /// is the match of is not this one's; a temporary comes before a register.
    static func namedAtUse(_ locals: Any?, storage: String, firstUse: Int?, taken: Set<String>) -> [String: Any]? {
        guard let firstUse, unnamedTemporary(storage) != nil else { return nil }
        func size(_ storage: String?) -> Substring? { storage?.split(separator: ":").last }
        let there = (locals as? [[String: Any]] ?? []).filter {
            guard let slot = $0["storage"] as? String, !taken.contains(slot) else { return false }
            return address($0["first_use"]) == firstUse && size(slot) == size(storage)
        }
        return there.first { ($0["storage"] as? String)?.hasPrefix("HASH:") == true } ?? there.first
    }

    /// What a source item could not be placed by: it is in a changed
    /// function, in a stretch where the shift is unsettled, or in a function
    /// the target does not hold.
    public struct Unplaced: Encodable, Equatable, Sendable {
        public let what: String
        public let source: String
        /// `changed`: left behind on purpose, in a function that changed;
        /// `no_place`: no single place in the target; `board_type`: between
        /// boards, its type is the source board's own; `board_wiring`: the
        /// type or comment of a register that carries the board's nets
        /// (`source` is then the place here); `names_only`: a similar pair
        /// carried by its names alone leaves it; `storage_differs`: a local
        /// of a similar pair the target holds in no single place of that
        /// storage; `not_taken`: a local the target's owner refused, its
        /// function holding none there (`detail` is its answer);
        /// `ambiguous_local`: two of a similar pair's locals claim one local
        /// of the target; `locals_unread`: the target's locals could not be
        /// read.
        public var reason: String = "no_place"
        public var detail: String?
        /// The refusal's name, of a `not_taken`.
        public var code: String?

        public init(what: String, source: String, reason: String = "no_place", detail: String? = nil, code: String? = nil) {
            self.what = what
            self.source = source
            self.reason = reason
            self.detail = detail
            self.code = code
        }
    }

    public struct Plan: @unchecked Sendable {
        public var writes: [Write] = []
        public var conflicts: [Conflict] = []
        /// Items the target already holds as the source has them.
        public var alreadyThere = 0
        /// Items the source has not changed since the previous run.
        public var unchangedSincePrevious = 0
        public var unplaced: [Unplaced] = []
        /// The target entries of the functions the target's analysis lacked.
        public var created: [Int] = []
        /// The target entries of the functions that changed.
        public var changed: [Int] = []
        /// The source entries of the functions not found in the target.
        public var unpaired: [Int] = []
        /// The target places of the comments carried — by this run or one
        /// before — whose text names an address the shift moved.
        public var addressComments: [String] = []
        /// The comments carried with addresses written as their places here:
        /// the place and each change, `0x1800 → 0x1808`.
        public var placedAddresses: [(place: String, changes: [String])] = []
        /// Between firmwares: numbers of a text left as the source has them,
        /// for they may name a place of another space (`sharedNumbers`): the
        /// place, and each number the code's pairs would have changed.
        public var numbersLeft: [(place: String, numbers: [String])] = []
        /// Between firmwares: what the source's review has and no pair list carries.
        public var notCarried: [String] = []
        /// Between firmwares: the source's items the pairs do not reach.
        public var outsidePairs = 0
        /// Functions whose name was a conflict: their signature carried
        /// with the target's own name.
        public var namesKeptInSignatures: [String] = []
        /// Between firmwares: the code a carried row lists (a writer, a
        /// caller) that has no place here, left out of the row.
        public var droppedListItems = 0

        public init() {}
    }

    /// A type as the source's program holds it.
    public struct TypeFacts: Sendable, Equatable {
        /// The width of an enum, or nil for any other type.
        public var enumSize: Int?
        public var description: String?
        /// The C of a type the review did not define but its types name,
        /// with the target's C of it, nil when the target has none.
        public var c: String?
        public var targetC: String?
        public init(enumSize: Int? = nil, description: String? = nil, c: String? = nil, targetC: String? = nil) {
            self.enumSize = enumSize
            self.description = description
            self.c = c
            self.targetC = targetC
        }
    }

    /// A library type the source's program holds (TOOL_CONTRACTS §16.1): it
    /// is on no review's own list, so its C comes from the program.
    public struct HeldFacts: Sendable, Equatable {
        /// Its C, for the order members are taken in.
        public var c: String?
        /// The target's program has a type of this name.
        public var inTarget: Bool
        /// The target holds it as a library type already.
        public var targetHolds: Bool
        /// The target's type says what the source's does.
        public var same: Bool
        public init(c: String? = nil, inTarget: Bool = false, targetHolds: Bool = false, same: Bool = false) {
            self.c = c
            self.inTarget = inTarget
            self.targetHolds = targetHolds
            self.same = same
        }
    }

    /// What a `similar` pair carries between firmwares.
    public enum SimilarCarry: String, Sendable {
        /// Its name, signature and plate, and the comments the list's
        /// instruction pairs place.
        case full
        /// Its name, signature, parameters, and the locals the target holds
        /// in the same storage: no plate, no comment, no equate — the
        /// source's words describe the source's board.
        case names
    }

    public struct Input: @unchecked Sendable {
        /// The source's published review document, its description, and those
        /// of the revision a previous run carried from, if any.
        public var source: [String: Any]
        public var sourceDescription: String?
        public var previous: [String: Any]?
        public var previousDescription: String?
        /// The target's review as its program holds it now.
        public var target: [String: Any]
        public var targetDescription: String?
        /// Everything the target's program holds now, its analysis's own
        /// names and comments included (the review leaves those out): an item
        /// the source has and this holds the same is already there. One that
        /// differs is the analysis's, not a review's, and is written over.
        public var targetHeld: [String: Any]?
        /// Per type the source's review defines or its C names: what its C
        /// does not say — an enum's width, the description — and, for one the
        /// review never defined itself, its C. Read from the source's program.
        public var types: [String: TypeFacts] = [:]
        /// The library types the source holds that are no other board's, given
        /// only for a target that finds no shared type by its name (an EC module):
        /// those a carried item names are taken into it first.
        public var held: [String: HeldFacts] = [:]
        /// The library types the source holds that are not taken, with why:
        /// one a carried item names is listed.
        public var heldLeft: [String: String] = [:]
        /// Of those, the ones that are another board's than the target's
        /// (§16.1 L7): what names one carries without it.
        var otherBoards: Set<String> { Set(heldLeft.filter { $0.value == "other_board" }.keys) }
        /// Both modules are of one board: its own types and wiring carry.
        public var sameBoard = false
        /// Between two firmwares: the pairs that place everything, in place
        /// of the shift. Only what they name carries.
        public var pairs: SiblingPairs?
        /// Per record, its shape as the profile gives it: between firmwares a
        /// record carries row by row.
        public var recordShapes: [String: RecordShape] = [:]
        /// Between firmwares: the source's board as a word ("NM-D562"), put
        /// after a source address the pairs give no place, so it does not
        /// read as this module's.
        public var sourceLabel: String?
        /// Where the source's addresses lie — its image, its RAM: a number
        /// the review does not know is labelled only inside them.
        public var sourceSpaces: [Range<Int>] = []
        /// Registers whose meaning is the board's wiring (GPIO ports):
        /// between boards they carry their name only.
        public var boardRegisters: [Range<Int>] = []
        public var match: SiblingMatch.Result
        /// The source functions' sizes by entry.
        public var sizes: [Int: Int]
        /// Per record, the columns that hold an address of the module.
        public var addressColumns: [String: Set<String>]
        /// The line the target's description and a changed function's plate
        /// say the review came from: "Carried from <module> rev N".
        public var carriedFrom: String
        /// The same line as the previous run wrote it; nil on a first run.
        public var previousCarriedFrom: String?
        /// Where an address of the image ends: a value past it is RAM or a
        /// register, and is the same in both builds.
        public var imageSize: Int
        /// Between firmwares: what a `similar` pair carries.
        public var similar: SimilarCarry = .full
        /// With `similar: .names`, per target entry of a similar pair, the
        /// locals its function holds now, as the owner lists them: a
        /// source's local carries to the one of the same storage.
        public var targetLocals: [Int: [[String: Any]]] = [:]
        /// The target entries whose locals could not be read.
        public var targetLocalsUnread: Set<Int> = []

        public init(source: [String: Any], sourceDescription: String?, previous: [String: Any]?,
                    previousDescription: String?, target: [String: Any], targetDescription: String?,
                    match: SiblingMatch.Result, sizes: [Int: Int], addressColumns: [String: Set<String>],
                    carriedFrom: String, previousCarriedFrom: String? = nil, imageSize: Int,
                    targetHeld: [String: Any]? = nil, types: [String: TypeFacts] = [:], pairs: SiblingPairs? = nil,
                    recordShapes: [String: RecordShape] = [:], sourceLabel: String? = nil,
                    sourceSpaces: [Range<Int>] = [], boardRegisters: [Range<Int>] = [],
                    similar: SimilarCarry = .full, targetLocals: [Int: [[String: Any]]] = [:],
                    targetLocalsUnread: Set<Int> = [], held: [String: HeldFacts] = [:],
                    heldLeft: [String: String] = [:], sameBoard: Bool = false) {
            self.held = held
            self.heldLeft = heldLeft
            self.sameBoard = sameBoard
            self.similar = similar
            self.targetLocals = targetLocals
            self.targetLocalsUnread = targetLocalsUnread
            self.boardRegisters = boardRegisters
            self.sourceLabel = sourceLabel
            self.sourceSpaces = sourceSpaces
            self.targetHeld = targetHeld
            self.types = types
            self.pairs = pairs
            self.recordShapes = recordShapes
            self.source = source
            self.sourceDescription = sourceDescription
            self.previous = previous
            self.previousDescription = previousDescription
            self.target = target
            self.targetDescription = targetDescription
            self.match = match
            self.sizes = sizes
            self.addressColumns = addressColumns
            self.carriedFrom = carriedFrom
            self.previousCarriedFrom = previousCarriedFrom
            self.imageSize = imageSize
        }
    }

    // MARK: - Places

    /// Where a source address is in the target: inside a function paired
    /// whole, at the same offset from its entry; in a changed function, only
    /// its entry; elsewhere by the shift, when it gives one place.
    public struct Places: Sendable {
        struct Body: Sendable {
            let start: Int
            let end: Int
            let target: Int?
            let changed: Bool
            /// In a changed function compared in step, the instructions that differ.
            let differences: Set<Int>?
            /// Between firmwares, where the source's body is known: the
            /// instructions it holds. Its size counts addresses, so with the
            /// body in pieces `start..<end` reaches past the first piece.
            let holds: Set<Int>?
            /// The end of the piece that starts at the entry: what lies in
            /// it is at the same distance from the target's entry; a later
            /// piece may sit elsewhere, so only `instructions` places it.
            let linearEnd: Int

            func contains(_ address: Int) -> Bool {
                start <= address && address < end && (address < linearEnd || holds?.contains(address) == true)
            }
        }
        let bodies: [Body]
        let map: SiblingMatch.ShiftMap
        /// Between two firmwares: the places a pair list gives, and the
        /// ranges the same in both; nothing else has a place.
        let points: [Int: Int]?
        let identity: [Range<Int>]
        let pairList: SiblingPairs?

        public init(_ result: SiblingMatch.Result, sizes: [Int: Int], pairs: SiblingPairs? = nil) {
            bodies = result.pairs.map { pair in
                // A body in pieces: from its entry to the end of its last
                // instruction, and only what it holds counts.
                let holds = pairs?.sourceBodies[pair.source]
                let end = holds.flatMap { $0.max() }.map { $0 + 1 } ?? pair.source + max(sizes[pair.source] ?? 1, 1)
                return Body(start: pair.source, end: max(end, pair.source + 1), target: pair.target,
                            changed: pair.status == .changed, differences: pair.inStep ? Set(pair.differences) : nil,
                            holds: holds, linearEnd: holds.map { Self.firstPieceEnd(pair.source, $0) } ?? max(end, pair.source + 1))
            }.sorted { $0.start < $1.start }
            map = SiblingMatch.ShiftMap(shifts: result.shifts, unsettled: result.unsettled, extent: result.extent)
            points = pairs?.points
            identity = pairs?.identity ?? []
            pairList = pairs
        }

        /// Where the run of instructions from the entry stops: the first gap
        /// wider than an instruction (four bytes on the EC's core).
        static func firstPieceEnd(_ entry: Int, _ holds: Set<Int>) -> Int {
            var last = entry
            for address in holds.sorted() where address > entry {
                guard address - last <= 4 else { break }
                last = address
            }
            return last + 4
        }

        /// Whether the address may be somewhere else in the target.
        func moved(_ address: Int) -> Bool {
            if points != nil { return !identity.contains { $0.contains(address) } }
            return map.candidates(address) != [address]
        }

        /// Where an address a record, a group or the interfaces name is: as
        /// `place`, and also an instruction of a changed function compared in
        /// step that is itself the same in both builds — a reader or a writer
        /// of a table is that instruction, whatever else in its function changed.
        public func placeReference(_ address: Int) -> Int? {
            if points != nil { return place(address) }
            if let body = body(at: address), body.changed, let target = body.target, let differences = body.differences,
               !differences.contains(address) {
                return target + (address - body.start)
            }
            return place(address)
        }

        func body(at address: Int) -> Body? {
            var low = 0, high = bodies.count
            while low < high {
                let middle = (low + high) / 2
                if bodies[middle].start <= address { low = middle + 1 } else { high = middle }
            }
            return low > 0 && bodies[low - 1].contains(address) ? bodies[low - 1] : nil
        }

        public func place(_ address: Int) -> Int? {
            var low = 0, high = bodies.count
            while low < high {
                let middle = (low + high) / 2
                if bodies[middle].start <= address { low = middle + 1 } else { high = middle }
            }
            if low > 0, bodies[low - 1].contains(address) {
                let body = bodies[low - 1]
                guard let target = body.target else { return nil }
                if body.changed || address >= body.linearEnd {
                    return address == body.start ? target : (points?[address] ?? pairList?.dataPlace(address))
                }
                return target + (address - body.start)
            }
            if let points {
                if let place = points[address] ?? pairList?.dataPlace(address) { return place }
                return identity.contains { $0.contains(address) } ? address : nil
            }
            let candidates = map.candidates(address)
            return candidates.count == 1 ? candidates[0] : nil
        }

        /// Whether the source address lies inside a function that changed.
        func inChangedBody(_ address: Int) -> Bool {
            bodies.contains { $0.changed && $0.contains(address) }
        }

        /// Whether the source address lies inside a function's body.
        func inBody(_ address: Int) -> Bool {
            bodies.contains { $0.contains(address) }
        }
    }

    // MARK: - The plan

    public static func plan(_ input: Input) -> Plan {
        var given = input
        var behind: [Unplaced] = []
        if input.pairs != nil || !input.otherBoards.isEmpty { (given, behind) = withoutTheBoard(input) }
        var planner = Planner(given)
        planner.run()
        planner.plan.unplaced += behind
        return planner.plan
    }

    /// Between boards, what is the source board's own stays behind, taken
    /// out of the source's review and the previous one before anything is
    /// compared, so a re-run finds what the first run wrote: a type named
    /// for the board (`…_NM_D562`) or holding one — a datum, a parameter, a
    /// local keeps its name, a signature naming one is left whole and its
    /// parameters keep their names — and the type and comments of a register
    /// of the board's wiring. Between any two modules, a shared type that is
    /// another board's than the target's (§16.1 L7), and one made of it.
    static func withoutTheBoard(_ input: Input) -> (Input, [Unplaced]) {
        let board = boardTypes(input)
        func named(_ text: Any?) -> Bool {
            guard let text = text as? String, !board.isEmpty else { return false }
            return !Set(identifiers(in: text)).isDisjoint(with: board)
        }
        func wiring(_ key: Any?) -> Bool {
            guard let at = address(key) else { return false }
            return input.boardRegisters.contains { $0.contains(at) }
        }
        var behind = input.otherBoards.sorted().map { Unplaced(what: "type", source: $0, reason: "other_board") }
        // The source's own types that go with them; those of its board's name go unsaid, as before.
        behind += board.subtracting(boardTypes(input, shared: [])).filter { !input.otherBoards.contains($0.hasPrefix("_") ? String($0.dropFirst()) : "_" + $0) }
            .subtracting(input.otherBoards).sorted()
            .map { Unplaced(what: "type", source: $0, reason: "other_board") }
        func clean(_ document: [String: Any]?, list: Bool) -> [String: Any]? {
            guard var document else { return nil }
            func note(_ what: String, _ at: String, _ reason: String) {
                if list { behind.append(Unplaced(what: what, source: at, reason: reason)) }
            }
            if var data = document["data"] as? [String: Any] {
                for (at, value) in data {
                    guard var item = value as? [String: Any] else { continue }
                    if wiring(at) {
                        if item["type"] != nil { note("datum type", at, "board_wiring") }
                        if item["comment"] != nil { note("datum comment", at, "board_wiring") }
                        item.removeValue(forKey: "type")
                        item.removeValue(forKey: "comment")
                    } else if named(item["type"]) {
                        note("datum type", at, "board_type")
                        item.removeValue(forKey: "type")
                    }
                    data[at] = item
                }
                document["data"] = data
            }
            if let comments = document["comments"] as? [[String: Any]] {
                document["comments"] = comments.filter { comment in
                    guard wiring(comment["address"]) else { return true }
                    note("\(comment["kind"] as? String ?? "") comment", comment["address"] as? String ?? "", "board_wiring")
                    return false
                }
            }
            if var functions = document["functions"] as? [String: Any] {
                for (at, value) in functions {
                    guard var item = value as? [String: Any] else { continue }
                    if named(item["signature"]) {
                        note("signature", at, "board_type")
                        item.removeValue(forKey: "signature")
                    }
                    for key in ["params", "locals"] {
                        guard var list = item[key] as? [[String: Any]] else { continue }
                        for index in list.indices where named(list[index]["type"]) {
                            note(key == "params" ? "parameter type" : "local type", at, "board_type")
                            list[index].removeValue(forKey: "type")
                        }
                        item[key] = list
                    }
                    functions[at] = item
                }
                document["functions"] = functions
            }
            // An equate is a member of its enum: one of a board enum stays
            // behind whole.
            if var equates = document["equates"] as? [String: Any] {
                for (at, value) in equates {
                    guard var operands = value as? [String: Any] else { continue }
                    for (operand, equate) in operands where named((equate as? [String: Any])?["enum"]) {
                        note("equate", at, "board_type")
                        operands.removeValue(forKey: operand)
                    }
                    equates[at] = operands.isEmpty ? nil : operands
                }
                document["equates"] = equates
            }
            // A group without its last member is no group: the owner makes none.
            if let groups = document["groups"] as? [[String: Any]] {
                document["groups"] = groups.compactMap { group -> [String: Any]? in
                    guard let types = group["types"] as? [String], types.contains(where: board.contains) else { return group }
                    note("group type", group["name"] as? String ?? "", "board_type")
                    var group = group
                    let kept = types.filter { !board.contains($0) }
                    group["types"] = kept
                    let members = ["functions", "variables"].contains { (group[$0] as? [Any])?.isEmpty == false }
                    return members || !kept.isEmpty ? group : nil
                }
            }
            if let types = document["types"] as? [[String: Any]] {
                document["types"] = types.filter { !board.contains($0["name"] as? String ?? "") }
            }
            return document
        }
        var out = input
        out.source = clean(input.source, list: true) ?? [:]
        out.previous = clean(input.previous, list: false)
        out.types = input.types.filter { !board.contains($0.key) }
        return (out, behind)
    }

    /// Every identifier where a review names a type: more than the types, never fewer.
    public static func namedTypes(in review: [String: Any]) -> Set<String> {
        var found = Set<String>()
        func walk(_ value: Any) {
            if let list = value as? [Any] { list.forEach(walk) }
            guard let object = value as? [String: Any] else { return }
            for (key, value) in object {
                if ["signature", "type", "enum", "c"].contains(key), let text = value as? String {
                    found.formUnion(identifiers(in: text))
                } else if key == "types", let names = value as? [String] {
                    found.formUnion(names)
                } else {
                    walk(value)
                }
            }
        }
        for (key, value) in review where key != "held" && key != "comments" { walk(value) }
        return found
    }

    /// The types named for the source's board, those `shared` names, and every type that holds one.
    static func boardTypes(_ input: Input, shared: Set<String>? = nil) -> Set<String> {
        let shared = shared ?? input.otherBoards
        let suffix = input.sameBoard ? nil : input.sourceLabel.map { "_" + $0.replacingOccurrences(of: "-", with: "_") }
        guard suffix != nil || !shared.isEmpty else { return [] }
        var texts: [String: String] = [:]
        for type in input.source["types"] as? [[String: Any]] ?? [] {
            if let name = type["name"] as? String, let c = type["c"] as? String { texts[name] = c }
        }
        for (name, facts) in input.types where texts[name] == nil { if let c = facts.c { texts[name] = c } }
        // A row may be written with the structure's tag, or with the typedef.
        let twins = shared.map { $0.hasPrefix("_") ? String($0.dropFirst()) : "_" + $0 }
        var board = shared.union(twins).union(texts.keys.filter { name in suffix.map(name.hasSuffix) ?? false })
        var grew = true
        while grew {
            grew = false
            for (name, c) in texts where !board.contains(name)
                && !Set(typeNames(in: withoutComments(c))).isDisjoint(with: board) {
                board.insert(name)
                grew = true
            }
        }
        return board
    }

    public static func hex(_ value: Int) -> String { String(format: "0x%X", value) }

    public static func address(_ value: Any?) -> Int? {
        if let text = value as? String {
            let digits = text.hasPrefix("0x") || text.hasPrefix("0X") ? String(text.dropFirst(2)) : text
            return Int(digits, radix: 16)
        }
        if let number = value as? NSNumber, !(value is Bool) { return number.intValue }
        if let number = value as? Int { return number }
        return nil
    }

    /// A record's shape, from the module's profile, as a carry between
    /// firmwares reads it.
    public struct RecordShape: Sendable, Equatable {
        public var key: [String]
        /// Columns of code or data addresses, lists of them included.
        public var addresses: Set<String> = []
        /// Of those, the columns of an address in a space of its own, the
        /// same in both builds: a flash data area's on an 8051 (W16),
        /// whether its bytes lie in the image or past it.
        public var ownSpace: Set<String> = []
        /// Columns the owner works out itself: never written.
        public var computed: Set<String> = []
        /// Columns that are an offset into a base address (EC RAM's).
        public var offsets: [String: Int] = [:]
        /// The largest value an offset column takes: a place past it is
        /// outside the window.
        public var offsetLimits: [String: Int] = [:]
        /// Columns that list another record's keys.
        public var refs: [String: String] = [:]
        /// The board's wiring, not the firmware's: not carried between boards.
        public var board = false

        public init(key: [String], addresses: Set<String> = [], computed: Set<String> = [],
                    offsets: [String: Int] = [:], refs: [String: String] = [:], board: Bool = false) {
            self.key = key
            self.addresses = addresses
            self.computed = computed
            self.offsets = offsets
            self.refs = refs
            self.board = board
        }

        /// The row without what the owner computes.
        func bare(_ row: [String: Any]) -> [String: Any] {
            row.filter { !computed.contains($0.key) }
        }

        /// What a row says, without how sure it is and a remark on it: a
        /// target row that says the same is already there.
        static func said(_ row: [String: Any]?) -> [String: Any]? {
            row?.filter { $0.key != "confidence" && $0.key != "note" }
        }
    }

    /// Records in an order where one a column refers to comes first.
    static func recordOrder(_ shapes: [String: RecordShape], ids: [String]) -> [String] {
        var out: [String] = [], seen = Set<String>()
        func visit(_ id: String, _ path: Set<String>) {
            guard !seen.contains(id), !path.contains(id) else { return }
            for referred in (shapes[id]?.refs.values.sorted() ?? []) where ids.contains(referred) {
                visit(referred, path.union([id]))
            }
            if seen.insert(id).inserted { out.append(id) }
        }
        for id in ids.sorted() { visit(id, []) }
        return out
    }

    /// The types in an order where each comes after every other one its C
    /// names: a field's enum has its width before a structure is laid out
    /// over it. Names with no order between them stay in name order.
    static func dependencyOrder(_ texts: [String: String]) -> [String] {
        let names = texts.keys.sorted()
        var needs: [String: Set<String>] = [:]
        for name in names {
            let words = Set(identifiers(in: withoutComments(texts[name] ?? "")))
            needs[name] = Set(names.filter { $0 != name && words.contains($0) })
        }
        var done: [String] = [], placed = Set<String>()
        func visit(_ name: String, _ path: Set<String>) {
            guard !placed.contains(name), !path.contains(name) else { return }
            for other in (needs[name] ?? []).sorted() { visit(other, path.union([name])) }
            if placed.insert(name).inserted { done.append(name) }
        }
        for name in names { visit(name, []) }
        return done
    }

    /// C with its comments taken out: a field's comment may name a type the
    /// field does not use.
    public static func withoutComments(_ c: String) -> String {
        var out = "", index = c.startIndex
        while index < c.endIndex {
            let rest = c[index...]
            if rest.hasPrefix("//") {
                index = rest.firstIndex(of: "\n") ?? c.endIndex
            } else if rest.hasPrefix("/*") {
                index = rest.range(of: "*/").map(\.upperBound) ?? c.endIndex
                out.append(" ")
            } else {
                out.append(c[index])
                index = c.index(after: index)
            }
        }
        return out
    }

    /// The names a type's C may use as types: its identifiers, comments
    /// out, less the names it declares: the last name before `;`, `[`, `:`
    /// or `=` (a field's, the type's own, an enum member's), and before `,`
    /// or `)` when a type stands before it (a parameter's).
    public static func typeNames(in c: String) -> [String] {
        let text = withoutComments(c)
        var out: [String] = []
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            guard character.isLetter || character == "_" else { index = text.index(after: index); continue }
            var end = index
            while end < text.endIndex, text[end].isLetter || text[end].isNumber || text[end] == "_" { end = text.index(after: end) }
            let word = String(text[index..<end])
            var next = end
            while next < text.endIndex, text[next] == " " || text[next] == "\t" { next = text.index(after: next) }
            let follower = next < text.endIndex ? text[next] : " "
            // Before `,` or `)` a word is a parameter's name only when a type
            // stands before it; alone after `(` or `,` it is the type.
            var back = index
            var before: Character = " "
            while back > text.startIndex {
                back = text.index(before: back)
                if text[back] != " " && text[back] != "\t" && text[back] != "\n" { before = text[back]; break }
            }
            let named = before.isLetter || before.isNumber || before == "_" || before == "*"
            let declared = ";[:=".contains(follower) || (",)".contains(follower) && named)
            if !declared { out.append(word) }
            index = end
        }
        return out
    }

    /// The C identifiers a text holds.
    /// Between firmwares an equate names a member of its enum; where the
    /// target's instruction holds another number at that operand — another
    /// threshold, another duty — the source's member is not its name. Each
    /// such write leaves the plan and is listed (`value_differs`).
    /// `instructions`: the target's instruction text by address, as Ghidra
    /// writes it, operands raw.
    /// A byte member the operand holds sign-extended (`movi a1,-0x80` for
    /// 0x80) is asked for as the operand's own number: the owner matches the
    /// operand by it and narrows it to the enum's width, as `ghidra_equate`
    /// with the operand's value does.
    public static func withoutOtherValues(_ plan: inout Plan, instructions: [Int: String]) {
        var kept: [Write] = []
        for write in plan.writes {
            guard write.path == "set/equate", let at = address(write.body["address"]),
                  let operand = write.body["operand"] as? Int,
                  let text = write.body["value"] as? String, let value = address(text),
                  let instruction = instructions[at], let held = operandNumber(instruction, operand: operand)
            else { kept.append(write); continue }
            let wanted = UInt64(truncatingIfNeeded: value)
            guard same(held.number, wanted) else {
                plan.unplaced.append(Unplaced(what: "equate", source: write.place, reason: "value_differs"))
                continue
            }
            var body = write.body
            if held.number != wanted { body["value"] = held.text }
            kept.append(Write(path: write.path, body: body, what: write.what, place: write.place))
        }
        plan.writes = kept
    }

    /// Whether two numbers are one value in some width both fit, each zero-
    /// or sign-extended from it (0xFF..80 and 0x80 in a byte).
    static func same(_ number: UInt64, _ value: UInt64) -> Bool {
        for bits in [8, 16, 32, 64] {
            let mask: UInt64 = bits == 64 ? .max : (1 << UInt64(bits)) - 1
            let fits = { (x: UInt64) in x & ~mask == 0 || (x | mask == .max && (x >> UInt64(bits - 1)) & 1 == 1) }
            if fits(number), fits(value), number & mask == value & mask { return true }
        }
        return false
    }

    /// Whether operand `operand` of an instruction's text holds `value`, as
    /// a number of any width it fits (0xFF for -1 in a byte): nil when the
    /// operand holds no number to compare.
    static func operandHolds(_ instruction: String, operand: Int, value: UInt64) -> Bool? {
        operandNumber(instruction, operand: operand).map { same($0.number, value) }
    }

    /// The one plain number operand `operand` holds, and its text: nil for
    /// none, several, or an expression.
    static func operandNumber(_ instruction: String, operand: Int) -> (number: UInt64, text: String)? {
        // The operands: after the mnemonic, split at the commas outside brackets.
        guard let space = instruction.firstIndex(of: " ") else { return nil }
        var operands: [String] = [], current = "", depth = 0
        for character in instruction[space...] {
            if character == "[" || character == "(" { depth += 1 }
            if character == "]" || character == ")" { depth -= 1 }
            if character == ",", depth == 0 { operands.append(current); current = ""; continue }
            current.append(character)
        }
        operands.append(current)
        guard operand >= 0, operand < operands.count else { return nil }
        let text = operands[operand]
        var numbers: [(number: UInt64, text: String)] = []
        let pattern = try! NSRegularExpression(pattern: "(?<![A-Za-z0-9_$.])(-?)(0x[0-9A-Fa-f]+|[0-9]+)(?![A-Za-z0-9_])")
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let sign = Range(match.range(at: 1), in: text), let digits = Range(match.range(at: 2), in: text) else { continue }
            let body = text[digits]
            let magnitude = body.hasPrefix("0x") ? UInt64(body.dropFirst(2), radix: 16) : UInt64(body)
            guard let magnitude else { continue }
            numbers.append((text[sign].isEmpty ? magnitude : 0 &- magnitude, String(text[sign]) + String(body)))
        }
        // One plain number, or nothing judged: a scaled or composite
        // operand (`[a1 + (0x10 << 2)]`) prints parts of the scalar Ghidra
        // holds, not the scalar.
        guard numbers.count == 1, !text.contains("<<"), !text.contains("*") else { return nil }
        return numbers[0]
    }

    /// The places of a function's parameters as a signature's `storage`, where
    /// they can be said in another module: every parameter, each in registers or
    /// on the stack. A place in data memory is the module's own address.
    static func storage(_ params: [[String: Any]]) -> [String]? {
        let placed = params.compactMap { item -> (Int, String)? in
            guard let ordinal = item["ordinal"] as? Int, let place = item["storage"] as? String else { return nil }
            return (ordinal, place)
        }.sorted { $0.0 < $1.0 }
        guard !placed.isEmpty, placed.count == params.count, placed.map(\.0) == Array(0..<placed.count) else { return nil }
        let portable = placed.allSatisfy { _, place in
            place.split(separator: ",").allSatisfy { piece in
                piece.hasPrefix("Stack[") || (piece.split(separator: ":").count == 2 && piece.first?.isLetter == true)
            }
        }
        return portable ? placed.map(\.1) : nil
    }

    /// The signature with its function named `name`: the identifier before
    /// the parameter list.
    public static func signature(_ signature: String, named name: String) -> String {
        guard let open = signature.firstIndex(of: "(") else { return signature }
        var start = open
        while start > signature.startIndex {
            let before = signature.index(before: start)
            guard signature[before].isLetter || signature[before].isNumber || signature[before] == "_" else { break }
            start = before
        }
        guard start < open else { return signature }
        return signature.replacingCharacters(in: start..<open, with: name)
    }

    static func isIdentifier(_ text: String) -> Bool {
        guard let first = text.first, first.isLetter || first == "_" else { return false }
        return text.allSatisfy { ($0.isLetter || $0.isNumber || $0 == "_") && $0.isASCII }
    }

    public static func identifiers(in text: String) -> [String] {
        var out: [String] = [], word = ""
        for scalar in text.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "_", scalar.isASCII {
                word.unicodeScalars.append(scalar)
            } else {
                if let first = word.unicodeScalars.first, !CharacterSet.decimalDigits.contains(first) { out.append(word) }
                word = ""
            }
        }
        if let first = word.unicodeScalars.first, !CharacterSet.decimalDigits.contains(first) { out.append(word) }
        return out
    }

    static func equal(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return NSDictionary(dictionary: ["": a]).isEqual(NSDictionary(dictionary: ["": b]))
        default: return false
        }
    }

    static func text(_ value: Any?) -> String {
        guard let value else { return "" }
        if let string = value as? String { return string }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) {
            return String(decoding: data, as: UTF8.self)
        }
        return "\(value)"
    }

    struct Planner {
        let input: Input
        let places: Places
        let pairs: [Int: SiblingMatch.Pair]
        /// What the source's review knows as an address of the image.
        let knownAddresses: Set<Int>
        /// The pairs' shared numbers, and the source's flash data areas,
        /// whose addresses are numbers of a space of their own too.
        let sharedNumbers: [Range<Int>]
        /// Whether a text of this chip says which numbers are code's (W16).
        var codeIsSaid: Bool { input.pairs?.sharedNumbers.isEmpty == false }
        /// The source's functions by entry, as its review names them.
        let functionNames: [Int: String]
        var plan = Plan()
        /// A similar pair carries its names alone.
        var namesOnly: Bool { input.pairs != nil && input.similar == .names }
        /// Carried by names: the target local each source local went to,
        /// by its place, so two never write one.
        var localClaims: [String: (name: String, place: String)] = [:]
        /// The locals counted and not written, by place: what a claim takes back.
        var countedLocals: [String: WritableKeyPath<Plan, Int>] = [:]

        init(_ input: Input) {
            self.input = input
            places = Places(input.match, sizes: input.sizes, pairs: input.pairs)
            pairs = Dictionary(input.match.pairs.map { ($0.source, $0) }, uniquingKeysWith: { a, _ in a })
            var known = Set(input.match.pairs.map(\.source))
            for key in ["functions", "data", "equates"] {
                for at in (input.source[key] as? [String: Any] ?? [:]).keys { if let value = address(at) { known.insert(value) } }
            }
            for item in input.source["comments"] as? [[String: Any]] ?? [] {
                if let value = address(item["address"]) { known.insert(value) }
            }
            knownAddresses = known
            var shared = input.pairs?.sharedNumbers ?? []
            for (id, shape) in input.recordShapes where input.pairs != nil && !shape.ownSpace.isEmpty {
                let rows = ((input.source["records"] as? [String: Any])?[id] as? [String: Any])?["rows"] as? [[String: Any]] ?? []
                for row in rows {
                    for column in shape.ownSpace {
                        guard let start = address(row[column]) else { continue }
                        shared.append(start..<start + max(address(row["size"]) ?? 1, 1))
                    }
                }
            }
            sharedNumbers = shared
            var names: [Int: String] = [:]
            for (at, item) in input.source["functions"] as? [String: Any] ?? [:] {
                if let value = address(at), let name = (item as? [String: Any])?["name"] as? String, !name.isEmpty { names[value] = name }
            }
            functionNames = names
        }

        /// One item: written, already there, unchanged since the previous
        /// run, or a conflict.
        mutating func offer(_ what: String, place: String, source: Any, previous: Any?, target: Any?,
                            held: Any? = nil, write: () -> Write) {
            // Unchanged since the previous run, and the target still holds
            // what it wrote: nothing to do. A write that failed then, or a
            // conflict, is looked at again.
            if input.previous != nil, SiblingTransfer.equal(previous, source), SiblingTransfer.equal(target, previous) {
                plan.unchangedSincePrevious += 1
                if what == "local" { countedLocals[place] = \.unchangedSincePrevious }
                return
            }
            // What the target's analysis gave it already is there; what it
            // gave otherwise is not a review's, and is written over.
            if SiblingTransfer.equal(target, source) || (target == nil && SiblingTransfer.equal(held, source)) {
                plan.alreadyThere += 1
                if what == "local" { countedLocals[place] = \.alreadyThere }
                return
            }
            if target == nil || (previous != nil && SiblingTransfer.equal(target, previous)) {
                plan.writes.append(write())
                return
            }
            plan.conflicts.append(Conflict(what: what, place: place, source: SiblingTransfer.text(source),
                                           target: SiblingTransfer.text(target)))
        }

        mutating func unplaced(_ what: String, _ source: Int, changed: Bool = false) {
            // Between firmwares, what the pairs do not name is not asked for.
            if let points = places.points, !places.inBody(source), points[source] == nil,
               places.pairList?.dataPlace(source) == nil {
                plan.outsidePairs += 1
                return
            }
            let reason = changed || places.inChangedBody(source) ? "changed" : "no_place"
            plan.unplaced.append(Unplaced(what: what, source: hex(source), reason: reason))
        }

        func object(_ document: [String: Any]?, _ key: String) -> [String: Any] {
            document?[key] as? [String: Any] ?? [:]
        }

        func array(_ document: [String: Any]?, _ key: String) -> [[String: Any]] {
            document?[key] as? [[String: Any]] ?? []
        }

        /// A document's dictionary keyed by address, re-keyed by place: a
        /// source's by where its addresses go, the target's as it is.
        func placed(_ dictionary: [String: Any], map: Bool) -> [Int: Any] {
            var out: [Int: Any] = [:]
            for (key, value) in dictionary {
                guard let at = address(key) else { continue }
                if map { if let place = places.place(at) { out[place] = value } } else { out[at] = value }
            }
            return out
        }

        mutating func run() {
            // Between firmwares the types go last: only those the carried
            // items name are wanted, and they are known once those are.
            if input.pairs == nil { types() }
            functions()
            data()
            equates()
            comments()
            if input.pairs == nil {
                groups()
                records()
                interfaces()
                origin()
            } else {
                if namesOnly {
                    // A record's rows are the source's findings, in its words:
                    // the target's reviewers write its own.
                    // One line per record, its rows counted (`detail`).
                    let records = object(input.source, "records")
                    for id in records.keys.sorted() where input.recordShapes[id]?.board != true {
                        let rows = (records[id] as? [String: Any])?["rows"] as? [[String: Any]] ?? []
                        guard !rows.isEmpty else { continue }
                        plan.unplaced.append(Unplaced(what: "record rows", source: id, reason: "names_only",
                                                      detail: String(rows.count)))
                    }
                } else {
                    recordRows()
                }
                plan.notCarried = ["groups", "interfaces", "origin"].filter { key in
                    switch input.source[key] {
                    case let list as [Any]: !list.isEmpty
                    case let object as [String: Any]: !object.isEmpty
                    case let text as String: !text.isEmpty
                    default: false
                    }
                }
                if input.sourceDescription?.isEmpty == false { plan.notCarried.insert("description", at: 0) }
                if object(input.source, "records").values.contains(where: { record in
                    let record = record as? [String: Any]
                    return ["status", "note"].contains { (record?[$0] as? String)?.isEmpty == false }
                }) { plan.notCarried.append("record status and note") }
                let carried = plan.writes
                types()
                // What they stand on is written before them.
                let typeWrites = plan.writes.filter { $0.path == "type" }
                plan.writes = typeWrites + carried
            }
            heldTypes()
            description()
            // The functions the target lacks first: everything else may stand on them.
            let creates = plan.created.map {
                Write(path: "create/function", body: ["address": hex($0)], what: "function", place: hex($0))
            }
            plan.writes = creates + plan.writes
        }

        mutating func types() {
            let target = Dictionary(array(input.target, "types").compactMap { item in
                (item["name"] as? String).map { ($0, item["c"] as Any) }
            }, uniquingKeysWith: { a, _ in a })
            let previous = Dictionary(array(input.previous, "types").compactMap { item in
                (item["name"] as? String).map { ($0, item["c"] as Any) }
            }, uniquingKeysWith: { a, _ in a })
            // The review's types, and the ones their C names that only the
            // source's program defines (the function type of a structure's
            // function-pointer field).
            var texts: [String: String] = [:]
            for item in array(input.source, "types") {
                guard let name = item["name"] as? String, let c = item["c"] as? String else { continue }
                texts[name] = c
            }
            let reviewed = Set(texts.keys)
            for (name, facts) in input.types where texts[name] == nil {
                if let c = facts.c { texts[name] = c }
            }
            if input.pairs != nil { texts = neededTypes(texts) }
            for name in SiblingTransfer.dependencyOrder(texts) {
                guard let c = texts[name] else { continue }
                let facts = input.types[name]
                let held: Any? = reviewed.contains(name) ? target[name] ?? facts?.targetC : facts?.targetC
                offer("type", place: name, source: c, previous: previous[name],
                      target: reviewed.contains(name) ? target[name] : nil, held: held) {
                    var body: [String: Any] = ["name": name, "c": c]
                    // What the C does not say: an enum's width, the words.
                    if let size = facts?.enumSize { body["size"] = size }
                    if let description = facts?.description { body["description"] = description }
                    return Write(path: "type", body: body, what: "type", place: name)
                }
            }
        }

        /// The library types the carried writes name, taken from the shared
        /// archive before anything that stands on them, members first. The
        /// target's own type of that name gives way when it is the source's
        /// already or what an earlier carry wrote; one its review changed is a
        /// conflict. One that is there and on no list is left as it is.
        mutating func heldTypes() {
            guard !input.held.isEmpty || !input.heldLeft.isEmpty else { return }
            var wanted = Set<String>()
            for write in plan.writes {
                for key in ["signature", "type", "enum", "c"] {
                    if let text = write.body[key] as? String { wanted.formUnion(SiblingTransfer.identifiers(in: text)) }
                }
                wanted.formUnion(write.body["types"] as? [String] ?? [])
            }
            func own(_ document: [String: Any]?) -> [String: Any] {
                Dictionary(array(document, "types").compactMap { item in
                    (item["name"] as? String).map { ($0, item["c"] as Any) }
                }, uniquingKeysWith: { a, _ in a })
            }
            for name in wanted.sorted() {
                guard let reason = input.heldLeft[name] else { continue }
                plan.unplaced.append(Unplaced(what: "type", source: name, reason: reason))
            }
            let target = own(input.target), previous = own(input.previous)
            var texts: [String: String] = [:]
            var work = Array(wanted.intersection(input.held.keys))
            while let name = work.popLast() {
                guard texts[name] == nil, let facts = input.held[name] else { continue }
                texts[name] = facts.c ?? ""
                work += SiblingTransfer.typeNames(in: facts.c ?? "").filter { input.held[$0] != nil }
            }
            var takes: [Write] = []
            for name in SiblingTransfer.dependencyOrder(texts) {
                guard let facts = input.held[name] else { continue }
                if facts.targetHolds { plan.alreadyThere += 1; continue }
                if facts.inTarget {
                    guard let now = target[name] else { continue }
                    let carried = previous[name].map { SiblingTransfer.equal($0, now) } ?? false
                    guard facts.same || carried else {
                        plan.conflicts.append(Conflict(what: "type", place: name, source: facts.c ?? "the shared type",
                                                       target: SiblingTransfer.text(now)))
                        continue
                    }
                }
                takes.append(Write(path: "type", body: ["name": name, "take_shared": true], what: "type", place: name))
            }
            plan.writes = takes + plan.writes
        }

        /// Between firmwares, the types the carried writes name, and the
        /// ones those name in turn.
        func neededTypes(_ texts: [String: String]) -> [String: String] {
            var wanted = Set<String>()
            for write in plan.writes {
                for key in ["signature", "type", "enum"] {
                    if let text = write.body[key] as? String { wanted.formUnion(SiblingTransfer.identifiers(in: text)) }
                }
            }
            var work = Array(wanted.intersection(texts.keys))
            var kept = Set(work)
            while let name = work.popLast() {
                for word in SiblingTransfer.typeNames(in: texts[name] ?? "") where texts[word] != nil && kept.insert(word).inserted {
                    work.append(word)
                }
            }
            return texts.filter { kept.contains($0.key) }
        }

        mutating func functions() {
            let source = object(input.source, "functions")
            let previous = placed(object(input.previous, "functions"), map: true)
            let target = placed(object(input.target, "functions"), map: false)
            let heldAll = placed(object(input.targetHeld, "functions"), map: false)
            for (key, value) in source.sorted(by: { (address($0.key) ?? 0) < (address($1.key) ?? 0) }) {
                guard let entry = address(key), let item = value as? [String: Any] else { continue }
                guard let pair = pairs[entry], let at = pair.target else {
                    if input.pairs != nil { plan.outsidePairs += 1; continue }
                    if !plan.unpaired.contains(entry) { plan.unpaired.append(entry) }
                    continue
                }
                if !pair.existsInTarget, !plan.created.contains(at) { plan.created.append(at) }
                if pair.status == .changed, !plan.changed.contains(at) { plan.changed.append(at) }
                let before = previous[at] as? [String: Any]
                let now = target[at] as? [String: Any]
                let held = heldAll[at] as? [String: Any]
                let place = hex(at)
                // Carried by its names, a similar pair's reason for its name is
                // the source's words: the name goes without it.
                let reasonCarries = !(namesOnly && pair.status == .changed)
                if let name = item["name"] as? String {
                    let placedReason = reasonCarries ? (item["reason"] as? String).map { placedText($0) } : nil
                    let reason = placedReason?.text
                    let conflicts = plan.conflicts.count
                    defer {
                        if plan.conflicts.count == conflicts, let numbers = placedReason?.numbers, !numbers.isEmpty {
                            plan.numbersLeft.append((place + " reason", numbers))
                        }
                    }
                    if let changes = placedReason?.changes, !changes.isEmpty {
                        plan.placedAddresses.append((place + " reason", changes))
                    }
                    // A name an earlier run carried with the reason's raw
                    // addresses: the reason is written again, placed.
                    if reasonCarries, let reason, let raw = item["reason"] as? String, reason != raw,
                       now?["name"] as? String == name, now?["reason"] as? String == raw {
                        plan.writes.append(Write(path: "rename/function", body: ["address": place, "name": name, "reason": reason],
                                                 what: "function name", place: place))
                    }
                    offer("function name", place: place, source: name, previous: before?["name"], target: now?["name"],
                          held: held?["name"]) {
                        var body: [String: Any] = ["address": place, "name": name]
                        if let reason { body["reason"] = reason }
                        return Write(path: "rename/function", body: body, what: "function name", place: place)
                    }
                }
                // A name the target holds of its own is a conflict, and the
                // signature, which names the function too, keeps that name:
                // its types carry, the target's name stays.
                let conflicted = plan.conflicts.last.map { $0.what == "function name" && $0.place == place } ?? false
                let kept = conflicted ? now?["name"] as? String : nil
                if var signature = item["signature"] as? String {
                    var earlier = before?["signature"]
                    if let kept {
                        signature = SiblingTransfer.signature(signature, named: kept)
                        earlier = (earlier as? String).map { SiblingTransfer.signature($0, named: kept) }
                    }
                    let before = plan.writes.count
                    // One body is one set of places: what the source's reader
                    // found, also where no rule of a compiler gives it.
                    let storage = pair.status == .changed ? nil : SiblingTransfer.storage(item["params"] as? [[String: Any]] ?? [])
                    offer("signature", place: place, source: signature, previous: earlier,
                          target: now?["signature"], held: held?["signature"]) {
                        var body: [String: Any] = ["address": place, "signature": signature]
                        if let storage { body["storage"] = storage }
                        return Write(path: "set/signature", body: body, what: "signature", place: place)
                    }
                    if kept != nil, plan.writes.count > before { plan.namesKeptInSignatures.append(place) }
                }
                let similar = pair.status == .changed
                guard !similar || namesOnly else {
                    if item["locals"] != nil { unplaced("locals", entry, changed: true) }
                    continue
                }
                // Parameters named without a signature of the review's own.
                if item["signature"] == nil {
                    for param in item["params"] as? [[String: Any]] ?? [] {
                        guard let ordinal = param["ordinal"] as? Int, let name = param["name"] as? String else { continue }
                        // A type left behind (the source board's) is not compared.
                        let typed = SiblingTransfer.reviewType(param["type"]) != nil
                        let value: [String: Any] = typed ? ["name": name, "type": param["type"] as Any] : ["name": name]
                        let find = { (list: Any?) -> Any? in
                            (list as? [[String: Any]])?.first { $0["ordinal"] as? Int == ordinal }
                                .map { typed ? ["name": $0["name"] as Any, "type": $0["type"] as Any] : ["name": $0["name"] as Any] }
                        }
                        offer("parameter", place: "\(place)#\(ordinal)", source: value, previous: find(before?["params"]),
                              target: find(now?["params"]), held: find(held?["params"])) {
                            var body: [String: Any] = ["function": place, "ordinal": ordinal, "name": name]
                            if let type = SiblingTransfer.reviewType(param["type"]) { body["type"] = type }
                            return Write(path: "rename/variable", body: body, what: "parameter", place: "\(place)#\(ordinal)")
                        }
                    }
                }
                for local in item["locals"] as? [[String: Any]] ?? [] {
                    guard let name = local["name"] as? String, let storage = local["storage"] as? String else { continue }
                    if similar {
                        similarLocal(local, name: name, storage: storage, entry: entry, at: at,
                                     sourceLocals: item["locals"] as? [[String: Any]] ?? [],
                                     now: now, held: held, before: before)
                        continue
                    }
                    var firstUse: String?
                    if let use = local["first_use"] {
                        guard let source = address(use), let mapped = places.place(source) else {
                            unplaced("local \(name)", entry)
                            continue
                        }
                        firstUse = hex(mapped)
                    }
                    let key = storage + "@" + (firstUse ?? "")
                    let typed = SiblingTransfer.reviewType(local["type"]) != nil
                    let value: [String: Any] = typed ? ["name": name, "type": local["type"] as Any] : ["name": name]
                    let places = self.places
                    let find = { (list: Any?, mapped: Bool) -> Any? in
                        (list as? [[String: Any]])?.first { other in
                            guard other["storage"] as? String == storage else { return false }
                            let use = address(other["first_use"]).flatMap { mapped ? places.place($0) : $0 }
                            return use.map(hex) == firstUse
                        }.map { typed ? ["name": $0["name"] as Any, "type": $0["type"] as Any] : ["name": $0["name"] as Any] }
                    }
                    let exact = find(now?["locals"], false)
                    let other = exact == nil ? SiblingTransfer.namedAtUse(
                        now?["locals"], storage: storage, firstUse: address(firstUse),
                        taken: storages(of: item["locals"], at: address(firstUse), except: storage)) : nil
                    var named: Any? = exact
                    if let other {
                        named = typed ? ["name": other["name"] as Any, "type": other["type"] as Any]
                                      : ["name": other["name"] as Any]
                    }
                    // The target's temporary has its hash once it is named.
                    let slot = exact != nil ? storage
                        : other?["storage"] as? String ?? SiblingTransfer.unnamedTemporary(storage) ?? storage
                    guard claimLocal(name, function: place, slot: slot, firstUse: firstUse, entry: entry,
                                     place: "\(place):\(key)") else { continue }
                    offer("local", place: "\(place):\(key)", source: value, previous: find(before?["locals"], true),
                          target: named, held: find(held?["locals"], false)) {
                        var body: [String: Any] = ["function": place, "storage": slot, "name": name]
                        if let firstUse { body["first_use"] = firstUse }
                        if let type = SiblingTransfer.reviewType(local["type"]) { body["type"] = type }
                        // No name was found there: the owner makes sure (§14.4 V9).
                        if named == nil { body["only_unnamed"] = true }
                        return Write(path: "rename/variable", body: body, what: "local", place: "\(place):\(key)")
                    }
                }
            }
            for pair in input.match.pairs where pair.status == .unpaired && !plan.unpaired.contains(pair.source) {
                plan.unpaired.append(pair.source)
            }
            for pair in input.match.pairs where pair.target != nil && !pair.existsInTarget {
                if let at = pair.target, !plan.created.contains(at) { plan.created.append(at) }
            }
            for pair in input.match.pairs where pair.status == .changed {
                if let at = pair.target, !plan.changed.contains(at) { plan.changed.append(at) }
            }
            plan.unpaired.sort()
            plan.created.sort()
            plan.changed.sort()
        }

        /// Whether a source address is a datum's, or inside one: the
        /// review's data, or a place the list's data pairs give.
        func isDatum(_ source: Int) -> Bool {
            if object(input.source, "data").keys.contains(where: { address($0) == source }) { return true }
            return places.pairList?.dataPlace(source) != nil
        }

        /// The storages of a function's source locals first used where `at` is in the target.
        func storages(of locals: Any?, at: Int?, except: String) -> Set<String> {
            Set((locals as? [[String: Any]] ?? []).compactMap { local in
                guard let storage = local["storage"] as? String, storage != except,
                      address(local["first_use"]).flatMap({ places.place($0) }) == at else { return nil }
                return storage
            })
        }

        /// Whether the target's local at `slot` and `firstUse` is this source
        /// local's alone. Two source locals on one target local: neither is
        /// the one, and what the first planned is taken back.
        mutating func claimLocal(_ name: String, function: String, slot: String, firstUse: String?, entry: Int,
                                 place: String) -> Bool {
            let claim = "\(function):\(slot)@\(firstUse ?? "")"
            guard let first = localClaims[claim] else {
                localClaims[claim] = (name, place)
                return true
            }
            if !first.name.isEmpty {
                if let count = countedLocals[first.place] { plan[keyPath: count] -= 1 }
                plan.writes.removeAll { $0.path == "rename/variable" && $0.place == first.place }
                plan.conflicts.removeAll { $0.what == "local" && $0.place == first.place }
                plan.unplaced.append(Unplaced(what: "local \(first.name)", source: hex(entry), reason: "ambiguous_local"))
                localClaims[claim] = ("", "")
            }
            plan.unplaced.append(Unplaced(what: "local \(name)", source: hex(entry), reason: "ambiguous_local"))
            return false
        }

        /// A local of a similar pair, carried by its names alone: to the
        /// target's local of the same storage. Where the list places the
        /// source's first use, the target's must be first used there — a
        /// first use elsewhere is another variable; where it does not, only
        /// a storage the source and the target each use for one local.
        mutating func similarLocal(_ local: [String: Any], name: String, storage: String, entry: Int, at: Int,
                                   sourceLocals: [[String: Any]],
                                   now: [String: Any]?, held: [String: Any]?, before: [String: Any]?) {
            let place = hex(at)
            if input.targetLocalsUnread.contains(at) {
                plan.unplaced.append(Unplaced(what: "local \(name)", source: hex(entry), reason: "locals_unread"))
                return
            }
            let mapped = address(local["first_use"]).flatMap { places.place($0) }
            func inTarget(_ slot: String) -> [[String: Any]] {
                (input.targetLocals[at] ?? []).filter { $0["storage"] as? String == slot && $0["nameable"] as? Bool != false }
            }
            // A temporary the target has not named has no hash yet: only its
            // first use tells it from the others.
            var slot = storage
            // One the target's review named is no longer among the unnamed.
            let other = inTarget(storage).isEmpty ? SiblingTransfer.namedAtUse(
                now?["locals"], storage: storage, firstUse: mapped,
                taken: storages(of: sourceLocals, at: mapped, except: storage)) : nil
            if let there = other?["storage"] as? String { slot = there }
            else if inTarget(storage).isEmpty, mapped != nil, let unnamed = SiblingTransfer.unnamedTemporary(storage) { slot = unnamed }
            let candidates = inTarget(slot)
            let uses = candidates.map { address($0["first_use"]) }
            let alone = sourceLocals.filter { $0["storage"] as? String == storage }.count == 1
            let chosen: Int??
            if other != nil { chosen = .some(mapped) }
            else if let mapped { chosen = uses.contains(mapped) ? .some(mapped) : nil }
            else if uses.count == 1, alone { chosen = .some(uses[0]) }
            else { chosen = nil }
            guard let firstUse = chosen else {
                plan.unplaced.append(Unplaced(what: "local \(name)", source: hex(entry), reason: "storage_differs"))
                return
            }
            let key = storage + "@" + (firstUse.map(hex) ?? "")
            guard claimLocal(name, function: place, slot: slot, firstUse: firstUse.map(hex), entry: entry,
                             place: "\(place):\(key)") else { return }
            // The type is the source board's guess at the target's value:
            // a name alone.
            let value: [String: Any] = ["name": name]
            let find = { (list: Any?) -> Any? in
                (list as? [[String: Any]])?.first {
                    $0["storage"] as? String == storage && address($0["first_use"]) == firstUse
                }.map { ["name": $0["name"] as Any] }
            }
            // The same local of the source's previous revision.
            let earlier = (before?["locals"] as? [[String: Any]])?.first {
                $0["storage"] as? String == storage && address($0["first_use"]) == address(local["first_use"])
            }.map { ["name": $0["name"] as Any] as Any }
            var named: Any? = find(now?["locals"])
            if named == nil, let other {
                named = ["name": other["name"] as Any]
            }
            offer("local", place: "\(place):\(key)", source: value, previous: earlier, target: named, held: find(held?["locals"])) {
                var body: [String: Any] = ["function": place, "storage": slot, "name": name]
                if let firstUse { body["first_use"] = hex(firstUse) }
                if named == nil { body["only_unnamed"] = true }
                return Write(path: "rename/variable", body: body, what: "local", place: "\(place):\(key)")
            }
        }

        mutating func data() {
            let previous = placed(object(input.previous, "data"), map: true)
            let target = placed(object(input.target, "data"), map: false)
            let held = placed(object(input.targetHeld, "data"), map: false)
            for (key, value) in object(input.source, "data") {
                guard let source = address(key), let item = value as? [String: Any],
                      let name = item["name"] as? String else { continue }
                guard let at = places.place(source) else { unplaced("datum \(name)", source); continue }
                let label = places.inBody(source)
                let place = hex(at)
                // A datum the source names without a type is compared on its
                // name: the target's type, its own or Ghidra's, is no difference.
                let named = { (value: Any?) -> Any? in
                    guard item["type"] == nil, let other = value as? [String: Any] else { return value }
                    return ["name": other["name"] as Any]
                }
                offer(label ? "label" : "datum", place: place, source: named(item) as Any, previous: named(previous[at]),
                      target: named(target[at]), held: named(held[at])) {
                    if label {
                        return Write(path: "rename/label", body: ["address": place, "name": name], what: "label", place: place)
                    }
                    var body: [String: Any] = ["address": place, "name": name]
                    if let type = item["type"] as? String { body["type"] = type }
                    return Write(path: "set/data", body: body, what: "datum", place: place)
                }
            }
        }

        mutating func equates() {
            let previous = placed(object(input.previous, "equates"), map: true)
            let target = placed(object(input.target, "equates"), map: false)
            let held = placed(object(input.targetHeld, "equates"), map: false)
            for (key, value) in object(input.source, "equates") {
                guard let source = address(key), var operands = value as? [String: Any] else { continue }
                // A name that is no C identifier (`<BAD EQUATE>`) is the
                // source's defect, placed or not: nothing to write, nothing to
                // retry, and named where it is to be fixed.
                for operand in operands.keys.sorted() {
                    guard let name = (operands[operand] as? [String: Any])?["name"] as? String,
                          !SiblingTransfer.isIdentifier(name) else { continue }
                    plan.unplaced.append(Unplaced(what: "equate \(name)", source: "\(hex(source))/\(operand)",
                                                  reason: "source_invalid"))
                    operands[operand] = nil
                }
                guard !operands.isEmpty else { continue }
                if namesOnly, places.inChangedBody(source) {
                    plan.unplaced.append(Unplaced(what: "equate", source: hex(source), reason: "names_only"))
                    continue
                }
                guard let at = places.place(source) else { unplaced("equate", source); continue }
                let place = hex(at)
                for (operand, equate) in operands {
                    guard let item = equate as? [String: Any], let index = Int(operand),
                          let name = item["name"] as? String else { continue }
                    // A name on the C's constant (operand -1) is listed by the
                    // operand that holds it once written: looked up by name.
                    // In the target, an equate of another name on that
                    // instruction is its own: a conflict, never written over.
                    let find = { (list: Any?, own: Bool) -> Any? in
                        guard let list = list as? [String: Any] else { return nil }
                        if let exact = list[operand] { return exact }
                        guard index < 0 else { return nil }
                        let sorted = list.keys.sorted().compactMap { list[$0] }
                        return sorted.first { ($0 as? [String: Any])?["name"] as? String == name } ?? (own ? sorted.first : nil)
                    }
                    offer("equate", place: "\(place)/\(operand)", source: item,
                          previous: find(previous[at], false), target: find(target[at], true), held: find(held[at], true)) {
                        var body: [String: Any] = ["address": place, "operand": index, "name": name]
                        if let owner = item["enum"] as? String { body["enum"] = owner }
                        if let number = item["value"] as? String { body["value"] = number }
                        return Write(path: "set/equate", body: body, what: "equate", place: "\(place)/\(operand)")
                    }
                }
            }
        }

        /// The plate a changed function gets in place of its review's comments.
        static func changedNote(_ carriedFrom: String) -> String {
            carriedFrom + ". The function changed in this build: check it. Its comments were not copied."
        }

        static func similarNote(_ carriedFrom: String) -> String {
            carriedFrom + " as a similar function: check it."
        }

        mutating func comments() {
            func keyed(_ list: [[String: Any]], map: Bool) -> [String: String] {
                var out: [String: String] = [:]
                for item in list {
                    guard let at = address(item["address"]), let kind = item["kind"] as? String,
                          let text = item["text"] as? String else { continue }
                    guard let place = map ? places.place(at) : at else { continue }
                    out[hex(place) + "/" + kind] = text
                }
                return out
            }
            let previous = keyed(array(input.previous, "comments"), map: true)
            let target = keyed(array(input.target, "comments"), map: false)
            let held = keyed(array(input.targetHeld, "comments"), map: false)
            let changed = input.match.pairs.filter { $0.status == .changed }
            let changedSources = Set(changed.map(\.source))
            for item in array(input.source, "comments") {
                guard let source = address(item["address"]), let kind = item["kind"] as? String,
                      let text = item["text"] as? String else { continue }
                // A changed function's comments, its entry's too, stay behind.
                if namesOnly, places.inChangedBody(source) {
                    plan.unplaced.append(Unplaced(what: "\(kind) comment", source: hex(source), reason: "names_only"))
                    continue
                }
                // A datum's comment says what it is on the source's board: by
                // names, a datum carries its name and type alone.
                if namesOnly, !places.inBody(source), isDatum(source) {
                    plan.unplaced.append(Unplaced(what: "data \(kind) comment", source: hex(source), reason: "names_only"))
                    continue
                }
                if changedSources.contains(source) { unplaced("\(kind) comment", source, changed: true); continue }
                guard let at = places.place(source) else { unplaced("\(kind) comment", source); continue }
                let place = hex(at)
                let key = place + "/" + kind
                let conflicts = plan.conflicts.count
                // The addresses it names are written as they are here; the
                // previous run's text is compared the same way, and a text an
                // earlier run wrote before addresses were placed is its own.
                let placed = placedText(text)
                let before = previous[key].map { placedText($0).text }
                let earlier = target[key] != nil && target[key] == previous[key] ? previous[key] : before
                offer("\(kind) comment", place: place, source: placed.text, previous: earlier, target: target[key],
                      held: held[key]) {
                    Write(path: "set/comment", body: ["address": place, "kind": kind, "text": placed.text],
                          what: "\(kind) comment", place: place)
                }
                // Carried now or before, it still names an address of the
                // source's that has no single place here.
                if plan.conflicts.count == conflicts, placed.left { plan.addressComments.append(place) }
                if plan.conflicts.count == conflicts, !placed.numbers.isEmpty {
                    plan.numbersLeft.append((key, placed.numbers))
                }
                if plan.conflicts.count == conflicts, !placed.changes.isEmpty {
                    plan.placedAddresses.append((place, placed.changes))
                }
            }
            // Its plate is the note alone; between firmwares, the note and
            // then the source's plate.
            func plate(_ document: [String: Any]?, _ at: Int) -> String? {
                array(document, "comments").first {
                    address($0["address"]) == at && $0["kind"] as? String == "plate"
                }?["text"] as? String
            }
            // Carried by its names alone, a similar pair gets no plate: the
            // reviewer reads the source beside it (`sibling` in the function).
            for pair in changed where !namesOnly {
                guard let at = pair.target else { continue }
                let place = hex(at)
                var note = Self.changedNote(input.carriedFrom)
                var earlier = input.previousCarriedFrom.map(Self.changedNote)
                var numbers: [String] = []
                if input.pairs != nil {
                    note = Self.similarNote(input.carriedFrom)
                    if let text = plate(input.source, pair.source) {
                        let placed = placedText(text)
                        note += "\n\n" + placed.text
                        numbers = placed.numbers
                    }
                    earlier = input.previousCarriedFrom.map { from in
                        Self.similarNote(from) + (plate(input.previous, pair.source).map { "\n\n" + placedText($0).text } ?? "")
                    }
                }
                let conflicts = plan.conflicts.count
                defer {
                    if plan.conflicts.count == conflicts, !numbers.isEmpty { plan.numbersLeft.append((place + "/plate", numbers)) }
                }
                offer("plate comment", place: place, source: note, previous: earlier,
                      target: target[place + "/plate"]) {
                    Write(path: "set/comment", body: ["address": place, "kind": "plate", "text": note],
                          what: "plate comment", place: place)
                }
            }
        }

        /// Whether the text names an address of the image the shift moved.
        /// The text with every address the shift moved written as its place
        /// here — `0x…`, and Ghidra's `FUN_…`/`DAT_…`/`LAB_…` names — when
        /// the source's review knows it as an address: a function, a datum, a
        /// label, a commented or equated instruction. Any other number in the
        /// image's range may be a mask or a size, and is left. `changes` says
        /// what was written; `left` that a known address had no single place,
        /// or a number may have been one, and still reads as the source's;
        /// `numbers` those that may name another space's place (`sharedNumbers`).
        func placedText(_ text: String) -> (text: String, left: Bool, changes: [String], numbers: [String]) {
            guard let pattern = try? NSRegularExpression(
                pattern: "(0[xX]|\\b(?:FUN|DAT|LAB|PTR|SUB)_(?:ram_)?)([0-9A-Fa-f]{1,8})\\b") else { return (text, false, [], []) }
            var out = text, left = false
            var numbers: [(at: Int, text: String)] = []
            var changes: [String] = []
            // Of a chip with several spaces, a name Ghidra made with its
            // space in it (`FUN_CODE_a92c`, `FUN_BANK2__8ae0`) is not placed.
            if codeIsSaid, let spaced = try? NSRegularExpression(
                pattern: "\\b(?:FUN|DAT|LAB|PTR|SUB)_(?:CODE_|EXTMEM_|BANK[0-9]+__)[0-9A-Fa-f]+\\b") {
                for match in spaced.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    if let range = Range(match.range, in: text) { numbers.append((match.range.location, String(text[range]))) }
                }
            }
            let matches = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches.reversed() {
                guard let whole = Range(match.range, in: out), let prefix = Range(match.range(at: 1), in: out),
                      let digits = Range(match.range(at: 2), in: out),
                      let value = Int(out[digits], radix: 16) else { continue }
                let said = codeIsSaid && out[prefix].hasPrefix("0") && saysCode(out[..<whole.lowerBound], value)
                // A shorter one is a mask or a size, unless XDATA's data pairs
                // send the byte of that number elsewhere.
                let there = value + (input.pairs?.sharedBase ?? 0)
                let movedXDATA = codeIsSaid && there != value && out[digits].count >= 3
                    && places.pairList?.dataPlace(there).map { $0 != there } == true
                    && sharedNumbers.contains { $0.contains(value) }
                guard said || movedXDATA || (value >= 0x1000 && out[digits].count >= 4),
                      input.pairs != nil || value < input.imageSize else { continue }
                let moved = places.moved(value)
                // Between firmwares a place inside a paired datum is known
                // as an address too: the list says what is there.
                let known = said || knownAddresses.contains(value)
                    || places.pairList?.dataPlace(value) != nil || places.points?[value] != nil
                // A bare number that code and another space share is code's
                // only where the text says so. One the pairs would change,
                // as code or as XDATA, is the reader's to settle.
                if out[prefix].hasPrefix("0"), !said, sharedNumbers.contains(where: { $0.contains(value) }) {
                    if movedXDATA || (value >= 0x1000 && known && places.placeReference(value) != value) {
                        numbers.append((match.range.location, String(out[whole])))
                    }
                    continue
                }
                // A word after a link's address would break the link.
                if said, places.placeReference(value) == nil, out[..<whole.lowerBound].hasSuffix("](") {
                    numbers.append((match.range.location, String(out[whole])))
                    continue
                }
                guard known, let place = places.placeReference(value) else {
                    if moved { left = true }
                    // Between firmwares the source's address says whose it
                    // is: one the review knows, or a number of five significant
                    // digits in the source's image or RAM (a shorter one, or one
                    // outside them, may be a mask or a magic), unless the board
                    // is named beside it.
                    if moved, let label = input.sourceLabel, out[prefix].hasPrefix("0"),
                       known || (value >= 0x10000 && input.sourceSpaces.contains { $0.contains(value) }) {
                        // The board named right beside it in the text as written.
                        let original = Range(match.range, in: text)!
                        let from: String.Index = text.index(original.lowerBound, offsetBy: -16, limitedBy: text.startIndex)
                            ?? text.startIndex
                        let to: String.Index = text.index(original.upperBound, offsetBy: 16, limitedBy: text.endIndex)
                            ?? text.endIndex
                        let near = String(text[from..<to])
                        if !near.contains(label) {
                            let before = String(out[whole])
                            out.replaceSubrange(whole, with: before + " (" + label + ")")
                            changes.insert("\(before) → \(before) (\(label))", at: 0)
                        }
                    }
                    continue
                }
                guard place != value else { continue }
                // Ghidra writes its names' hex in lower case; a 0x number keeps its own.
                let lower = !out[prefix].hasPrefix("0") || out[digits].contains { $0.isLowercase }
                var written = String(place, radix: 16)
                written = lower ? written : written.uppercased()
                if written.count < out[digits].count { written = String(repeating: "0", count: out[digits].count - written.count) + written }
                let before = String(out[whole])
                let after = String(out[prefix]) + written
                out.replaceSubrange(whole, with: after)
                changes.insert("\(before) → \(after)", at: 0)
            }
            return (out, left, changes, numbers.sorted { $0.at < $1.at }.map(\.text))
        }

        /// Whether what stands before a number says it is the code's: the
        /// word `CODE`, a link's bracket, the name of the function there
        /// and an opening bracket, or the call of a Keil helper, as the pass
        /// writes it (`?C?CCASE at 0xE028`, `operand of the call at 0xE028`).
        func saysCode(_ before: Substring, _ value: Int) -> Bool {
            if before.hasSuffix("](") || before.range(of: "(?:\\?C\\?[A-Z0-9]+|operand of the call) at $", options: .regularExpression) != nil { return true }
            return (["CODE "] + (functionNames[value].map { [$0 + " (", $0 + "("] } ?? [])).contains { mark in
                before.hasSuffix(mark)
                    && before.dropLast(mark.count).last.map { !($0.isLetter || $0.isNumber || $0 == "_") } ?? true
            }
        }

        /// Each address in `values` placed; nil when one cannot be.
        func placedList(_ values: Any?) -> [String]? {
            guard let list = values as? [Any] else { return [] }
            var out: [String] = []
            for value in list {
                guard let at = address(value), let place = places.placeReference(at) else { return nil }
                out.append(hex(place))
            }
            return out
        }

        mutating func groups() {
            func mapped(_ group: [String: Any], what: String) -> [String: Any]? {
                var out = group
                for kind in ["functions", "variables"] where group[kind] != nil {
                    guard let list = placedList(group[kind]) else { return nil }
                    out[kind] = list
                }
                return out
            }
            let target = Dictionary(array(input.target, "groups").compactMap { g in (g["name"] as? String).map { ($0, g) } },
                                    uniquingKeysWith: { a, _ in a })
            let previous = Dictionary(array(input.previous, "groups").compactMap { g in
                (g["name"] as? String).flatMap { name in mapped(g, what: name).map { (name, $0) } }
            }, uniquingKeysWith: { a, _ in a })
            for group in array(input.source, "groups") {
                guard let name = group["name"] as? String else { continue }
                guard let value = mapped(group, what: name) else {
                    plan.unplaced.append(Unplaced(what: "group \(name)", source: name))
                    continue
                }
                offer("group", place: name, source: value, previous: previous[name], target: target[name]) {
                    var body: [String: Any] = ["name": name]
                    for key in ["description", "functions", "variables", "types"] {
                        if let field = value[key] { body[key] = field }
                    }
                    return Write(path: "set/group", body: body, what: "group", place: name)
                }
            }
        }

        /// A record's rows with their addresses placed; nil when one cannot be.
        func mappedRows(_ rows: Any?, columns: Set<String>) -> [Any]? {
            guard let rows = rows as? [Any] else { return [] }
            var out: [Any] = []
            for row in rows {
                guard let row = row as? [String: Any] else { out.append(row); continue }
                var placed = row
                for (key, value) in row {
                    if columns.contains(key) {
                        if value is [Any] {
                            guard let list = placedList(value) else { return nil }
                            placed[key] = list
                        } else if let at = address(value) {
                            guard let place = places.placeReference(at) else { return nil }
                            placed[key] = value is String ? hex(place) : place as Any
                        }
                    } else if value is [[String: Any]] {
                        guard let inner = mappedRows(value, columns: columns) else { return nil }
                        placed[key] = inner
                    }
                }
                out.append(placed)
            }
            return out
        }

        /// Between firmwares a record carries row by row: a row whose key has
        /// a place here is added by its key, as an inference; one the target
        /// holds otherwise is a conflict. A record of the board's wiring
        /// (`board`) is not carried, and the record's own words — status,
        /// note — stay the target's. Records a column refers to go first.
        mutating func recordRows() {
            let source = object(input.source, "records")
            let previous = object(input.previous, "records")
            let target = object(input.target, "records")
            for id in SiblingTransfer.recordOrder(input.recordShapes, ids: Array(source.keys)) {
                guard let shape = input.recordShapes[id], !shape.board, !shape.key.isEmpty else { continue }
                func rows(_ record: Any?) -> [[String: Any]] {
                    (record as? [String: Any])?["rows"] as? [[String: Any]] ?? []
                }
                var before: [String: [String: Any]] = [:]
                for row in rows(previous[id]) {
                    var ignored = 0, unsaid: [String] = []
                    if let placed = placedPairRow(row, shape, dropped: &ignored, numbers: &unsaid) { before[key(placed, shape.key)] = placed }
                }
                var now: [String: [String: Any]] = [:]
                for row in rows(target[id]) { now[key(row, shape.key)] = shape.bare(row) }
                for row in rows(source[id]) {
                    var dropped = 0, numbers: [String] = []
                    guard let placed = placedPairRow(row, shape, dropped: &dropped, numbers: &numbers) else {
                        plan.unplaced.append(Unplaced(what: "record \(id) row \(key(row, shape.key))", source: id))
                        continue
                    }
                    let name = key(placed, shape.key)
                    let written = plan.writes.count, conflicts = plan.conflicts.count
                    offer("record row", place: "\(id)/\(name)", source: RecordShape.said(placed)!,
                          previous: RecordShape.said(before[name]), target: RecordShape.said(now[name])) {
                        Write(path: "set/record", body: ["record": id, "upsert": [placed]], what: "record row",
                              place: "\(id)/\(name)")
                    }
                    if plan.writes.count > written { plan.droppedListItems += dropped }
                    if plan.conflicts.count == conflicts, !numbers.isEmpty { plan.numbersLeft.append(("\(id)/\(name)", numbers)) }
                }
            }
        }

        /// A row's key, its numbers written one way whether the row holds
        /// them as numbers or as hex text.
        func key(_ row: [String: Any], _ keys: [String]) -> String {
            keys.map { column -> String in
                let value = row[column]
                if let text = value as? String {
                    guard text.hasPrefix("0x") || text.hasPrefix("0X"), let number = SiblingTransfer.address(text) else { return text }
                    return hex(number)
                }
                if value is Bool { return SiblingTransfer.text(value) }
                if let number = SiblingTransfer.address(value) { return hex(number) }
                return SiblingTransfer.text(value)
            }.joined(separator: "/")
        }

        /// A row placed here: its computed columns left for the owner to
        /// work out, an offset into a base placed as the address it is, its
        /// code and data placed, a list's items without a place left out
        /// (counted in `dropped`), a reference to another record's offset
        /// placed the same way, its words' addresses written as here, and
        /// its confidence an inference. Nil when the key, or a single
        /// address, has no place.
        func placedPairRow(_ row: [String: Any], _ shape: RecordShape, dropped: inout Int,
                           numbers: inout [String]) -> [String: Any]? {
            var placed = shape.bare(row)
            for (column, value) in placed {
                if let base = shape.offsets[column] {
                    guard let offset = SiblingTransfer.address(value), let at = places.place(base + offset), at >= base,
                          at - base <= shape.offsetLimits[column, default: Int.max] else { return nil }
                    placed[column] = value is String ? hex(at - base) : (at - base) as Any
                } else if let referred = shape.refs[column] {
                    guard let base = input.recordShapes[referred]?.offsets.values.first, let list = value as? [Any] else { continue }
                    var kept: [Any] = []
                    for item in list {
                        let limit = input.recordShapes[referred]?.offsetLimits.values.first ?? Int.max
                        if let offset = SiblingTransfer.address(item), let at = places.place(base + offset), at >= base,
                           at - base <= limit {
                            kept.append(item is String ? hex(at - base) : (at - base) as Any)
                        } else { dropped += 1 }
                    }
                    placed[column] = kept
                } else if shape.ownSpace.contains(column) {
                    // The number alone does not say it is no code address.
                    if let at = address(value), knownAddresses.contains(at), places.placeReference(at) != at { numbers.append(hex(at)) }
                } else if shape.addresses.contains(column) {
                    if let list = value as? [Any] {
                        var kept: [Any] = []
                        for item in list {
                            if let at = address(item), let place = places.placeReference(at) {
                                kept.append(item is String ? hex(place) : place as Any)
                            } else { dropped += 1 }
                        }
                        placed[column] = kept
                    } else if let at = address(value) {
                        guard let place = places.placeReference(at) else { return nil }
                        placed[column] = value is String ? hex(place) : place as Any
                    }
                } else if let text = value as? String {
                    let words = placedText(text)
                    placed[column] = words.text
                    numbers += words.numbers
                }
            }
            placed["confidence"] = "inference"
            return placed
        }

        mutating func records() {
            func mapped(_ id: String, _ record: Any?) -> [String: Any]? {
                guard var record = record as? [String: Any] else { return nil }
                // What the owner works out itself is not written, and is no
                // difference either.
                if let shape = input.recordShapes[id], let rows = record["rows"] as? [[String: Any]] {
                    record["rows"] = rows.map(shape.bare)
                }
                guard let rows = mappedRows(record["rows"], columns: input.addressColumns[id] ?? []) else { return nil }
                if record["rows"] != nil { record["rows"] = rows }
                return record
            }
            let source = object(input.source, "records")
            let previous = object(input.previous, "records")
            let target = object(input.target, "records")
            for id in source.keys.sorted() {
                guard let value = mapped(id, source[id]) else {
                    plan.unplaced.append(Unplaced(what: "record \(id)", source: id))
                    continue
                }
                let before = mapped(id, previous[id])
                var now = target[id]
                if var held = now as? [String: Any], let rows = held["rows"] as? [[String: Any]],
                   let shape = input.recordShapes[id] {
                    held["rows"] = rows.map(shape.bare)
                    now = held
                }
                offer("record", place: id, source: value, previous: before, target: now) {
                    var body: [String: Any] = ["record": id]
                    for key in ["status", "note", "not_checked", "branch_notes", "rows"] {
                        if let field = value[key], !(field is NSNull) { body[key] = field }
                    }
                    return Write(path: "set/record", body: body, what: "record", place: id)
                }
            }
        }

        mutating func interfaces() {
            func mapped(_ record: Any?) -> [String: Any]? {
                guard let record = record as? [String: Any] else { return nil }
                var out: [String: Any] = [:]
                for (list, entries) in record {
                    var placedEntries: [Any] = []
                    for entry in entries as? [Any] ?? [] {
                        guard var item = entry as? [String: Any] else { placedEntries.append(entry); continue }
                        for key in ["address", "callback"] {
                            guard let value = item[key], let at = address(value) else { continue }
                            guard let place = places.placeReference(at) else { return nil }
                            item[key] = hex(place)
                        }
                        placedEntries.append(item)
                    }
                    out[list] = placedEntries
                }
                return out
            }
            guard let source = input.source["interfaces"] else { return }
            guard let value = mapped(source) else {
                plan.unplaced.append(Unplaced(what: "interfaces", source: "module"))
                return
            }
            let before = mapped(input.previous?["interfaces"])
            offer("interfaces", place: "module", source: value, previous: before,
                  target: input.target["interfaces"]) {
                Write(path: "set/interfaces", body: value, what: "interfaces", place: "module")
            }
        }

        mutating func origin() {
            guard let source = input.source["origin"] else { return }
            offer("origin", place: "module", source: source, previous: input.previous?["origin"],
                  target: input.target["origin"]) {
                Write(path: "set/description", body: ["origin": source], what: "origin", place: "module")
            }
        }

        /// The description's links into the code, `[Name](0x…)`, placed;
        /// a link that cannot be placed is left as it was.
        func placedLinks(_ text: String) -> String {
            guard let pattern = try? NSRegularExpression(pattern: "\\]\\((0[xX][0-9A-Fa-f]+)\\)") else { return text }
            var out = text
            let matches = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches.reversed() {
                guard let range = Range(match.range(at: 1), in: out), let at = address(String(out[range])),
                      let place = places.place(at) else { continue }
                out.replaceSubrange(range, with: hex(place))
            }
            return out
        }

        mutating func description() {
            let line = input.carriedFrom + "."
            let earlierLine = input.previousCarriedFrom.map { $0 + "." }
            if input.pairs == nil, let source = input.sourceDescription, !source.isEmpty {
                let placed = SiblingTransfer.withStatusLine(placedLinks(source), line)
                let previous = input.previousDescription.flatMap { text in
                    earlierLine.map { SiblingTransfer.withStatusLine(placedLinks(text), $0) }
                }
                let target = input.targetDescription.flatMap { $0.isEmpty ? nil : $0 }
                let before = plan.writes.count
                // Unchanged since the previous run: only the line moves on.
                if !(input.previous != nil && SiblingTransfer.equal(previous, target)
                     && input.previousDescription == source) {
                    offer("description", place: "module", source: placed, previous: previous, target: target) {
                        Write(path: "set/description", body: ["text": placed], what: "description", place: "module")
                    }
                }
                if plan.writes.count > before { return }
            }
            // The target's description, its own or carried before, says where
            // the review came from now.
            if let target = input.targetDescription, !target.isEmpty, !target.contains(line) {
                plan.writes.append(Write(path: "set/description",
                                         body: ["text": SiblingTransfer.withStatusLine(target, line, replacing: earlierLine)],
                                         what: "description: review status", place: "module"))
            }
        }
    }

    /// The text with `line` in its `## Review status` section — a section
    /// added at the end when it has none; a line it already holds once; in
    /// place of `replacing`, the line an earlier carry wrote, when it is there.
    public static func withStatusLine(_ text: String, _ line: String, replacing earlier: String? = nil) -> String {
        if text.contains(line) {
            guard let earlier, text.contains(earlier) else { return text }
            return text.components(separatedBy: "\n").filter { $0.trimmingCharacters(in: .whitespaces) != earlier }
                .joined(separator: "\n")
        }
        if let earlier, text.contains(earlier) { return text.replacingOccurrences(of: earlier, with: line) }
        var lines = text.components(separatedBy: "\n")
        guard let heading = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## Review status" }) else {
            var out = text
            while out.hasSuffix("\n") { out.removeLast() }
            return out + "\n\n## Review status\n\n" + line + "\n"
        }
        var end = lines[(heading + 1)...].firstIndex { $0.hasPrefix("## ") } ?? lines.count
        while end > heading + 1, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
        lines.insert(contentsOf: ["", line], at: end)
        return lines.joined(separator: "\n")
    }
}
