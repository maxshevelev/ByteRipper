import CodeAnalysis
import Foundation

/// The facts of a module's functions and which registry entry each one is
/// (`Design/TOOL_CONTRACTS.md` §7): the owner reads the program once, and
/// `LibraryIndex.identify` decides.
extension GhidraHost {
    struct IdentifiedModule: Sendable {
        var facts: OwnerCalls.Facts
        var answers: [UInt64: LibraryIdentity]
    }

    func identity(_ module: SHA256Digest, index: LibraryIndex) async throws -> IdentifiedModule {
        let port = try await owner(of: module).port
        let shapes = Set(index.entries.values.flatMap { $0.variants.map(\.body) }.filter { !$0.isShort }.map(\.shape))
        let facts = try await Self.ask(port, OwnerCalls.facts, .init(constantsOf: shapes.sorted()))
        let functions = try Self.functionFacts(facts, variants: await assertVariants(facts, index: index))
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
                objects[digest] = try? await writer.readObject(digest)
            }
        }
        struct NoObject: Error {}
        let answers = index.identify(functions, shortShapes: shortShapes,
                                     foreign: foreignEntries(index, for: module)) { id, body in
            index.calls(ofEntry: id, body: body) { digest in
                guard let data = objects[digest] else { throw NoObject() }
                return data
            }
        }
        return IdentifiedModule(facts: facts, answers: answers)
    }

    static func functionFacts(_ facts: OwnerCalls.Facts, variants: [String: Set<String>]) throws -> [FunctionFacts] {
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
                mark: function.mark?.id, declined: Set(function.declined), variantOf: variants[function.address] ?? [])
        }
    }

    /// By a function's address, the entries of its shape whose every other
    /// constant here is handed to an assert routine (§7.3).
    private func assertVariants(_ facts: OwnerCalls.Facts, index: LibraryIndex) async -> [String: Set<String>] {
        let asserts = index.entries.filter { $0.value.role == "assert" }
        let assertKeys = Set(asserts.values.flatMap { $0.variants.map(\.body.key) })
        let routines = Set(facts.functions.filter { function in
            function.body.map(assertKeys.contains) ?? false || function.mark.map { asserts[$0.id] != nil } ?? false
        }.map(\.address))
        guard !routines.isEmpty else { return [:] }
        var ofShape: [String: Set<String>] = [:]
        for (id, entry) in index.entries {
            for variant in entry.variants where !variant.body.isShort { ofShape[variant.body.shape, default: []].insert(id) }
        }
        var held: [String: [LibraryConstantRow]?] = [:]
        var variants: [String: Set<String>] = [:]
        for function in facts.functions {
            guard let body = function.body, let ours = function.constants, index.holders(of: body).isEmpty else { continue }
            for id in ofShape[Self.shape(of: body)] ?? [] {
                if held[id] == nil, let entry = index.entries[id] {
                    struct Entry: Decodable { var constants: [LibraryConstantRow]? }
                    let data = try? await writer.readObject(entry.entry)
                    held[id] = .some(data.flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }?.constants)
                }
                guard let theirs = held[id] ?? nil, Self.differInAssertsOnly(ours, theirs, routines: routines) else { continue }
                variants[function.address, default: []].insert(id)
            }
        }
        return variants
    }

    struct LibraryConstantRow: Decodable, Equatable {
        var offset: String
        var operand: Int
        var value: String
    }

    static func differInAssertsOnly(_ ours: [OwnerCalls.FactConstant], _ theirs: [LibraryConstantRow],
                                    routines: Set<String>) -> Bool {
        guard ours.count == theirs.count else { return false }
        var any = false
        for (own, other) in zip(ours, theirs) {
            guard own.offset == other.offset, own.operand == other.operand else { return false }
            if own.value == other.value { continue }
            guard let routine = own.argumentOf, routines.contains(routine) else { return false }
            any = true
        }
        return any
    }
}
