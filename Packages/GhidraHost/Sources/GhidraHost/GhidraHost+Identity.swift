import CodeAnalysis
import Foundation

/// The facts of a module's functions and which registry entry each one is
/// (`Design/TOOL_CONTRACTS.md` §7): the owner reads the program once, and
/// `LibraryIndex.identify` decides.
extension GhidraHost {
    struct IdentifiedModule: Sendable {
        var facts: OwnerCalls.Facts
        var answers: [UInt64: LibraryIdentity]
        var comparisons: Comparisons
    }

    /// A function against an entry of its shape that does not hold its body,
    /// constant by constant.
    struct LibraryComparison: Equatable, Sendable {
        /// Why the two cannot be laid side by side; nil when they can.
        var why: String?
        var differences: [LibraryConstant] = []
        /// A difference that says where the function goes: another function (§7.3).
        var inFlow: LibraryConstant?

        var assertCodesOnly: Bool { why == nil && !differences.isEmpty && differences.allSatisfy(\.isAssert) }
        /// What a review may say makes no difference.
        var mayLink: Bool { why == nil && !differences.isEmpty && inFlow == nil }
    }

    /// By the function's address, then the entry.
    typealias Comparisons = [String: [String: LibraryComparison]]

    func identity(_ module: SHA256Digest, index: LibraryIndex) async throws -> IdentifiedModule {
        beginCall(module)
        defer { endCall(module) }
        let port = try await owner(of: module).port
        let shapes = Set(index.entries.values.flatMap { $0.variants.map(\.body) }.filter { !$0.isShort }.map(\.shape))
        let facts = try await Self.ask(port, OwnerCalls.facts, .init(constantsOf: shapes.sorted()))
        let foreign = try await foreignEntries(index, for: module)
        return try await identity(facts, comparisons: await comparisons(facts, index: index, foreign: foreign),
                                  module: module, index: index)
    }

    func identity(_ facts: OwnerCalls.Facts, comparisons: Comparisons, module: SHA256Digest,
                  index: LibraryIndex) async throws -> IdentifiedModule {
        let foreign = try await foreignEntries(index, for: module)
        let functions = try Self.functionFacts(facts, comparisons: comparisons)
        // Only the objects of entries some function can be are read.
        let bodies = Set(functions.compactMap(\.body))
        let shortShapes = await shortShapes(index)
        let near = functions.reduce(into: [String: Set<String>]()) { near, function in
            guard let body = function.body else { return }
            let ids = function.variantOf.union(function.shortShape.flatMap { shortShapes[$0] } ?? [])
            near[body, default: []].formUnion(ids)
        }
        var objects: [SHA256Digest: Data] = [:]
        for (id, entry) in index.entries where entry.variants.contains(where: { bodies.contains($0.body.key) || $0.body.isShort })
            || near.values.contains(where: { $0.contains(id) }) {
            for digest in entry.variants.compactMap(\.code) where objects[digest] == nil {
                objects[digest] = try await writer.readObject(digest)
            }
        }
        struct NoObject: Error {}
        return try Self.identified(facts, comparisons: comparisons, index: index, shortShapes: shortShapes,
                                   foreign: foreign) { id, body in
            index.calls(ofEntry: id, body: body) { digest in
                guard let data = objects[digest] else { throw NoObject() }
                return data
            }
        }
    }

    static func identified(_ facts: OwnerCalls.Facts, comparisons: Comparisons, index: LibraryIndex,
                           shortShapes: [String: [String]] = [:], foreign: Set<String> = [],
                           calls: (_ entry: String, _ body: String) -> LibraryCalls) throws -> IdentifiedModule {
        let functions = try functionFacts(facts, comparisons: comparisons)
        return IdentifiedModule(facts: facts, answers: index.identify(functions, shortShapes: shortShapes,
                                                                      foreign: foreign, calls: calls),
                                comparisons: comparisons)
    }

    static func functionFacts(_ facts: OwnerCalls.Facts, comparisons: Comparisons) throws -> [FunctionFacts] {
        func place(_ text: String) throws -> UInt64 {
            guard let at = CodeAddress(hex: text) else {
                throw GhidraHostError(.owner, "the owner's facts name \(text), which is no address", status: 500)
            }
            return at.value
        }
        return try facts.functions.map { function in
            let rows = function.rows?.map { row in
                LibraryShortShape.Row(address: row.address, bytes: row.bytes,
                                      references: row.references.map { .init(to: $0) })
            }
            // An assert routine's codes make a variant; other constants make one
            // where the review that linked the function said they do not matter.
            let variantOf = (comparisons[function.address] ?? [:]).filter { id, compared in
                compared.assertCodesOnly || compared.mayLink && function.mark?.id == id
            }
            return FunctionFacts(
                address: try place(function.address), name: function.name, standsForAnother: function.thunk,
                body: function.body, shortShape: rows.flatMap { LibraryShortShape.shape($0) },
                referenceBytes: function.referenceBytes.map { .digest($0) } ?? .none,
                globals: function.globals.map {
                    LibraryGlobal(offset: $0.offset, name: $0.name, type: $0.type, shared: $0.shared,
                                  address: $0.address, guid: $0.guid, text: $0.text)
                },
                calls: try function.calls.compactMap { call in
                    try call.to.map { .init(place: call.place, to: try place($0)) }
                },
                mark: function.mark?.id, declined: Set(function.declined), variantOf: Set(variantOf.keys))
        }
    }

    /// Every function whose body no entry holds against the entries of its shape.
    private func comparisons(_ facts: OwnerCalls.Facts, index: LibraryIndex, foreign: Set<String>) async -> Comparisons {
        let asserts = index.entries.filter { $0.value.role == "assert" }
        let assertKeys = Set(asserts.values.flatMap { $0.variants.map(\.body.key) })
        let routines = Set(facts.functions.filter { function in
            function.body.map(assertKeys.contains) ?? false || function.mark.map { asserts[$0.id] != nil } ?? false
        }.map(\.address))
        var ofShape: [String: Set<String>] = [:]
        for (id, entry) in index.entries where !foreign.contains(id) {
            for variant in entry.variants where !variant.body.isShort { ofShape[variant.body.shape, default: []].insert(id) }
        }
        struct Entry: Decodable { var constants: [LibraryConstantRow]? }
        var held: [String: [LibraryConstantRow]?] = [:]
        var compared: Comparisons = [:]
        for function in facts.functions {
            guard let body = function.body, let ours = function.constants, index.holders(of: body).isEmpty,
                  index.takenOut?[body] == nil else { continue }
            for id in ofShape[Self.shape(of: body)] ?? [] {
                if held[id] == nil, let entry = index.entries[id] {
                    let data = try? await writer.readObject(entry.entry)
                    held[id] = .some(data.flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }?.constants)
                }
                compared[function.address, default: [:]][id] = Self.compare(ours, held[id] ?? nil, routines: routines)
            }
        }
        return compared
    }

    struct LibraryConstantRow: Decodable, Equatable {
        var offset: String
        var operand: Int
        var value: String
    }

    static func compare(_ ours: [OwnerCalls.FactConstant], _ theirs: [LibraryConstantRow]?,
                        routines: Set<String>) -> LibraryComparison {
        guard let theirs else {
            return LibraryComparison(why: "the entry holds no constants: publish its module again")
        }
        guard ours.count == theirs.count else {
            return LibraryComparison(why: "the bodies hold different numbers of constants")
        }
        var compared = LibraryComparison()
        for (own, other) in zip(ours, theirs) {
            guard own.offset == other.offset, own.operand == other.operand else {
                return LibraryComparison(why: "the constants sit at other places")
            }
            if own.value == other.value { continue }
            let difference = LibraryConstant(offset: own.offset, operand: own.operand, value: own.value,
                                             entryValue: other.value,
                                             isAssert: own.argumentOf.map(routines.contains) ?? false)
            compared.differences.append(difference)
            if own.inFlow, compared.inFlow == nil { compared.inFlow = difference }
        }
        return compared
    }

    // MARK: - What each answer calls for

    /// The module's functions against the registry, with the index they were
    /// read against and both reviews' gaps on each row.
    func libraryPlan(_ module: SHA256Digest) async throws -> (LibraryPlan, LibraryIndex) {
        let index = try await writer.readLibraryIndex()
        guard !index.entries.isEmpty || index.takenOut?.isEmpty == false else {
            return (LibraryPlan(entries: 0, hashed: 0), index)
        }
        var plan = Self.libraryPlan(try await identity(module, index: index), index: index)
        // The function's gaps are the last published analysis's, not the
        // listing's: the listing's locals include stack slots the decompiled C
        // never mentions, and would call a finished function unfinished.
        let stored = try? await writer.reviewGaps(module: module)
        let lists: [WritableKeyPath<LibraryPlan, [LibraryStep]>] = [
            \.applied, \.toApply, \.edited, \.candidates, \.refuted, \.duplicates, \.declined
        ]
        var entryGaps: [String: [String]] = [:]
        for id in Set(lists.flatMap { plan[keyPath: $0].map(\.id) }) {
            guard let held = index.entries[id], let data = try? await writer.readObject(held.entry) else { continue }
            entryGaps[id] = LibraryEntryReview.gaps(of: data)
        }
        for list in lists {
            for position in plan[keyPath: list].indices {
                let step = plan[keyPath: list][position]
                plan[keyPath: list][position].entryGaps = entryGaps[step.id]
                if let stored { plan[keyPath: list][position].gaps = stored[step.address.lowercased()] }
            }
        }
        return (plan, index)
    }

    static func libraryPlan(_ module: IdentifiedModule, index: LibraryIndex) -> LibraryPlan {
        let functions = module.facts.functions
        var plan = LibraryPlan(entries: index.entries.count, hashed: functions.filter { $0.body != nil }.count)
        let names = Dictionary(functions.compactMap { function in
            CodeAddress(hex: function.address).map { ($0.value, function.name) }
        }, uniquingKeysWith: { first, _ in first })
        for function in functions {
            guard let at = CodeAddress(hex: function.address)?.value, let identity = module.answers[at] else { continue }
            func step(_ id: String, _ state: String, mode: String? = nil, why: String? = nil) -> LibraryStep? {
                index.entries[id].map {
                    var step = LibraryStep(address: function.address, name: function.name, entryName: $0.name, id: id,
                                           version: $0.version, mode: mode, state: state, why: why)
                    step.ownText = function.ownText ? true : nil
                    return step
                }
            }
            if function.mark?.edited == true { plan.edits.insert(function.address) }
            func add(_ list: WritableKeyPath<LibraryPlan, [LibraryStep]>, _ step: LibraryStep?) {
                if let step { plan[keyPath: list].append(step) }
            }
            // What the registry gave back is the module's again, if it was
            // linked; of any other function nothing was said.
            if let out = givenBack(function, index: index) {
                if function.mark != nil {
                    plan.released.append(LibraryStep(
                        address: function.address, name: function.name, entryName: out.taken.name, id: out.key,
                        version: out.taken.version, mode: "release", state: "taken_out", why: out.taken.reason))
                }
                continue
            }
            for id in function.declined.sorted() where identity.out[id] == .declined || index.entries[id] != nil
                && module.comparisons[function.address]?[id] != nil {
                add(\.declined, step(id, "declined"))
            }
            if let reason = identity.refuted, let mark = function.mark {
                // The entry may be gone from the registry: the mark is named all the same.
                plan.refuted.append(LibraryStep(
                    address: function.address, name: function.name, entryName: index.entries[mark.id]?.name ?? mark.id,
                    id: mark.id, version: mark.version, mode: nil, state: "refuted",
                    why: "linked in the project, and not this entry's: "
                        + refutation(reason, of: mark.id, names: names, index: index)
                        + ". The next publish takes the link off, and the function is the module's own"))
            }
            let compared = module.comparisons[function.address] ?? [:]
            func linked(_ id: String) {
                guard var row = step(id, "applied") else { return }
                if let mark = function.mark, mark.id == id {
                    row.codes = mark.edited ? nil : mark.codes
                    if mark.edited {
                        row.state = "edited"
                        row.why = mark.version < row.version
                            ? "version \(row.version) is newer than the v\(mark.version) applied" : nil
                        plan.edited.append(row)
                    } else if mark.version >= row.version {
                        plan.applied.append(row)
                    } else {
                        row.state = "newer_version"
                        row.mode = "link"
                        plan.toApply.append(row)
                    }
                    return
                }
                row.mode = "link"
                if let variant = compared[id] {
                    row.state = "assert_codes"
                    row.codes = variant.differences.map(\.value)
                    row.differences = variant.differences
                } else {
                    row.state = function.named ? "named" : "unnamed"
                }
                plan.toApply.append(row)
            }
            switch identity.answer {
            case .entry(let id):
                linked(id)
            case .waits(let id, let callee):
                let place = String(format: "0x%llX", callee)
                add(\.candidates, step(id, "waits_for", why: (function.mark?.id == id
                    ? "linked in the project, and stored as the module's own until "
                    : "it is this entry as far as the facts go, and links when ")
                    + "\(names[callee] ?? "the function") at \(place), which it reaches, is bound to one of the entries listed for it"))
            case .callsUnknown(let id):
                add(\.candidates, step(id, "calls_unknown", mode: "link",
                                       why: "the same body, and the registry does not know what this entry calls: "
                                           + "link it if the calls show it is that function"))
            case .several(let ids):
                for id in ids {
                    add(\.candidates, step(id, "several", mode: "link",
                                           why: "\(ids.count) entries fit this body and nothing it calls or reads tells "
                                               + "them apart: link the one it is by `id`"))
                }
            case .shortBody(let ids):
                for id in ids {
                    add(\.candidates, step(id, "short_candidate", mode: "link",
                                           why: "the same instructions as this entry: bind it if the calls show it is that function"))
                }
            case .none:
                for (id, reason) in identity.out.sorted(by: { $0.key < $1.key }) {
                    guard let said = said(reason, of: id, names: names, index: index) else { continue }
                    add(\.candidates, step(id, said.state, why: said.why))
                }
                for (id, comparison) in compared.sorted(by: { $0.key < $1.key })
                where !function.declined.contains(id) && identity.out[id] == nil {
                    guard var row = step(id, "candidate", mode: "link") else { continue }
                    row.differences = comparison.why == nil ? comparison.differences : nil
                    row.why = comparison.why ?? "other constants: another function, until a review says why they make no difference"
                    if let other = comparison.inFlow {
                        row.mode = nil
                        row.state = "callee_differs"
                        row.why = "its \(other.value) where the entry has \(other.entryValue) is in the call at "
                            + "+\(other.offset): it calls another function there, so it is another function, "
                            + "and stays the module's"
                    }
                    plan.candidates.append(row)
                }
            }
        }
        return duplicatesApart(plan)
    }

    /// The registry's record of a body it gave back: the function's own, or the
    /// entry's its mark names.
    private static func givenBack(_ function: OwnerCalls.FunctionFact, index: LibraryIndex)
        -> (key: String, taken: LibraryTakenOut)? {
        if let key = function.body, let out = index.takenOut?[key] { return (key, out) }
        guard let mark = function.mark, index.entries[mark.id] == nil else { return nil }
        return index.takenOut?.first { $0.value.id == mark.id }.map { ($0.key, $0.value) }
    }

    /// Why a link does not hold, in words.
    static func refutation(_ reason: LibraryIdentity.Reason, of id: String, names: [UInt64: String],
                                   index: LibraryIndex) -> String {
        switch reason {
        case .otherBody: "its body is not one the entry holds"
        case .takenOut: "the entry was taken out of the registry"
        case .otherLanguage: "the entry is of another processor or width, or of another maker's chip"
        case .declined: "the review declined the entry for this function"
        case .markedOther: "it is marked with another entry"
        case .referenceBytes, .global, .call: said(reason, of: id, names: names, index: index)?.why ?? "the facts differ"
        }
    }

    /// A refusal as the plan's reader gets it; nil for one that is no news.
    private static func said(_ reason: LibraryIdentity.Reason, of id: String, names: [UInt64: String],
                             index: LibraryIndex) -> (state: String, why: String)? {
        switch reason {
        case .referenceBytes:
            return ("reference_bytes", "its data references point at other bytes than the entry holds: another function")
        case .global(let why):
            return ("global", why)
        case .call(_, let wanted, let to):
            let entry = index.entries[wanted]?.name ?? wanted
            let here = to.map { "\(names[$0] ?? "code") at \(String(format: "0x%llX", $0)), which is not that entry" } ?? "nothing like it"
            return ("callee_differs", "the entry calls \(entry) where this function calls \(here): the same body calling "
                + "another function is another function, and stays the module's")
        case .otherBody, .takenOut, .otherLanguage, .declined, .markedOther:
            return nil
        }
    }

    /// The plan with the further copies of one routine set apart. An image can
    /// hold the same bytes twice, and a name is one function's: the copy that
    /// has the entry's name is the link, or the first one while none has it.
    /// The other would be refused its name at every apply, and needs nothing:
    /// the store reads a body the registry holds as that entry's wherever it
    /// stands (issue a49e77a0).
    static func duplicatesApart(_ plan: LibraryPlan) -> LibraryPlan {
        var plan = plan
        var taken: [String: String] = [:]
        for step in plan.applied + plan.edited + plan.toApply where step.name == step.entryName && taken[step.id] == nil {
            taken[step.id] = step.address
        }
        for step in plan.toApply where taken[step.id] == nil { taken[step.id] = step.address }
        plan.duplicates = plan.toApply.filter { taken[$0.id] != $0.address }.map { step in
            var copy = step
            copy.mode = nil
            copy.state = "duplicate"
            copy.why = "\(step.entryName) is the function at \(taken[step.id] ?? "another place"), and this is another copy "
                + "of the same routine: it keeps a name of its own, and the store reads it as the entry's without a link here"
            return copy
        }
        plan.toApply.removeAll { taken[$0.id] != $0.address }
        return plan
    }
}
