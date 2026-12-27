import CodeAnalysis
import Foundation

/// What becomes of the module's agreed proposals at its publish
/// (TOOL_CONTRACTS §16.1 L2, "What becomes of an agreed proposal"): what the
/// archive, the registry and the module hold read, `ProposalFate` asked, and
/// the closed ones closed — or, in a dry run, only told.
extension GhidraHost {
    /// The agreed proposals after lines 1 to 3.
    struct SettledProposals: Sendable {
        /// Closed, or in a dry run to be closed: part of nothing after this.
        var closed: Set<String> = []
        var warnings: [PublishWarning] = []
        /// The archive's definitions of each live proposal's types.
        var there: [String: [String: SharedDefinition]] = [:]
    }

    nonisolated static func fateFacts(_ proposal: TypeProposalBook.Proposal) -> ProposalFate.Agreed {
        var agreed = ProposalFate.Agreed(names: proposal.names, proposed: proposal.moduleC, read: proposal.sharedC,
                                         whole: proposal.taken == true || proposal.migration != nil)
        agreed.descriptions = proposal.descriptions ?? [:]
        agreed.readDescriptions = proposal.sharedDescriptions
        agreed.describedOnly = Set(proposal.describedOnly ?? [])
        agreed.entries = (proposal.entries ?? [:]).mapValues { entry in
            entry.fields.map { .init(field: $0.field, held: $0.held, offered: $0.offered) }
        }
        return agreed
    }

    /// Before the proposals' texts are made the module's own. What a proposal
    /// says of registry entries is compared with the registry; whether the
    /// module still offers them only its export says (`settleEntries`).
    func settleProposals(_ module: SHA256Digest, dry: Bool) async throws -> SettledProposals {
        var settled = SettledProposals()
        // Not read, a proposal a stored publish names would be closed as held already.
        if !dry { try await noteStoredPublishes(module) }
        for proposal in await agreedLive(module) {
            var there: [String: SharedDefinition] = [:]
            for name in proposal.names { there[name] = try await sharedDefinition(module, name: name) }
            var found = ProposalFate.Found(archive: there.compactMapValues { $0.c.isEmpty ? nil : $0.c })
            found.descriptions = there.mapValues(\.description)
            found.program = there.mapValues(\.program)
            found.registry = try await registryFields(proposal.entries ?? [:])
            found.offered = nil
            let fate = ProposalFate.decide(Self.fateFacts(proposal), found)
            if let closing = try await close(proposal, fate, there: there, dry: dry) {
                settled.closed.insert(proposal.id)
                settled.warnings.append(closing)
            } else {
                settled.there[proposal.id] = there
            }
        }
        return settled
    }

    /// Before any type is merged: the proposals whose registry entries the
    /// module no longer offers as the voters read them.
    func settleEntries(_ module: SHA256Digest, raw: Data, offer: Data, settled registry: LibrarySettlement,
                       dry: Bool) async throws -> SettledProposals {
        var settled = SettledProposals()
        let agreed = await agreedOpen(module).filter { !($0.entries ?? [:]).isEmpty }
        guard !agreed.isEmpty else { return settled }
        let read = try Self.libraryOffer(offer, artifact: raw, guids: try? await writer.readGuidRegistry())
        let now = try await libraryReplacements(module, raw: raw, offer: registry.offers(read.proposals), reviewed: true)
        for proposal in agreed {
            var facts = Self.fateFacts(proposal)
            facts.names = []
            facts.descriptions = [:]
            var found = ProposalFate.Found(archive: [:])
            found.registry = try await registryFields(proposal.entries ?? [:])
            found.offered = now.mapValues { entry in entry.fields.map { .init(field: $0.field, held: $0.held, offered: $0.offered) } }
            // Entries all held already: its types wait, or it would be closed.
            let fate = ProposalFate.decide(facts, found)
            if fate == .heldAlready { continue }
            var differs: [String] = []
            if case .noLongerOffered(let id) = fate, let offered = found.offered?[id] {
                differs = ProposalFate.differing(facts.entries[id] ?? [], offered)
            }
            if let closing = try await close(proposal, fate, there: [:], differs: differs, dry: dry) {
                settled.closed.insert(proposal.id)
                settled.warnings.append(closing)
            }
        }
        return settled
    }

    /// The module's agreed proposals of types and entries, without those a
    /// stored publish names: applied, whatever step of it is still to follow.
    func agreedLive(_ module: SHA256Digest) async -> [TypeProposalBook.Proposal] {
        guard let book = typeProposals else { return [] }
        let agreed = await book.agreed(module: module.hex).filter { $0.change == nil }
        guard !agreed.isEmpty else { return [] }
        let stored = Set(((try? await storedJournals(of: module)) ?? []).flatMap { $0.typeProposals ?? [] })
        return agreed.filter { !stored.contains($0.id) }
    }

    /// The agreed proposals a publish may still apply.
    func agreedOpen(_ module: SHA256Digest, except: Set<String> = []) async -> [TypeProposalBook.Proposal] {
        let gone = except.union(Self.rehearsal?.closed ?? [])
        return await agreedLive(module).filter { !gone.contains($0.id) }
    }

    /// The journals of the module's stored publishes as they are: none is finished.
    private func storedJournals(of module: SHA256Digest) async throws -> [PublishJournal] {
        try await writer.readJournals().compactMap { try? JSONDecoder().decode(PublishJournal.self, from: $0) }
            .filter { $0.module == module }
    }

    /// What the module's stored publishes name is applied now, and told.
    private func noteStoredPublishes(_ module: SHA256Digest) async throws {
        for journal in try await storedJournals(of: module) { await noteApplied(by: journal) }
    }

    /// The fields of `entries` as the registry holds them now; an entry it no
    /// longer has is left out.
    private func registryFields(_ entries: [String: TypeProposalBook.Entry]) async throws -> [String: [String: String]] {
        guard !entries.isEmpty else { return [:] }
        let index = try await writer.readLibraryIndex()
        var fields: [String: [String: String]] = [:]
        for (id, entry) in entries {
            guard let held = index.entries[id] else { continue }
            let object = LibraryProposal.reviewFields(try await writer.readObject(held.entry))
            fields[id] = Dictionary(entry.fields.map { ($0.field, Self.fieldText($0.field, object[$0.field])) },
                                    uniquingKeysWith: { first, _ in first })
        }
        return fields
    }

    /// Closes a proposal its fate closes, and says so; nil for a live one.
    private func close(_ proposal: TypeProposalBook.Proposal, _ fate: ProposalFate, there: [String: SharedDefinition],
                       differs: [String] = [], dry: Bool) async throws -> PublishWarning? {
        func named(_ name: String) -> String { (proposal.entries?[name]).map { "the registry entry \($0.name) (\(name))" } ?? name }
        var note: String, advice = ""
        switch fate {
        case .live: return nil
        case .heldAlready:
            var holders: [String] = []
            if !proposal.names.isEmpty {
                holders.append("the shared types hold it already"
                    + ((try await currentTypeArchive(bits: proposal.bits))?.version.version).map { ", version \($0)" }.orEmpty)
            }
            if !(proposal.entries ?? [:]).isEmpty { holders.append("the registry holds its entries already") }
            note = holders.joined(separator: ", and ")
            let own = proposal.taken == true || proposal.migration != nil ? [] : proposal.names.filter {
                !(there[$0]?.program ?? "").isEmpty && there[$0]?.program != there[$0]?.c
            }
            if !own.isEmpty { note += "; `ghidra_type` with `take_shared` takes \(Self.untaggedNames(own).joined(separator: ", "))" }
        case .changedSince(let name):
            note = proposal.entries?[name] == nil ? "the shared types' \(name) has changed since the proposal was filed"
                : "\(named(name)) has changed since the proposal was filed"
            advice = "; read it again and propose anew"
        case .noLongerOffered(let name):
            note = proposal.entries?[name] == nil ? "the module no longer has \(name) as the voters read it"
                : "the module no longer offers \(named(name)) as the voters read it"
                    + (differs.isEmpty ? "" : ": \(differs.joined(separator: ", ")) differ" + (differs.count == 1 ? "s" : ""))
            advice = "; propose anew what is still wanted"
        }
        if !dry { _ = try await typeProposals?.notApplied(proposal.id, note: note) }
        let told = PublishWarning(.typesRefresh, "proposal \(proposal.id) "
            + (dry ? "will not be applied and will be closed: " : "was not applied and is closed: ") + note + advice)
        // At once: what fails after this one was closed does not lose it.
        if !dry, let module = SHA256Digest(hex: proposal.module) { proposalClosings[module, default: []].append(told) }
        return told
    }

    // MARK: - On the version the publish writes

    /// Types and descriptions as the archive copy in `folder` holds them.
    private func textsHeld(_ module: SHA256Digest, _ names: [String], folder: URL) async throws -> ProposalFate.Found {
        struct Text: Decodable { var c: String; var description: String }
        struct Answer: Decodable { var texts: [String: Text] }
        guard !names.isEmpty else { return .init(archive: [:]) }
        let texts = try JSONDecoder().decode(Answer.self, from: try await mergeCall(module, "/v1/types/merge", body: [
            "archive": folder.path, "read": names])).texts
        return .init(archive: texts.mapValues(\.c), descriptions: texts.mapValues(\.description))
    }

    /// How each of `proposals` stands to the archive copy in `folder`, by its
    /// types alone — without `described`, by those whose C changes.
    private func fates(_ module: SHA256Digest, _ proposals: [TypeProposalBook.Proposal], folder: URL,
                       described: Bool = true) async throws -> [(proposal: TypeProposalBook.Proposal, fate: ProposalFate, missing: [String])] {
        func names(_ proposal: TypeProposalBook.Proposal) -> [String] { described ? proposal.names : Self.changedNames(proposal) }
        let some = proposals.filter { !names($0).isEmpty }
        let found = try await textsHeld(module, Set(some.flatMap(names)).sorted(), folder: folder)
        return some.map { proposal in
            let judged = names(proposal)
            var facts = Self.fateFacts(proposal)
            facts.names = judged
            facts.descriptions = facts.descriptions.filter { judged.contains($0.key) }
            facts.entries = [:]
            // What the module holds is no question any more: it is merged from.
            facts.migration = true
            let missing = judged.filter { name in
                var one = facts
                one.names = [name]
                one.descriptions = facts.descriptions.filter { $0.key == name }
                return ProposalFate.decide(one, found) != .heldAlready
            }
            return (proposal, ProposalFate.decide(facts, found), missing)
        }
    }

    /// The agreed proposals this decision leaves out: the version this publish
    /// writes onto, read before anything is merged into it, is not the one the
    /// refresh compared them with — another module has published since. Nothing
    /// is closed here: the next publish settles them. The refresh has made their
    /// texts the module's own by then, so what only amends a type may go in with
    /// this merge all the same.
    func movedProposals(_ module: SHA256Digest, folder: URL, except: Set<String>) async throws -> MovedProposals {
        var moved = MovedProposals()
        for (proposal, fate, _) in try await fates(module, await agreedOpen(module, except: except), folder: folder) {
            let why: String
            switch fate {
            case .live, .noLongerOffered: continue
            // Its types are there, and its registry entries are still to go.
            case .heldAlready where !(proposal.entries ?? [:]).isEmpty: continue
            case .heldAlready: why = "the shared types took it from another module meanwhile"
            case .changedSince(let name): why = "the shared types' \(name) changed since it was filed"
            }
            moved.ids.insert(proposal.id)
            moved.names.formUnion(Self.changedNames(proposal).map(Self.bareName))
            moved.warnings.append("proposal \(proposal.id) was not applied: \(why); the next publish closes it")
        }
        return moved
    }

    /// Which of the open proposals the merged copy in `folder` holds whole —
    /// those this publish applies, `covered` among them — and, of the others,
    /// what is missing. Without `described`, types whose C stays are not asked
    /// about: their descriptions are not written yet.
    func proposalsIn(_ module: SHA256Digest, folder: URL, covered: [String], except: Set<String>,
                     described: Bool = true) async throws -> (applied: [String], waiting: [String]) {
        var applied: [String] = [], waiting: [String] = []
        for (proposal, fate, missing) in try await fates(module, await agreedOpen(module, except: except), folder: folder,
                                                           described: described) {
            if fate == .heldAlready || covered.contains(proposal.id) {
                applied.append(proposal.id)
            } else {
                waiting.append("proposal \(proposal.id) waits: this publish does not bring "
                    + "\(Self.untaggedNames(missing).sorted().joined(separator: ", ")) to the shared types as agreed")
            }
        }
        return (applied.sorted(), waiting)
    }

    // MARK: - Told to the holder

    /// An agreed proposal of the module that waits for its publish.
    public struct WaitingProposal: Codable, Equatable, Sendable {
        public var id: String
        public var types: [String]?
        /// Registry entries by name.
        public var entries: [String]?
        public var settledBy = "ghidra_publish"

        enum CodingKeys: String, CodingKey {
            case id, types, entries
            case settledBy = "settled_by"
        }
    }

    /// From the book and the journals alone: no owner and no archive is asked (§9.1).
    func proposalsWaiting(_ module: SHA256Digest) async -> [WaitingProposal] {
        await agreedLive(module).sorted { $0.id < $1.id }.map { proposal in
            let types = Self.untaggedNames(proposal.names).sorted()
            let entries = (proposal.entries ?? [:]).values.map(\.name).sorted()
            return WaitingProposal(id: proposal.id, types: types.isEmpty ? nil : types, entries: entries.isEmpty ? nil : entries)
        }
    }
}

private extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}
