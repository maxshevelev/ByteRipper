import Foundation

/// The entry each function offered in one publish is after the write
/// (`Design/TOOL_CONTRACTS.md` §7.6). They are read together, as §7.2 reads a
/// module: of the entries holding a body, the one that calls what the function
/// calls, else a new one. Bytes alone never name a callee.
public struct LibraryEntering: Sendable {
    /// The entry by the function's address; none for a function several entries
    /// still fit.
    private(set) var ids: [String: String] = [:]
    /// An offered body only one function has, for a callee whose owner gave no address.
    private var byBody: [String: LibraryProposal] = [:]
    private var offered: Set<String> = []

    public init() {}

    /// `isTaken` says an id belongs to an entry, a record or a history: a new
    /// entry never gets it.
    init(_ proposals: [LibraryProposal], in index: LibraryIndex, isTaken: (String) -> Bool,
         object: (SHA256Digest) throws -> Data) {
        let read = proposals.filter { !$0.body.isShort && $0.callees != nil }.sorted {
            let (one, other) = (LibraryCode.address($0.address) ?? 0, LibraryCode.address($1.address) ?? 0)
            return one == other ? $0.address < $1.address : one < other
        }
        offered = Set(read.map(\.address))
        byBody = Dictionary(grouping: read, by: \.body.key).compactMapValues { $0.count == 1 ? $0[0] : nil }
        let fitting = fitting(read, in: index, object: object)
        var new: [LibraryProposal] = []
        for proposal in read {
            let left = fitting[proposal.address] ?? [], holding = left.intersection(index.holders(of: proposal.body.key))
            if let based = proposal.basedOn, holding.contains(based) {
                ids[proposal.address] = based
            } else if holding.count == 1 {
                ids[proposal.address] = holding.first
            } else if holding.isEmpty {
                if let id = proposal.variantOf, left.contains(id) { ids[proposal.address] = id } else { new.append(proposal) }
            }
        }
        draw(new, in: index, isTaken: isTaken)
    }

    /// The offered function a callee is, by its address, or by its body where
    /// the owner gave none; there a mark that names another entry says it is
    /// another function of the same bytes.
    private func function(_ callee: LibraryCallee, in index: LibraryIndex) -> String? {
        if let address = callee.address { return offered.contains(address) ? address : nil }
        guard let proposal = callee.body.flatMap({ byBody[$0] }) else { return nil }
        if let mark = callee.entry, mark != proposal.basedOn, index.entries[mark] != nil { return nil }
        return proposal.address
    }

    func id(of callee: LibraryCallee, in index: LibraryIndex) -> String? { function(callee, in: index).flatMap { ids[$0] } }

    /// The entries each function can be, those it calls otherwise than taken
    /// out until none goes.
    private func fitting(_ read: [LibraryProposal], in index: LibraryIndex,
                         object: (SHA256Digest) throws -> Data) -> [String: Set<String>] {
        var possible: [String: Set<String>] = [:]
        for proposal in read {
            possible[proposal.address] = Set(index.holders(of: proposal.body.key))
                .union(proposal.variantOf.flatMap { index.entries[$0] != nil ? $0 : nil }.map { [$0] } ?? [])
        }
        func named(_ callee: LibraryCallee) -> Set<String> {
            if let at = function(callee, in: index) {
                if let left = possible[at], !left.isEmpty { return left }
                // The bare key is the id of the first entry of those bytes:
                // it names this function only where there is none.
                return callee.body.map { index.entries[$0] == nil && index.holders(of: $0).isEmpty ? [$0] : [] } ?? []
            }
            if let id = callee.entry, index.entries[id] != nil { return [id] }
            guard let key = callee.body else { return ["name:" + callee.name] }
            let holders = index.holders(of: key)
            return holders.isEmpty ? [key] : Set(holders)
        }
        func settle() {
            var changed = true
            while changed {
                changed = false
                for proposal in read {
                    let calls = proposal.calledOutside.map(named)
                    for id in possible[proposal.address] ?? [] {
                        guard let theirs = index.callees(ofEntry: id, body: proposal.body.key, object: object).map(Set.init) else { continue }
                        if !calls.allSatisfy({ !$0.isDisjoint(with: theirs) })
                            || !theirs.allSatisfy({ wanted in calls.contains { $0.contains(wanted) } }) {
                            possible[proposal.address]?.remove(id)
                            changed = true
                        }
                    }
                }
            }
        }
        settle()
        // As in §7.2, step 5: a mark chooses among what the facts left, for all
        // at once, and the callers are read again.
        for proposal in read {
            if let based = proposal.basedOn, possible[proposal.address]?.contains(based) == true { possible[proposal.address] = [based] }
        }
        settle()
        return possible
    }

    /// The ids of the new entries: functions of the same bytes that call the
    /// same are one entry.
    private mutating func draw(_ new: [LibraryProposal], in index: LibraryIndex, isTaken: (String) -> Bool) {
        var kind = Dictionary(new.map { ($0.address, $0.body.key) }, uniquingKeysWith: { first, _ in first })
        for _ in new {
            let before = Set(kind.values).count
            kind = Dictionary(new.map { proposal in
                let calls = proposal.calledOutside.map { callee -> String in
                    guard let at = function(callee, in: index) else { return index.name(of: callee) }
                    return kind[at] ?? ids[at] ?? "open:" + at
                }
                return (proposal.address, LibraryIndex.calleeID(body: proposal.body.key, callees: Array(Set(calls))))
            }, uniquingKeysWith: { first, _ in first })
            if Set(kind.values).count == before { break }
        }
        var drawn: [String: String] = [:], given: Set<String> = []
        for proposal in new {
            guard let same = kind[proposal.address] else { continue }
            if drawn[same] == nil {
                let key = proposal.body.key
                // The bare key where nothing holds the body: also over a history
                // with no entry, which a stopped write left and the retry takes on.
                var id = key, tries = 0
                let calls = proposal.calls(in: index) ?? []
                if index.entries[key] != nil || !index.holders(of: key).isEmpty || given.contains(key) {
                    repeat {
                        id = LibraryIndex.calleeID(body: key, callees: tries == 0 ? calls : calls + ["#\(tries)"])
                        tries += 1
                    } while isTaken(id) || given.contains(id)
                }
                given.insert(id)
                drawn[same] = id
            }
            ids[proposal.address] = drawn[same]
        }
    }

    /// The callees of `proposal` no entry can be named for: several fit and
    /// only a review says which, or the one of its bytes is not linked.
    func open(_ proposal: LibraryProposal, in index: LibraryIndex) -> [String] {
        proposal.calledOutside.filter { callee in
            if let at = function(callee, in: index) { return ids[at] == nil }
            if let id = callee.entry, index.entries[id] != nil { return false }
            guard let key = callee.body else { return false }
            // The bytes of an entry, and not linked to it by an owner that says
            // links: §7.2 found it to be another function, or could not say.
            let holders = index.holders(of: key).count
            return holders > 1 || (holders == 1 && callee.address != nil && !LibraryBody.isShort(key: key))
        }.map(\.name)
    }
}
