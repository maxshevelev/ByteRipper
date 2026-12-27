import Foundation

/// What becomes of an agreed proposal at its module's publish, decided before
/// anything of it is merged (TOOL_CONTRACTS §16.1 L2, lines 1 to 3). `live`
/// goes on: the publish applies it, or says what holds it back.
enum ProposalFate: Equatable, Sendable {
    case heldAlready
    /// The type or the entry the archive or the registry changed since.
    case changedSince(String)
    /// The type or the entry the module no longer offers as voted on.
    case noLongerOffered(String)
    case live

    /// What was agreed, and what the voters read beside it.
    struct Agreed: Sendable {
        var names: [String]
        var proposed: [String: String]
        var read: [String: String]
        var descriptions: [String: String] = [:]
        /// Nil for a proposal filed before the archive's were kept.
        var readDescriptions: [String: String]?
        var describedOnly: Set<String> = []
        /// Made with `c`, or an L5 migration: its text is the whole type.
        /// Else it is the module's own type, and its layout alone counts.
        var whole: Bool
        /// The module takes the archive's version while it waits (L5), so what
        /// the module holds says nothing of what it offers.
        var migration = false
        var entries: [String: [Field]] = [:]
    }

    struct Field: Equatable, Sendable {
        var field: String
        var held: String
        var offered: String
        /// The entry differs there in what the voters were not shown: it says
        /// nothing of what is held.
        var isUnseen: Bool { held == offered }
    }

    /// What the publish finds.
    struct Found: Sendable {
        var archive: [String: String]
        var descriptions: [String: String] = [:]
        var program: [String: String] = [:]
        /// Each entry's fields as the registry holds them.
        var registry: [String: [String: String]] = [:]
        /// The fields the module's publish would replace, by entry.
        /// Nil while the module's export has not been read.
        var offered: [String: [Field]]? = [:]
    }

    /// The fields in which what is offered is not what was agreed.
    static func differing(_ agreed: [Field], _ offered: [Field]) -> [String] {
        func texts(_ fields: [Field]) -> [String: String] {
            Dictionary(fields.filter { !$0.isUnseen }.map { ($0.field, $0.offered) }, uniquingKeysWith: { first, _ in first })
        }
        let voted = texts(agreed), now = texts(offered)
        return Set(voted.keys).union(now.keys).filter { voted[$0] != now[$0] }.sorted()
    }

    static func decide(_ agreed: Agreed, _ found: Found) -> ProposalFate {
        let changed = agreed.names.filter { !agreed.describedOnly.contains($0) }
        /// The text agreed as the archive would hold it now: what the proposal
        /// left out and what was written since, both filled in.
        func inForce(_ name: String) -> String? {
            guard let proposed = agreed.proposed[name], let read = agreed.read[name], let now = found.archive[name] else { return nil }
            return TypeText.inForce(read: read, proposed: proposed, now: now)
        }
        func isHeld(_ name: String) -> Bool {
            agreed.whole ? found.archive[name] != nil && inForce(name) == found.archive[name]
                : TypeText.holdsLayout(found.archive[name], of: agreed.proposed[name])
        }
        func isSaid(_ name: String) -> Bool { found.descriptions[name] ?? "" == agreed.descriptions[name] }
        func isEntryHeld(_ id: String) -> Bool {
            let seen = (agreed.entries[id] ?? []).filter { !$0.isUnseen }
            return !seen.isEmpty && seen.allSatisfy { found.registry[id]?[$0.field] == $0.offered }
        }
        let described = agreed.descriptions.keys.sorted(), entries = agreed.entries.keys.sorted()
        if changed.allSatisfy(isHeld), described.allSatisfy(isSaid), entries.allSatisfy(isEntryHeld) { return .heldAlready }

        for name in agreed.names {
            if agreed.descriptions[name] != nil, let read = agreed.readDescriptions, !isSaid(name),
               found.descriptions[name] ?? "" != read[name] ?? "" { return .changedSince(name) }
            let now = found.archive[name], read = agreed.read[name]
            if agreed.describedOnly.contains(name) {
                if now != read { return .changedSince(name) }
            } else if agreed.whole {
                if isHeld(name) { continue }
                if !GhidraHost.sameLayout(now, read), !GhidraHost.sameLayout(now, agreed.proposed[name]) { return .changedSince(name) }
                if inForce(name) == nil { return .changedSince(name) }
            } else if !TypeText.holdsLayout(now, of: read), !isHeld(name) {
                return .changedSince(name)
            }
        }
        for id in entries where (agreed.entries[id] ?? []).contains(where: { field in
            let now = found.registry[id]?[field.field]
            return now != field.held && now != field.offered
        }) { return .changedSince(id) }

        guard !agreed.whole, !agreed.migration else { return .live }
        for name in changed where !GhidraHost.sameLayout(found.program[name], agreed.proposed[name]) { return .noLongerOffered(name) }
        guard let offers = found.offered else { return .live }
        // A field the registry has already is offered no more.
        for id in entries where !isEntryHeld(id) {
            let left = (agreed.entries[id] ?? []).filter { !$0.isUnseen && found.registry[id]?[$0.field] != $0.offered }
            guard let offer = offers[id], offer.filter({ !$0.isUnseen }) == left else { return .noLongerOffered(id) }
        }
        return .live
    }
}
