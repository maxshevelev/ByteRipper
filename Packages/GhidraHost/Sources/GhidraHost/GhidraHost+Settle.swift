import CodeAnalysis
import Foundation

/// What a publish settles between the project and the registry before it reads
/// the program: links the facts refute come off (`Design/TOOL_CONTRACTS.md` F8,
/// F9, F10, F13), a link whose body a split gave to another entry follows it
/// (F12), and functions an entry identifies are linked (§7.4).
extension GhidraHost {
    /// A function a publish linked: its name is the entry's now, `was` the one
    /// it had where that was another.
    public struct LibraryLinked: Codable, Equatable, Sendable {
        public var address: String
        public var id: String
        public var name: String
        public var was: String?
        /// The project holds a review's text of it, which a reader no longer sees.
        public var ownText: Bool?

        private enum CodingKeys: String, CodingKey {
            case address, id, name, was
            case ownText = "own_text"
        }
    }

    /// A function that was an entry's and is the module's own: the facts say it
    /// is another function (D3).
    public struct LibraryUnlinked: Codable, Equatable, Sendable {
        public var address: String
        public var id: String
        /// The entry's.
        public var name: String
        /// The entry's version the function was read against, and who wrote it.
        public var version: Int
        public var by: String?
        public var why: String
        /// Whose text the function has now (M4): `project`, the review's from
        /// before the link, or `entry`. Nil where nothing was unlinked yet.
        public var text: String?
    }

    struct LibrarySettlement: Equatable, Sendable {
        var leave: [LibraryUnlinked] = []
        /// An edited function's link, to the entry that holds its body now.
        var move: [LibraryStep] = []
        var link: [LibraryStep] = []

        var isEmpty: Bool { leave.isEmpty && move.isEmpty && link.isEmpty }

        /// The offers as they are once this is settled: a dry run settles nothing
        /// and has to answer what the publish will.
        func offers(_ proposals: [LibraryProposal]) -> [LibraryProposal] {
            let gone = Set(leave.map { $0.address.lowercased() })
            let moved = Dictionary(move.map { ($0.address.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first })
            let marks = moved.merging(link.map { ($0.address.lowercased(), $0.id) }) { first, _ in first }
            return proposals.compactMap { proposal in
                let at = proposal.address.lowercased()
                if proposal.basedOn != nil, gone.contains(at) { return nil }
                var proposal = proposal
                if proposal.basedOn != nil, let id = moved[at] { proposal.basedOn = id }
                // What it calls has the links of after it too (§7.6).
                proposal.callees = proposal.callees?.map { callee in
                    guard let there = callee.address?.lowercased() else { return callee }
                    var callee = callee
                    if gone.contains(there) { callee.entry = nil }
                    if let id = marks[there] { callee.entry = id }
                    return callee
                }
                return proposal
            }
        }
    }

    /// `recut`: the edited functions whose other body this module may give its
    /// entry. Their callers are judged once the publish has said which body the
    /// entry holds.
    static func settlement(_ module: IdentifiedModule, index: LibraryIndex, recut: Set<UInt64> = []) -> LibrarySettlement {
        let plan = libraryPlan(module, index: index)
        let names = Dictionary(module.facts.functions.compactMap { function in
            CodeAddress(hex: function.address).map { ($0.value, function.name) }
        }, uniquingKeysWith: { first, _ in first })
        var settled = LibrarySettlement()
        settled.leave = plan.released.map {
            let out = index.takenOut?[$0.id]
            return LibraryUnlinked(address: $0.address, id: out?.id ?? $0.id, name: $0.entryName, version: $0.version,
                                   by: out?.by, why: "the entry was taken out of the registry: \($0.why ?? "no reason given")")
        }
        var refuted: [UInt64: (function: OwnerCalls.FunctionFact, mark: OwnerCalls.FactMark, reason: LibraryIdentity.Reason)] = [:]
        let released = Set(plan.released.map { $0.address.lowercased() })
        for function in module.facts.functions where !released.contains(function.address.lowercased()) {
            guard let at = CodeAddress(hex: function.address)?.value, let mark = function.mark,
                  let reason = module.answers[at]?.refuted else { continue }
            refuted[at] = (function, mark, reason)
        }
        var waiting = recut, grew = true
        while grew {
            grew = false
            for (at, row) in refuted where !waiting.contains(at) {
                if case .call(_, _, let to?) = row.reason, waiting.contains(to) {
                    waiting.insert(at)
                    grew = true
                }
            }
        }
        var taken: Set<String> = []
        for (at, row) in refuted.sorted(by: { $0.key < $1.key }) {
            let address = row.function.address
            if waiting.contains(at) { taken.insert(address.lowercased()); continue }
            let next = plan.toApply.first { $0.address == address }
            if row.mark.edited {
                taken.insert(address.lowercased())
                // Only a body the entry gave away: other calls or data are another function.
                if let next, row.reason == .otherBody { settled.move.append(next); continue }
            } else if next != nil {
                continue
            }
            let held = index.entries[row.mark.id]
            settled.leave.append(LibraryUnlinked(
                address: address, id: row.mark.id, name: held?.name ?? row.mark.id, version: held?.version ?? row.mark.version,
                by: held.map { $0.source.by ?? $0.source.module.hex },
                why: refutation(row.reason, of: row.mark.id, names: names, index: index)))
        }
        settled.link = plan.toApply.filter { !taken.contains($0.address.lowercased()) }
        return settled
    }

    /// What the module's next publish settles first. Writes nothing.
    func settlement(_ module: SHA256Digest, port: Int) async throws -> (settlement: LibrarySettlement, index: LibraryIndex) {
        let index = try await writer.readLibraryIndex()
        guard !index.entries.isEmpty || index.takenOut?.isEmpty == false else { return (LibrarySettlement(), index) }
        let identified = try await identity(module, index: index)
        var settled = Self.settlement(identified, index: index, recut: try await recuts(identified, module: module, index: index))
        guard !settled.link.isEmpty else { return (settled, index) }
        // A function the publish offers the registry is left to that.
        let answer = try JSONSerialization.jsonObject(with: try await Self.call(port, "GET", "/v1/library").data) as? [String: Any]
        let rows = ["entries", "below_bar"].flatMap { answer?[$0] as? [[String: Any]] ?? [] }
        let offered = Set(rows.filter { $0["linked"] as? Bool != true }
            .compactMap { ($0["address"] as? String)?.lowercased() })
        settled.link.removeAll { offered.contains($0.address.lowercased()) }
        return (settled, index)
    }

    /// The edited functions whose entry this module alone holds and wrote: the
    /// publish offers their other body as the entry's (the verdict `recut`).
    private func recuts(_ identified: IdentifiedModule, module: SHA256Digest, index: LibraryIndex) async throws -> Set<UInt64> {
        var own: [UInt64: String] = [:]
        for function in identified.facts.functions {
            guard let mark = function.mark, mark.edited, let at = CodeAddress(hex: function.address)?.value,
                  identified.answers[at]?.refuted == .otherBody, index.entries[mark.id]?.source.module == module else { continue }
            own[at] = mark.id
        }
        guard !own.isEmpty else { return [] }
        let bits = moduleGroup(module) ?? "X64"
        var alone: Set<UInt64> = []
        for (at, id) in own where await otherEntryHolders([id], module: module, bits: bits).isEmpty { alone.insert(at) }
        return alone
    }

    /// Settles it in the project, as a write of the host. What fails is said and
    /// never stops the publish: the store judges each function by the same facts.
    func settle(_ settled: LibrarySettlement, in module: SHA256Digest, index: LibraryIndex) async
        -> (linked: [LibraryLinked], unlinked: [LibraryUnlinked], error: String?) {
        var linked: [LibraryLinked] = [], unlinked: [LibraryUnlinked] = [], failed: [String] = []
        func results(_ data: Data) throws -> [[String: Any]] {
            (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["items"] as? [[String: Any]] ?? []
        }
        do {
            if !settled.leave.isEmpty || !settled.move.isEmpty {
                let body = try await leaveBody(settled, index: index)
                let rows = Dictionary(settled.leave.map { ($0.address.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
                for result in try results(try await write(module, "/v1/library/release", body: body, byHost: true)) {
                    let address = result["address"] as? String ?? ""
                    if let error = result["error"] as? String {
                        failed.append("\(address): \(error)")
                    } else if var row = rows[address.lowercased()] {
                        row.text = result["text"] as? String
                        unlinked.append(row)
                    }
                }
            }
            if !settled.link.isEmpty {
                let items = try await linkItems(settled.link, index: index, request: LibraryRequest(action: .apply))
                let data = try await write(module, "/v1/library/apply",
                                           body: try JSONSerialization.data(withJSONObject: ["items": items]), byHost: true)
                for result in try results(data) {
                    guard let address = result["address"] as? String else { continue }
                    guard result["ok"] as? Bool != false, let id = result["id"] as? String, let held = index.entries[id] else {
                        failed.append("\(address): \(result["error"] as? String ?? "not linked")")
                        continue
                    }
                    linked.append(LibraryLinked(address: address, id: id, name: held.name,
                                                was: (result["renamed"] as? [String: Any])?["from"] as? String,
                                                ownText: settled.link.first { $0.address == address }?.ownText))
                }
            }
        } catch {
            failed.append("\(error)")
        }
        return (linked, unlinked, failed.isEmpty ? nil : "not settled with the registry: " + failed.joined(separator: "; "))
    }

    /// `/v1/library/release`: each function to leave with its entry's text, for
    /// the one the program holds none of, and each link to move.
    func leaveBody(_ settled: LibrarySettlement, index: LibraryIndex) async throws -> Data {
        let moved: [[String: Any]] = settled.move.map { step in
            // The edit stands on the text the split took over, the new entry's first
            // version. It decides nothing: a conflict names it beside the current one.
            ["address": step.address, "to": step.id, "version": 1, "kind": index.entries[step.id]?.kind ?? ""]
        }
        return try JSONSerialization.data(withJSONObject: ["items": try await leaveItems(settled.leave, index: index) + moved])
    }

    func leaveItems(_ leave: [LibraryUnlinked], index: LibraryIndex) async throws -> [[String: Any]] {
        let out = Dictionary((index.takenOut ?? [:]).values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var items: [[String: Any]] = []
        for row in leave {
            var item: [String: Any] = ["address": row.address, "id": row.id, "version": row.version, "reason": row.why]
            if let digest = index.entries[row.id]?.entry ?? out[row.id]?.entry {
                item["entry"] = try JSONSerialization.jsonObject(with: try await writer.readObject(digest))
            }
            items.append(item)
        }
        return items
    }

    /// The links declining `id` at `address` refutes: its callers, and theirs (D2).
    func unlinked(declining id: String, at address: String, in module: SHA256Digest,
                  index: LibraryIndex) async throws -> [LibraryUnlinked] {
        let now = try await identity(module, index: index)
        let before = Set(Self.settlement(now, index: index).leave.map(\.address))
        var facts = now.facts
        for position in facts.functions.indices
        where facts.functions[position].address.caseInsensitiveCompare(address) == .orderedSame {
            facts.functions[position].declined.append(id)
            if facts.functions[position].mark?.id == id { facts.functions[position].mark = nil }
        }
        let after = try await identity(facts, comparisons: now.comparisons, module: module, index: index)
        return Self.settlement(after, index: index).leave.filter { !before.contains($0.address) }
    }
}
