import Foundation

// Which registry entry a function is (`Design/TOOL_CONTRACTS.md`, §7.2): the
// one rule every tool, the publish and the store ask. It reads facts and the
// registry and nothing else, so the same two give the same answer everywhere.

/// What one reading of the program says of a function.
public struct FunctionFacts: Equatable, Sendable {
    /// A call, or a jump to another function's entry.
    public struct Call: Equatable, Sendable {
        /// The calling instruction's number in the body, from 0: where the same
        /// body in another module makes the same call.
        public var place: Int
        /// The callee, a thunk replaced by its last target.
        public var to: UInt64

        public init(place: Int, to: UInt64) {
            self.place = place
            self.to = to
        }
    }

    /// The digest of what the body's data references point at.
    public enum ReferenceBytes: Equatable, Sendable {
        /// The reading did not say.
        case unknown
        /// The body has no such reference: other than an entry that has some.
        case none
        case digest(String)
    }

    public var address: UInt64
    public var name: String
    /// A thunk or an external function: it has no entry.
    public var standsForAnother: Bool
    /// `LibraryBody.key`; nil for a function with no code to hash.
    public var body: String?
    /// A short body's instructions with their displacements masked (`LibraryShortShape`).
    public var shortShape: String?
    public var referenceBytes: ReferenceBytes
    /// Nil when the reading did not say, as an export of an older build.
    public var globals: [LibraryGlobal]?
    /// Nil when the reading holds no instructions, as a stored link: then what
    /// the function calls takes no entry from it.
    public var calls: [Call]?
    /// The entry the project says the function is linked to.
    public var mark: String?
    public var declined: Set<String>
    /// Entries of the body's shape whose every other constant here is an assert
    /// routine's code: this body is a variant of them (§7.3).
    public var variantOf: Set<String>

    public init(address: UInt64, name: String = "", standsForAnother: Bool = false, body: String? = nil,
                shortShape: String? = nil, referenceBytes: ReferenceBytes = .unknown, globals: [LibraryGlobal]? = nil,
                calls: [Call]? = [], mark: String? = nil, declined: Set<String> = [], variantOf: Set<String> = []) {
        self.address = address
        self.name = name
        self.standsForAnother = standsForAnother
        self.body = body
        self.shortShape = shortShape
        self.referenceBytes = referenceBytes
        self.globals = globals
        self.calls = calls
        self.mark = mark
        self.declined = declined
        self.variantOf = variantOf
    }
}

/// What an entry's body calls, as far as the registry knows.
public enum LibraryCalls: Equatable, Sendable {
    /// By the number of the calling instruction: the entry's code says it.
    case placed([Int: Set<String>])
    /// The callees without their places: an entry with no code.
    case listed(Set<String>)
    case unknown
}

public struct LibraryIdentity: Equatable, Sendable {
    /// Why an entry is not the function's.
    public enum Reason: Equatable, Sendable {
        /// No entry of that number holds this body.
        case otherBody
        case takenOut
        case otherLanguage
        case declined
        case referenceBytes
        case global(String)
        /// The entry calls `wanted` at `place`; the function calls `to` there, or nothing.
        case call(place: Int?, wanted: String, to: UInt64?)
        /// The function's mark names another entry the facts allow.
        case markedOther
    }

    public enum Answer: Equatable, Sendable {
        case entry(String)
        /// One is left, and the callee at the address is still open: several
        /// entries, or one no review has bound yet (a short body, unknown calls).
        case waits(String, callee: UInt64)
        case several([String])
        /// A short body: the bytes agree, and only a review says which it is.
        case shortBody([String])
        /// One is left, and the registry does not know what it calls.
        case callsUnknown(String)
        case none
    }

    public var answer: Answer
    /// The entries that went out, each with the fact that took it.
    public var out: [String: Reason]
    /// Why the function's mark does not hold; nil when it does or there is none.
    public var refuted: Reason?
}

extension LibraryIndex {
    /// The processor and size of a program's language, as entries are kept
    /// apart by them: `x86:32`, `x86:64`, `NDS32:32`, `8051:16`.
    public static func languageGroup(_ language: String) -> String? {
        let parts = language.split(separator: ":")
        return parts.count > 2 ? "\(parts[0]):\(parts[2])" : nil
    }

    /// The entries made from modules of another language than `group`: the same
    /// bytes are then other registers and another convention (`CpuPause`,
    /// `AsmReadCr0`). One whose modules' language is not known is not counted.
    /// An ITE chip's routine is foreign to another maker's image of the same
    /// core: the address in it is another register there (§18 W13).
    public func foreign(to group: String?, groups: [SHA256Digest: String], ecFamily: String? = nil) -> Set<String> {
        let ites = ecFamily.map { !Self.takes(kind: "ite", ecFamily: $0) } ?? false
            ? Set(entries.filter { $0.value.kind == "ite" }.keys) : []
        guard let group else { return ites }
        return ites.union(entries.filter { _, entry in
            (entry.language ?? ([entry.source.module] + entry.variants.map(\.module)).lazy.compactMap { groups[$0] }.first)
                .map { $0 != group } ?? false
        }.keys)
    }

    /// Whether an EC module of `ecFamily` may hold a function of `kind`.
    public static func takes(kind: String, ecFamily: String) -> Bool {
        kind != "ite" || ecFamily.hasPrefix("ite-")
    }

    /// The entry of every function (§7.2). `calls` gives what an entry's body
    /// calls, `shortShapes` the entries of a masked short shape, `foreign` the
    /// entries of another language.
    public func identify(_ functions: [FunctionFacts], shortShapes: [String: [String]] = [:],
                         foreign: Set<String> = [],
                         calls: (_ entry: String, _ body: String) -> LibraryCalls) -> [UInt64: LibraryIdentity] {
        var rule = IdentityRule(index: self, functions: functions)
        rule.start(shortShapes: shortShapes, foreign: foreign, calls: calls)
        rule.settle()
        rule.applyMarks()
        rule.settle()
        return rule.answers()
    }

    /// What the body `key` of entry `id` calls: its code's word by place, else
    /// the callees its variant records.
    public func calls(ofEntry id: String, body key: String, object: (SHA256Digest) throws -> Data) -> LibraryCalls {
        let held = variant(ofEntry: id, body: key) ?? entries[id]?.variants.first
        if let placed = held?.code.flatMap({ try? object($0) }).flatMap({ LibraryCode.placedCallees(code: $0) }) {
            return .placed(placed)
        }
        return callees(ofEntry: id, body: key, object: object).map { .listed(Set($0)) } ?? .unknown
    }
}

private struct IdentityRule {
    let index: LibraryIndex
    let functions: [UInt64: FunctionFacts]
    let order: [UInt64]
    var possible: [UInt64: Set<String>] = [:]
    var out: [UInt64: [String: LibraryIdentity.Reason]] = [:]
    var wanted: [UInt64: [String: LibraryCalls]] = [:]
    var callers: [UInt64: Set<UInt64>] = [:]

    init(index: LibraryIndex, functions: [FunctionFacts]) {
        self.index = index
        self.functions = Dictionary(functions.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
        order = self.functions.keys.sorted()
    }

    mutating func start(shortShapes: [String: [String]], foreign: Set<String>,
                        calls: (String, String) -> LibraryCalls) {
        var ofShape: [String: [String]] = [:]
        for (id, entry) in index.entries {
            for variant in entry.variants where variant.body.isShort { ofShape[variant.body.shape, default: []].append(id) }
        }
        for at in order {
            guard let function = functions[at], !function.standsForAnother, let body = function.body else { continue }
            for call in function.calls ?? [] { callers[call.to, default: []].insert(at) }
            var set = Set(index.holders(of: body)).union(function.variantOf)
            if LibraryBody.isShort(key: body) {
                set.formUnion(ofShape[LibraryIndex.shape(ofKey: body)] ?? [])
                set.formUnion(function.shortShape.flatMap { shortShapes[$0] } ?? [])
            }
            for id in set.sorted() {
                if let why = refusal(id, function, body: body, foreign: foreign) {
                    set.remove(id)
                    out[at, default: [:]][id] = why
                } else {
                    wanted[at, default: [:]][id] = calls(id, body)
                }
            }
            possible[at] = set
        }
    }

    private func refusal(_ id: String, _ function: FunctionFacts, body: String,
                         foreign: Set<String>) -> LibraryIdentity.Reason? {
        if index.entries[id] == nil { return .takenOut }
        if foreign.contains(id) { return .otherLanguage }
        if function.declined.contains(id) { return .declined }
        let differ = switch function.referenceBytes {
        case .unknown: false
        case .none: index.bytesDiffer(id: id, body: body, referenceBytes: nil)
        case .digest(let here): index.bytesDiffer(id: id, body: body, referenceBytes: here)
        }
        if differ { return .referenceBytes }
        // A reading that says nothing of its globals leaves an entry that names
        // one in doubt, and doubt stays the module's.
        return index.globalsDiffer(id: id, body: body, globals: function.globals).map { .global($0) }
    }

    /// Takes out every entry that calls something else, until none goes: an
    /// entry gone from a callee is looked at again in its callers.
    mutating func settle() {
        var waiting = Set(order)
        while let at = waiting.min() {
            waiting.remove(at)
            var gone = false
            for id in (possible[at] ?? []).sorted() {
                guard let why = otherCall(at, id) else { continue }
                possible[at]?.remove(id)
                out[at, default: [:]][id] = why
                gone = true
            }
            if gone { waiting.formUnion(callers[at] ?? []) }
        }
    }

    private func agrees(_ callee: String, at to: UInt64, caller: UInt64, as id: String) -> Bool {
        callee == id && to == caller || (possible[to] ?? []).contains(callee)
    }

    private func otherCall(_ at: UInt64, _ id: String) -> LibraryIdentity.Reason? {
        guard let calls = functions[at]?.calls else { return nil }
        switch wanted[at]?[id] ?? .unknown {
        case .unknown:
            return nil
        case .placed(let places):
            for place in places.keys.sorted() {
                let here = calls.filter { $0.place == place }
                for callee in (places[place] ?? []).sorted()
                where !here.contains(where: { agrees(callee, at: $0.to, caller: at, as: id) }) {
                    return .call(place: place, wanted: callee, to: here.first?.to)
                }
            }
            return nil
        case .listed(let callees):
            for callee in callees.sorted()
            where !calls.contains(where: { agrees(callee, at: $0.to, caller: at, as: id) }) {
                return .call(place: nil, wanted: callee, to: nil)
            }
            return nil
        }
    }

    /// All at once, each to the set the facts left: a mark chooses among the
    /// entries the facts allow, and the order of functions says nothing.
    mutating func applyMarks() {
        for at in order {
            guard let mark = functions[at]?.mark, let set = possible[at], set.contains(mark) else { continue }
            for id in set where id != mark { out[at, default: [:]][id] = .markedOther }
            possible[at] = [mark]
        }
    }

    func answers() -> [UInt64: LibraryIdentity] {
        var answers: [UInt64: LibraryIdentity] = [:]
        for at in order {
            guard let function = functions[at] else { continue }
            let set = (possible[at] ?? []).sorted()
            var refuted: LibraryIdentity.Reason?
            if let mark = function.mark, !set.contains(mark) {
                refuted = out[at]?[mark] ?? (index.entries[mark] == nil ? .takenOut : .otherBody)
            }
            answers[at] = LibraryIdentity(answer: answer(function, set), out: out[at] ?? [:], refuted: refuted)
        }
        return answers
    }

    private func answer(_ function: FunctionFacts, _ set: [String]) -> LibraryIdentity.Answer {
        guard let only = set.first else { return .none }
        let marked = function.mark == only && set.count == 1
        if !marked, LibraryBody.isShort(key: function.body ?? "") { return .shortBody(set) }
        guard set.count == 1 else { return .several(set) }
        if !marked, wanted[function.address]?[only] ?? .unknown == .unknown { return .callsUnknown(only) }
        return undecidedCallee(of: function.address).map { .waits(only, callee: $0) } ?? .entry(only)
    }

    /// The nearest function reached through registry calls that a review has
    /// yet to settle: several entries, or one that only a mark binds. Its
    /// choice could refute the caller, whose link would lead to a function
    /// the module holds as its own.
    private func undecidedCallee(of start: UInt64) -> UInt64? {
        var seen: Set<UInt64> = [start], level = [start]
        while !level.isEmpty {
            var next: Set<UInt64> = []
            for at in level {
                for to in registryCallees(of: at) where seen.insert(to).inserted { next.insert(to) }
            }
            level = next.sorted()
            if let open = level.first(where: isOpen) { return open }
        }
        return nil
    }

    private func isOpen(_ at: UInt64) -> Bool {
        guard let set = possible[at], let only = set.first else { return false }
        if set.count > 1 { return true }
        guard let function = functions[at], function.mark != only else { return false }
        return LibraryBody.isShort(key: function.body ?? "") || wanted[at]?[only] ?? .unknown == .unknown
    }

    private func registryCallees(of at: UInt64) -> Set<UInt64> {
        guard let calls = functions[at]?.calls else { return [] }
        var reached: Set<UInt64> = []
        for id in possible[at] ?? [] {
            switch wanted[at]?[id] ?? .unknown {
            case .unknown: continue
            case .placed(let places):
                reached.formUnion(calls.filter { places[$0.place] != nil }.map(\.to))
            case .listed(let callees):
                reached.formUnion(calls.filter { !callees.isDisjoint(with: possible[$0.to] ?? []) }.map(\.to))
            }
        }
        return reached
    }
}
