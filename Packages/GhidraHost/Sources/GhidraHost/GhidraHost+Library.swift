import CodeAnalysis
import Foundation

// The library registry applied to a module (`Design/LIBRARY_REGISTRY_PLAN.md`
// §4): the owner hashes the program's functions against the registry's
// bodies, the host decides what each match calls for, and the owner applies
// the entries under the host's lease.

extension GhidraHost {
    /// What a client asks of a module's matches with the registry.
    public struct LibraryRequest: Codable, Equatable, Sendable {
        public enum Action: String, Codable, Sendable {
            /// The matches and what each calls for; nothing written.
            case status
            /// Every match that applies by itself, or the one at `address`.
            case apply
            /// The entry `id` is not offered for the function at `address` again.
            case decline
            /// `candidates` are proposed for the registry, `remove` no longer: in the
            /// project only, and the next publish decides.
            case candidate
            /// One entry: its review and its history.
            case entry
            /// A citation of a body's constant: `change`, read as a citation. A
            /// change of the registry itself is a proposal's (`TypeProposalBook`).
            case cite
        }

        public var action: Action
        public var address: String?
        public var id: String?
        /// Why a candidate is taken as a variant, or why an entry is declined.
        public var reason: String?
        public var candidates: [LibraryCandidate]?
        /// The addresses of functions that are candidates no longer.
        public var remove: [String]?
        public var change: LibraryChange?
        /// `apply` at `address` puts the entry's text in the project, in place of
        /// the function's own, for a review that goes on writing over it.
        public var takeText: Bool?
        /// Answer what the apply would do and write nothing: each entry is
        /// applied in its transaction and rolled back.
        public var dryRun: Bool?

        public init(action: Action, address: String? = nil, id: String? = nil, reason: String? = nil,
                    candidates: [LibraryCandidate]? = nil, remove: [String]? = nil, dryRun: Bool? = nil,
                    change: LibraryChange? = nil, takeText: Bool? = nil) {
            self.takeText = takeText
            self.candidates = candidates
            self.remove = remove
            self.change = change
            self.action = action
            self.address = address
            self.id = id
            self.reason = reason
            self.dryRun = dryRun
        }
    }

    /// A function proposed for the registry, and whose library it is: edk2, amd or intel.
    public struct LibraryCandidate: Codable, Equatable, Sendable {
        public var address: String
        public var kind: String
        /// An assert routine: the codes it is called with make variants of the
        /// entries that call it, not functions of their own.
        public var assertRoutine: Bool?
        /// The entry the function is, as the host found: its text is offered to it.
        var entry: Entry?

        struct Entry: Codable, Equatable, Sendable {
            var id: String
            var version: Int
            var kind: String
        }

        enum CodingKeys: String, CodingKey {
            case address, kind, entry
            case assertRoutine = "assert_routine"
        }

        public init(address: String, kind: String, assertRoutine: Bool? = nil) {
            self.address = address
            self.kind = kind
            self.assertRoutine = assertRoutine
        }
    }

    /// A constant where the function and an entry of its shape differ.
    public struct LibraryConstant: Codable, Equatable, Sendable {
        public var offset: String
        public var operand: Int
        public var value: String
        public var entryValue: String
        /// The value is the argument of a call to an assert routine.
        public var isAssert: Bool

        private enum CodingKeys: String, CodingKey {
            case offset, operand, value
            case entryValue = "entry_value"
            case isAssert = "assert"
        }
    }

    /// What one match calls for.
    public struct LibraryStep: Codable, Equatable, Sendable {
        public var address: String
        /// The function's name now and the entry's.
        public var name: String
        public var entryName: String
        public var id: String
        public var version: Int
        /// `link`: the function holds the entry's number, and its name and
        /// signature for its callers to print. Everything else is the entry's.
        public var mode: String?
        /// `unnamed`, `named`, `copy`, `newer_version`, `assert_codes`, `applied`,
        /// `edited`, `candidate`, `short_candidate`, `several`, `waits_for`, `calls_unknown`, `reference_bytes`,
        /// `global`, `callee_differs`, `refuted`, `duplicate` or `declined`.
        public var state: String
        public var codes: [String]?
        public var differences: [LibraryConstant]?
        public var why: String?
        /// What the function's own review lacks — the live program's, read by
        /// the owner.
        public var gaps: [String]?
        /// What the entry's review lacks, filled by the host from the entry
        /// object for the steps a decision is made about.
        public var entryGaps: [String]?
        /// The project holds a review's text of this function that nothing
        /// offers: once linked, a reader is shown the entry's.
        public var ownText: Bool?

        private enum CodingKeys: String, CodingKey {
            case address, name, id, version, mode, state, codes, differences, why, gaps
            case ownText = "own_text"
            case entryName = "entry_name"
            case entryGaps = "entry_gaps"
        }
    }

    /// A module's matches with the registry, sorted by what they call for.
    public struct LibraryPlan: Codable, Equatable, Sendable {
        public var entries: Int
        public var hashed: Int
        /// Functions carrying the current version of their entry.
        public var applied: [LibraryStep] = []
        /// Matches that link by themselves: a body the registry holds is the
        /// entry's, whatever the project wrote on it.
        public var toApply: [LibraryStep] = []
        /// Functions applied from an entry and edited since: the review's now.
        public var edited: [LibraryStep] = []
        /// Bodies of an entry's shape with other constants: other functions
        /// until an agent says why they are not.
        public var candidates: [LibraryStep] = []
        public var declined: [LibraryStep] = []
        /// Functions whose body the registry gave back: the module keeps the
        /// text, and the function stops being offered as a library function.
        public var released: [LibraryStep] = []
        /// Functions the project says are linked, and the facts say are not
        /// that entry's: a publish stores them as the module's own.
        public var refuted: [LibraryStep] = []
        /// Further copies of a routine the module holds more than once: one
        /// function has the entry's name, and no other can take it.
        public var duplicates: [LibraryStep] = []
        /// The functions with an edit of a review, by address, whatever they are.
        var edits: Set<String> = []

        private enum CodingKeys: String, CodingKey {
            case entries, hashed, applied, edited, candidates, declined, released, refuted, duplicates
            case toApply = "to_apply"
        }
    }

    // MARK: - Deciding

    /// `<size>-<full>` of a body key: what bodies that differ only in constants share.
    static func shape(of key: String) -> String {
        key.split(separator: "-").prefix(2).joined(separator: "-")
    }

    /// The masked shape of every short body the registry holds, with the
    /// entries that have one: what a short function of another module, whose
    /// references sit elsewhere, is near to.
    func shortShapes(_ index: LibraryIndex) async -> [String: [String]] {
        var shapes: [String: [String]] = [:]
        for (id, entry) in index.entries {
            for variant in entry.variants where LibraryBody.isShort(key: variant.body.key) {
                guard let digest = variant.code, let code = try? await writer.readObject(digest),
                      let read = try? JSONDecoder().decode(LibraryShortShape.Code.self, from: code),
                      let shape = LibraryShortShape.shape(read.instructions) else { continue }
                if !(shapes[shape] ?? []).contains(id) { shapes[shape, default: []].append(id) }
            }
        }
        return shapes.mapValues { $0.sorted() }
    }

    // MARK: - Asking the owner

    /// A write on the registry itself: the store's rows, naming the module the
    /// write was asked from and the reason it was asked with.
    private static func naming(_ result: LibraryWriteResult, module: SHA256Digest,
                               reason: String?) -> LibraryWriteResult {
        func named(_ rows: [LibraryWriteResult.Change]) -> [LibraryWriteResult.Change] {
            rows.map { row in
                var row = row
                row.module = row.module ?? module
                row.reason = row.reason ?? reason
                return row
            }
        }
        var result = result
        result.added = named(result.added)
        result.updated = named(result.updated)
        result.takenOut = result.takenOut.map(named)
        return result
    }

    /// The registry against the module: an answer for `ghidra_library` and
    /// `ghidra_library_apply`, and what `ghidra_create` applies.
    public func library(_ module: SHA256Digest, _ request: LibraryRequest, holder: String? = nil) async throws -> Data {
        switch request.action {
        case .apply, .decline, .candidate:
            guard request.dryRun != true else { break }
            // Every step of it, whatever becomes of the call (M15).
            return try await Self.toItsEnd { try await self.librarySteps(module, request, holder: holder) }
        case .status, .entry, .cite: break
        }
        return try await librarySteps(module, request, holder: holder)
    }

    private func librarySteps(_ module: SHA256Digest, _ request: LibraryRequest, holder: String?) async throws -> Data {
        // What writes the module's program needs it in work; the registry's
        // own entries and a read do not.
        switch request.action {
        case .apply, .decline, .candidate:
            try await settleWritesOf(holder, module)
            try requireLease(module, holder: holder)
        case .status, .entry: try tellClosed(module, holder: holder)
        case .cite: break
        }
        // The plan takes a while: its write goes in under this lease or not at all.
        let allowed = leaseBook.leases[module.hex]
        switch request.action {
        case .cite:
            guard var change = request.change else {
                throw GhidraHostError(.refused, "no citation named", status: 400)
            }
            change.action = .cite
            let result = try await writer.changeLibrary(change, by: "agent", module: module,
                                                        dryRun: request.dryRun ?? false)
            return try JSONSerialization.data(withJSONObject: try Self.plain(Self.naming(result, module: module, reason: change.reason)),
                                              options: [.sortedKeys])
        case .entry:
            guard let id = request.id else { throw GhidraHostError(.refused, "name the entry by `id`", status: 400) }
            let index = try await writer.readLibraryIndex()
            guard let held = index.entries[id] else {
                throw GhidraHostError(.refused, "the registry holds no entry \(id)", status: 404)
            }
            let object = try await writer.readObject(held.entry)
            let (lighter, parts) = LibraryEntryParts.lighter(object)
            let review = try JSONSerialization.jsonObject(with: lighter)
            var answer: [String: Any] = ["id": id, "index": try Self.plain(held), "review": review,
                                         "gaps": LibraryEntryReview.gaps(of: object)]
            if !parts.isEmpty {
                answer["function_parts"] = parts.mapValues { ["items": $0.items, "bytes": $0.bytes] }
            }
            if let history = try await writer.readLibraryHistory(id: id) { answer["history"] = try Self.plain(history) }
            return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
        case .candidate:
            var candidates = request.candidates ?? []
            let remove = request.remove ?? []
            guard !candidates.isEmpty || !remove.isEmpty else {
                throw GhidraHostError(.refused, "name the functions: `functions`, each with its `kind`, or `remove`", status: 400)
            }
            if let family = (try? project(module).state()).flatMap(Self.ecFamily),
               let other = candidates.first(where: { !LibraryIndex.takes(kind: $0.kind, ecFamily: family.id) }) {
                throw GhidraHostError(.refused, "\(other.address): `\(other.kind)` is a routine of ITE's chips, and this module "
                    + "is of family \(family.id): its functions are `toolchain` or the module's own (§18 W13)", status: 400)
            }
            // A candidate is a function new to the registry. One it holds already
            // is bound to its entry, and a change to it offers itself at a publish.
            if !candidates.isEmpty {
                let (plan, index) = try await libraryPlan(module)
                let held = plan.toApply + plan.applied + plan.edited + plan.duplicates
                    + plan.candidates.filter { ["waits_for", "calls_unknown"].contains($0.state) }
                // Identified as an entry: what the project says of it is offered
                // to that entry (F14). The owner refuses one that says nothing.
                let identified = plan.toApply + plan.applied
                for position in candidates.indices {
                    let candidate = candidates[position]
                    // An entry holding no C learns it from a marked review here at
                    // the next publish, as an addition (issue 6feea19a): the mark is
                    // what makes the owner offer it.
                    if let step = held.first(where: { $0.address.caseInsensitiveCompare(candidate.address) == .orderedSame }),
                       try await Self.holdsText(step.id, writer: writer) {
                        if identified.contains(where: { $0.address == step.address && $0.id == step.id }) {
                            candidates[position].entry = .init(id: step.id, version: step.version,
                                                               kind: index.entries[step.id]?.kind ?? candidate.kind)
                            continue
                        }
                        throw GhidraHostError(.refused, "the function at \(candidate.address) is entry \(step.id) (\(step.entryName)) "
                            + "of the registry already: no candidate. A change to it offers itself at a publish", status: 409)
                    }
                }
            }
            return try await write(module, "/v1/library/candidate", body: try JSONSerialization.data(
                withJSONObject: ["items": try Self.plain(candidates), "remove": remove]), byHost: true, allowedBy: allowed)
        case .status:
            let (plan, _) = try await libraryPlan(module)
            return try JSONSerialization.data(withJSONObject: try Self.plain(plan), options: [.sortedKeys])
        case .decline:
            guard let address = request.address else {
                throw GhidraHostError(.refused, "name the function by `address`", status: 400)
            }
            let (plan, _) = try await libraryPlan(module)
            guard let id = try Self.declineTarget(plan, address: address, id: request.id) else {
                if let asked = request.id {
                    throw GhidraHostError(.refused, "entry \(asked) does not match the function at \(address): "
                        + "`ghidra_library` lists the entries that do", status: 404)
                }
                throw GhidraHostError(.refused, "no entry matches the function at \(address)", status: 404)
            }
            // Its linked callers no longer call what their entries do, and leave
            // them in the same write (D2).
            let index = try await writer.readLibraryIndex()
            let leaving = try await unlinked(declining: id, at: address, in: module, index: index)
            // A dry run answers what the decline would leave, and writes nothing.
            if request.dryRun == true {
                var answer = Self.dryDecline(plan, address: address, id: id)
                if !leaving.isEmpty { answer["unlinked"] = try Self.plain(leaving) }
                return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
            }
            // The entry goes with it: a function that only links to it has no
            // text of its own, and keeps the entry's when the link goes.
            var fields: [String: Any] = ["address": address, "id": id, "reason": request.reason ?? "", "by": "agent"]
            if let held = index.entries[id] {
                fields["entry"] = try JSONSerialization.jsonObject(with: try await writer.readObject(held.entry))
                fields["version"] = held.version
            }
            if !leaving.isEmpty { fields["unlink"] = try await leaveItems(leaving, index: index) }
            let body = try JSONSerialization.data(withJSONObject: fields)
            let answer = try await write(module, "/v1/library/decline", body: body, byHost: true, allowedBy: allowed)
            guard !leaving.isEmpty, var said = try JSONSerialization.jsonObject(with: answer) as? [String: Any] else { return answer }
            said["unlinked"] = try Self.plain(leaving)
            return try JSONSerialization.data(withJSONObject: said, options: [.sortedKeys])
        case .apply:
            // Linking entries, as an open does, is no review of this module.
            let before = request.address == nil ? (try? project(module).state())?.reviewed : nil
            defer {
                if let before, var state = try? project(module).state(), state.reviewed != before {
                    state.reviewed = before
                    try? project(module).write(state)
                }
            }
            let (plan, index) = try await libraryPlan(module)
            // A review's edit is no match to link over: it goes as the entry's
            // next version, or `take_text` drops it by name.
            var steps = plan.toApply.filter { !plan.edits.contains($0.address) }
            if let address = request.address {
                steps = try Self.chosen(plan, address: address, id: request.id, reason: request.reason)
                if request.takeText != true, let step = steps.first {
                    try Self.refuseOverText(step, edited: plan.edits.contains(step.address))
                }
            }
            var answer = try Self.plain(plan) as? [String: Any] ?? [:]
            // A dry run's results read like an apply's: the answer says it was
            // one, or a reader takes the names and marks for written (issue
            // c6aea112).
            if request.dryRun == true { answer["dry_run"] = true }
            // What the registry gave back goes with a plain apply and an open.
            // Two writes then, which a publish takes as one.
            if request.address == nil, !plan.released.isEmpty, request.dryRun != true {
                let linking = steps
                return try await asOneWrite(module, allowedBy: allowed) {
                    answer["released"] = try await releaseGivenBack(module, plan: plan, index: index, allowedBy: allowed)
                    answer["results"] = [Any]()
                    if !linking.isEmpty {
                        let body = try JSONSerialization.data(withJSONObject: [
                            "items": try await linkItems(linking, index: index, request: request)])
                        let applied = try JSONSerialization.jsonObject(
                            with: try await write(module, "/v1/library/apply", body: body, byHost: true, allowedBy: allowed))
                        answer["results"] = (applied as? [String: Any])?["items"] as? [[String: Any]] ?? []
                    }
                    return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
                }
            }
            guard !steps.isEmpty else {
                answer["results"] = []
                return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
            }
            let items = try await linkItems(steps, index: index, request: request)
            let body = try JSONSerialization.data(withJSONObject: ["items": items])
            // A function named is a review's decision; linking every match is
            // what an open does, and a text taken for a write is part of that.
            let path = request.dryRun == true ? "/v1/library/apply?dry_run=1"
                : request.address != nil && !Self.passesHold ? "/v1/library/apply?review=1" : "/v1/library/apply"
            let applied = try JSONSerialization.jsonObject(with: try await write(module, path, body: body, byHost: true, allowedBy: allowed))
            let results = (applied as? [String: Any])?["items"] as? [[String: Any]] ?? []
            // One function was asked for: what failed is the call's own answer.
            if request.address != nil, let row = results.first, row["ok"] as? Bool == false {
                let refused = row["refused"] as? Bool == true
                throw GhidraHostError(refused ? .refused : .owner,
                                      "\(row["error"] as? String ?? "not linked"). Nothing was changed",
                                      status: refused ? 409 : 500)
            }
            answer["results"] = results
            return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
        }
    }

    /// D1: what a review wrote goes only where the call says so.
    static func refuseOverText(_ step: LibraryStep, edited: Bool) throws {
        guard edited || step.ownText == true else { return }
        throw GhidraHostError(.refused, "the function at \(step.address) holds text of a review, and linking it to "
            + "\(step.entryName) would put that text out of sight: `take_text: true` replaces it with the entry's, and "
            + (edited ? "a publish offers it as the entry's next version" : "`ghidra_library_candidate` offers it to the registry")
            + ". Nothing was changed", status: 409)
    }

    /// What the owner's `/v1/library/apply` takes for these steps.
    func linkItems(_ steps: [LibraryStep], index: LibraryIndex, request: LibraryRequest) async throws -> [[String: Any]] {
        var items: [[String: Any]] = []
        for step in steps {
            guard let held = index.entries[step.id] else { continue }
            var item: [String: Any] = [
                "address": step.address, "id": step.id, "version": held.version,
                "entry": try JSONSerialization.jsonObject(with: try await writer.readObject(held.entry)),
                // `take_text` brings the entry's text to the function: its own
                // goes, and what the review writes next stands on the entry's.
                "mode": request.takeText == true && request.address != nil
                    ? (step.codes == nil ? "whole" : "variant") : "link"
            ]
            item["codes"] = step.codes
            if request.address != nil {
                item["reason"] = request.reason
                // One decompile, for the one function a reader asked about;
                // applying every match — an open does — pays nothing.
                item["leftovers"] = true
            }
            items.append(item)
        }
        return items
    }

    /// The entry a decline at `address` names: `id` when given, else the one
    /// matching there — declined already included, so a decline said twice
    /// answers the same rather than "no entry".
    /// An `id` no entry at `address` has is none: declining it would leave
    /// the entry that does match to be linked later.
    static func declineTarget(_ plan: LibraryPlan, address: String, id: String?) throws -> String? {
        let all = plan.toApply + plan.candidates + plan.applied + plan.edited + plan.duplicates + plan.declined
        let here = all.filter { $0.address.caseInsensitiveCompare(address) == .orderedSame }
        if let id { return here.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame })?.id }
        // The one it is linked to or would be, before those it only resembles.
        if let first = here.first, (plan.toApply + plan.applied + plan.edited).contains(where: { $0.address == first.address }) {
            return (plan.applied + plan.edited + plan.toApply).first { $0.address == first.address }?.id
        }
        let ids = Set(here.map(\.id))
        guard ids.count < 2 else {
            throw GhidraHostError(.refused, "\(ids.count) entries are listed for the function at \(address): name one by `id` — "
                + here.map { "\($0.id) (\($0.entryName))" }.joined(separator: ", "), status: 409)
        }
        return here.first?.id
    }

    /// What a decline would answer, for a dry run: the entries declined at
    /// `address` with `id` among them. Nothing is written.
    static func dryDecline(_ plan: LibraryPlan, address: String, id: String) -> [String: Any] {
        var declined = plan.declined
            .filter { $0.address.caseInsensitiveCompare(address) == .orderedSame }.map(\.id)
        if !declined.contains(id) { declined.append(id) }
        return ["address": address, "id": id, "declined": declined, "dry_run": true]
    }

    /// The entries this module is the source of learn what their data references
    /// point at. A linked function offers no review, so nothing else tells them.
    func teachEntryBytes(_ module: SHA256Digest, facts: OwnerCalls.Facts, rev: Int?, by: String?) async throws {
        let index = try await writer.readLibraryIndex()
        var unlearned: [String: (id: String, name: String, kind: String?, body: LibraryBody)] = [:]
        for (id, entry) in index.entries {
            for variant in entry.variants where variant.module == module && variant.referenceBytes == nil {
                unlearned[variant.body.key] = (id, entry.name, entry.kind, variant.body)
            }
        }
        guard !unlearned.isEmpty else { return }
        let proposals = facts.functions.compactMap { function -> LibraryProposal? in
            guard let bytes = function.referenceBytes, let held = function.body.flatMap({ unlearned[$0] }) else { return nil }
            return LibraryProposal(body: held.body, name: held.name, kind: held.kind ?? "", address: function.address,
                                   entry: Data("{}".utf8), referenceBytes: bytes, teachesBytesOnly: true)
        }
        guard !proposals.isEmpty else { return }
        _ = try await writer.writeLibraryEntries(module: module, rev: rev, by: by, proposals: proposals, take: .none, language: nil)
    }

    /// What a publish must tell the registry so that no link reads an entry with
    /// no text. A function that becomes a link to an entry holding no function
    /// records its C there when its review in this module is the entry's — the
    /// owner's offer of a linked function that `withoutLinked` keeps, so nothing
    /// is added here — or only adds to it, or when an administrator takes this
    /// module's review of it; those two are the entry's next version. Any other is a
    /// refusal of the whole publish: a library function's text is never kept in
    /// a module, a link with none reads as nothing, and a C whose review differs
    /// from the entry's would carry a replacement nobody took.
    static func completions(_ raw: Data, module: SHA256Digest, offer: [LibraryProposal], offered: [LibraryProposal], reviewed: Bool,
                            take: LibraryTake, writer: any AnalysisWriter) async throws
        -> (proposals: [LibraryProposal], refused: [LibraryRefusal.Row]) {
        let index = try await writer.readLibraryIndex()
        // A short body bound to an entry with its data elsewhere offers its
        // code, which the registry joins to the entry as a variant.
        let joining = if let readings {
            try await readings.joining(raw, index: index, module: module, writer: writer)
        } else {
            try await readJoining(ModuleFormat.Export(raw), index: index, module: module, writer: writer)
        }
        let links = if let readings {
            try await readings.entries(raw, index: index, writer: writer)
        } else {
            try await Self.stored(raw, writer: writer).entries
        }
        guard !links.isEmpty else { return (joining, []) }
        let names = await readings?.names(raw, index: index) ?? Self.functionNames(raw)
        let offeredAt = Set(offered.compactMap { Self.addressValue($0.address) })
        var proposals: [LibraryProposal] = [], refused: [LibraryRefusal.Row] = []
        for (address, id) in links.sorted(by: { $0.key < $1.key }) {
            guard let at = Self.addressValue(address), !offeredAt.contains(at), let held = index.entries[id] else { continue }
            let object = try await writer.readObject(held.entry)
            guard let fields = (try? JSONSerialization.jsonObject(with: object)) as? [String: Any],
                  fields["function"] == nil else { continue }
            let name = names[at] ?? held.name
            let lacks = "it would link to the entry \(id), which holds no C"
            guard reviewed else {
                refused.append(.init(address: address, name: name, why: lacks + ", and a publish with no review cannot record it"))
                continue
            }
            guard let own = offer.first(where: { Self.addressValue($0.address) == at }),
                  LibraryProposal.hasFunctionText(own.entry) else {
                refused.append(.init(address: address, name: name, why: lacks
                    + ", and this module offers no review of it the registry could record (short of the bar, or not marked): "
                    + "bring the review to the bar and mark it with `ghidra_library_candidate`, or take the entry's text "
                    + "with `ghidra_library_apply` and `take_text`"))
                continue
            }
            // What only adds to the entry is its next version, from any module; a
            // replacement only an agreed proposal takes.
            if take.all || take.reasons[id] != nil || LibraryProposal.onlyAdds(to: object, offered: own.entry) {
                var taken = own
                taken.entry = LibraryProposal.keepingReasons(own.entry, in: object)
                taken.basedOn = id
                taken.base = held.version
                taken.linked = false
                proposals.append(taken)
                continue
            }
            let changed = LibraryProposal.changedFields(from: object, to: own.entry)
                .filter { !["body", "constants", "function", "equates"].contains($0) }
            refused.append(.init(address: address, name: name, why: lacks
                + ", and its review here differs from the entry's (" + changed.joined(separator: ", ") + "): "
                + "take the entry's text with `ghidra_library_apply` and `take_text`, or, if the entry is the "
                + "wrong one, propose this module's review with `ghidra_type_propose`", entry: id))
        }
        return (joining + proposals, refused)
    }

    /// Whether the entry `id` holds its function's C; true for no such entry.
    static func holdsText(_ id: String, writer: any AnalysisWriter) async throws -> Bool {
        guard let held = try await writer.readLibraryIndex().entries[id] else { return true }
        return LibraryProposal.hasFunctionText(try await writer.readObject(held.entry))
    }

    /// The bodies the registry holds with no code take it from this module.
    func teachEntryCode(_ module: SHA256Digest, artifact: Data, rev: Int?, by: String?) async throws -> LibraryWriteResult? {
        let index = try await writer.readLibraryIndex()
        let artifact = ModuleFormat.Export(artifact)
        let proposals = ModuleFormat.teachings(
            artifact, index: index, code: try await Self.libraryCode(artifact, index: index, writer: writer),
            groups: try await writer.languageGroups(for: index), from: module).map(\.proposal)
        guard !proposals.isEmpty else { return nil }
        return try await writer.writeLibraryEntries(module: module, rev: rev, by: by, proposals: proposals, take: .none, language: nil)
    }

    /// The entries this module is the source of, from before entries recorded
    /// their equates, learn the ones their C already prints. A linked function
    /// offers no review, so nothing else tells them. The project still holds
    /// its equates, and its C prints them.
    func teachEntryEquates(_ module: SHA256Digest, artifact: Data, rev: Int?, by: String?) async throws {
        let index = try await writer.readLibraryIndex()
        var unlearned: [(id: String, row: LibraryIndexEntry, body: LibraryBody, object: Data)] = []
        for (id, entry) in index.entries {
            guard let body = entry.variants.first(where: { $0.module == module })?.body,
                  let object = try? await writer.readObject(entry.entry),
                  let fields = (try? JSONSerialization.jsonObject(with: object)) as? [String: Any],
                  fields["equates"] == nil, fields["function"] != nil else { continue }
            unlearned.append((id, entry, body, object))
        }
        guard !unlearned.isEmpty,
              let read = (try? JSONSerialization.jsonObject(with: artifact)) as? [String: Any] else { return }
        let equates = read["equates"] as? [[String: Any]] ?? []
        guard !equates.isEmpty else { return }
        var byBody: [String: [String: Any]] = [:]
        for function in read["functions"] as? [[String: Any]] ?? [] {
            if let key = function["body"] as? String { byBody[key] = function }
        }
        let proposals = unlearned.compactMap { held -> LibraryProposal? in
            guard let function = byBody[held.body.key], let address = function["entry"] as? String,
                  let entry = Self.withEquatesItPrints(held.object, of: function, in: equates) else { return nil }
            return LibraryProposal(body: held.body, name: held.row.name, kind: held.row.kind ?? "", address: address,
                                   entry: entry, basedOn: held.id, base: held.row.version)
        }
        guard !proposals.isEmpty else { return }
        _ = try await writer.writeLibraryEntries(module: module, rev: rev, by: by, proposals: proposals, take: .none, language: nil)
    }

    /// The held entry with the equates both its C and the project's print, nil
    /// if none. A name only the project prints is a change, and asks a reason.
    static func withEquatesItPrints(_ held: Data, of function: [String: Any], in equates: [[String: Any]]) -> Data? {
        guard var object = (try? JSONSerialization.jsonObject(with: held)) as? [String: Any],
              let c = (object["function"] as? [String: Any])?["c"] as? String,
              let printed = printedEquates(of: function, in: equates) else { return nil }
        let both = printed.filter { row in
            guard let name = row["name"] as? String else { return false }
            return c.range(of: "\\b\(NSRegularExpression.escapedPattern(for: name))\\b", options: .regularExpression) != nil
        }
        guard !both.isEmpty else { return nil }
        object["equates"] = both
        return try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
    }

    /// The step `ghidra_library_apply` names by address: a match that links by
    /// itself; a candidate, with a reason where its constants differ; or a
    /// dirty function, which stops being dirty and offers nothing.
    static func chosen(_ plan: LibraryPlan, address: String, id: String?, reason: String?) throws -> [LibraryStep] {
        func at(_ steps: [LibraryStep]) -> LibraryStep? {
            steps.first { $0.address.caseInsensitiveCompare(address) == .orderedSame && (id == nil || $0.id == id) }
        }
        let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let step = at(plan.toApply) { return [step] }
        if let step = at(plan.duplicates) {
            throw GhidraHostError(.refused, "the function at \(address) stays as it is: " + (step.why ?? "a copy"), status: 409)
        }
        if var step = at(plan.candidates) {
            if id == nil, ["several", "short_candidate"].contains(step.state) {
                let fitting = plan.candidates.filter {
                    $0.state == step.state && $0.address.caseInsensitiveCompare(address) == .orderedSame
                }
                if fitting.count > 1 {
                    throw GhidraHostError(.refused, "\(fitting.count) entries fit the function at \(address): name one by `id` — "
                        + fitting.map { "\($0.id) (\($0.entryName))" }.joined(separator: ", "), status: 409)
                }
            }
            if ["short_candidate", "several", "calls_unknown"].contains(step.state) { return [step] }
            if ["waits_for", "global", "reference_bytes"].contains(step.state) {
                throw GhidraHostError(.refused, "the function at \(address) cannot link to \(step.entryName) now: "
                    + (step.why ?? step.state), status: 409)
            }
            // Another callee is another function, whatever a reason says: the
            // store would not hold it as the entry's link.
            if step.state == "callee_differs" {
                throw GhidraHostError(.refused, "the function at \(address) is not \(step.entryName): "
                    + (step.why ?? "it calls other functions than the entry") + "; review it as a function of its own",
                    status: 409)
            }
            guard !reason.isEmpty else {
                throw GhidraHostError(.refused, "the function at \(address) holds other constants than "
                    + "\(step.entryName): say in `reason` why they make no difference, or review it as a "
                    + "function of its own", status: 409)
            }
            step.codes = step.differences?.map(\.value)
            return [step]
        }
        if var step = at(plan.edited) ?? at(plan.applied) ?? at(plan.declined) {
            step.mode = "link"
            return [step]
        }
        throw GhidraHostError(.refused, "no registry entry matches the function at \(address)", status: 404)
    }

    /// Whether the module's running owner holds a program the store has not
    /// got — modified after the last publish — and nil when no owner runs for
    /// it.
    public func ownerHasUnpublishedWrites(_ module: SHA256Digest) async throws -> Bool? {
        let project = self.project(module)
        beginCall(module)
        // A look of the server's, no use (M10).
        defer { endCall(module, used: false) }
        guard project.exists, ends[module] == nil, let record = await runningOwner(project) else { return nil }
        let hello = try await Self.ask(record.port, OwnerCalls.hello, timeout: 10)
        return Self.holdsUnpublishedWrites(writes: hello.writes, published: (try? project.state())?.published)
    }

    /// The program's count of writes against the one the last publish recorded.
    /// A publish made before the count existed recorded none: any count at all
    /// is then work done since.
    static func holdsUnpublishedWrites(writes: Int, published: ProjectState.Published?) -> Bool {
        writes > (published?.writes ?? 0)
    }

    /// The group a module's types and registry entries belong to — `Ia32`,
    /// `X64` or `Nds32` (an EC module) — for a module with a project here;
    /// nil for one this host has no project of.
    func moduleGroup(_ module: SHA256Digest) -> String? {
        guard let state = try? project(module).state() else { return nil }
        return Self.typeGroup(state)
    }

    /// The entries of another language than `module`'s (`LibraryIndex.foreign`).
    /// A module with no analysis stored yet is known by its project.
    func foreignEntries(_ index: LibraryIndex, for module: SHA256Digest) async throws -> Set<String> {
        var groups = try await writer.languageGroups(for: index)
        let named = Set(index.entries.values.flatMap { [$0.source.module] + $0.variants.map(\.module) })
        for each in named.union([module]) where groups[each] == nil {
            groups[each] = moduleGroup(each).flatMap { Self.languageGroups[$0] }
        }
        let family = (try? project(module).state()).flatMap(Self.ecFamily)?.id
        return index.foreign(to: groups[module], groups: groups, ecFamily: family)
    }

    private static let languageGroups = ["Ia32": "x86:32", "X64": "x86:64", "Nds32": "NDS32:32", "I8051": "8051:16"]

    /// What the module offers the registry, without a function whose body,
    /// variant or base is an entry of the other width: it stays the module's
    /// own, as a function no entry matched would.
    func ownWidth(_ proposals: [LibraryProposal], module: SHA256Digest) async throws -> [LibraryProposal] {
        guard !proposals.isEmpty else { return proposals }
        let index = try await writer.readLibraryIndex()
        return Self.ownWidth(proposals, index: index, foreign: try await foreignEntries(index, for: module))
    }

    static func ownWidth(_ proposals: [LibraryProposal], index: LibraryIndex, foreign: Set<String>) -> [LibraryProposal] {
        guard !foreign.isEmpty else { return proposals }
        return proposals.filter { proposal in
            if proposal.linked { return true }
            let named = (proposal.body.isShort ? [] : index.holders(of: proposal.body.key))
                + [proposal.variantOf, proposal.basedOn].compactMap { $0 }
            return !named.contains(where: foreign.contains)
        }
    }

    /// The offer with an edit only the C shows — a decompiler temporary named
    /// or typed in an entry's body by the module its C came from — kept back
    /// where another module of this size holds the entry: such an edit is the
    /// entry's next version only from its sole holder, and never refuses a
    /// publish (the person, 2026-11-16).
    func keepingSharedBodies(_ proposals: [LibraryProposal], module: SHA256Digest) async throws -> [LibraryProposal] {
        try await keptSharedBodies(proposals, module: module).proposals
    }

    /// The same, with what it kept back: each entry's name and the other
    /// modules that hold it, for `library_kept_in_module`.
    func keptSharedBodies(_ proposals: [LibraryProposal], module: SHA256Digest) async throws
        -> (proposals: [LibraryProposal], kept: [String]) {
        guard !proposals.isEmpty else { return (proposals, []) }
        let index = try await writer.readLibraryIndex()
        let bits = moduleGroup(module) ?? "X64"
        // Who else holds them, in one pass over the modules.
        let edited = Set(proposals.filter { !$0.linked }.compactMap(\.basedOn)).filter { index.entries[$0] != nil }
        let holders = try await entryHolders(edited.sorted(), in: index, module: module, bits: bits)
        var kept: [LibraryProposal] = []
        var names: [String] = []
        for var proposal in proposals {
            if !proposal.linked, let id = proposal.basedOn, let held = index.entries[id], let others = holders[id] {
                let object = try await writer.readObject(held.entry)
                let source = LibrarySource(module: module, address: proposal.address, rev: nil, by: nil)
                if LibraryProposal.sameReview(object, proposal.entry),
                   LibraryProposal.editsBody(proposal.entry, in: object, heldSource: held.source, source: source) {
                    proposal.keepsEntryBody = true
                    names.append("\(held.name) (also held by \(others.joined(separator: ", ")))")
                }
            }
            kept.append(proposal)
        }
        return (kept, names.sorted())
    }

    /// A Codable value as plain JSON objects, to put beside the owner's own.
    /// For each conflicting entry, by id: every field the module's review
    /// changes, as the entry holds it and as the module offers it. The
    /// function is its C — the rest of it is the body's own; any other field
    /// is its JSON, a text field its text.
    static func conflictFields(_ conflicts: [LibraryWriteResult.Conflict], offered: [LibraryProposal],
                               writer: AnalysisWriter) async throws -> [String: [[String: String]]] {
        let index = try await writer.readLibraryIndex()
        let wanted = Set(conflicts.map(\.id))
        var found: [String: [[String: String]]] = [:]
        for proposal in offered {
            let candidates = index.holders(of: proposal.body.key) + [proposal.variantOf,
                              proposal.body.isShort ? proposal.basedOn : nil].compactMap { $0 }
            guard let id = candidates.first(where: wanted.contains), found[id] == nil,
                  let held = index.entries[id] else { continue }
            let heldObject = try await writer.readObject(held.entry)
            let before = LibraryProposal.reviewFields(heldObject), after = LibraryProposal.reviewFields(proposal.entry)
            let changed = conflicts.first(where: { $0.id == id })?.changed
                ?? LibraryProposal.changedFields(from: heldObject, to: proposal.entry)
            found[id] = changed.map { field in
                ["field": field, "held": Self.fieldText(field, before[field]),
                 "offered": Self.fieldText(field, after[field])]
            }
        }
        return found
    }

    static func fieldText(_ field: String, _ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "" }
        if field == "function", let c = (value as? [String: Any])?["c"] as? String { return c }
        if let text = value as? String { return text }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value,
                                                      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }

    static func plain<T: Encodable>(_ value: T) throws -> Any {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try JSONSerialization.jsonObject(with: try encoder.encode(value))
    }
}

extension GhidraHost {
    /// The functions the registry gave back stop being library functions.
    func releaseGivenBack(_ module: SHA256Digest, plan: LibraryPlan, index: LibraryIndex,
                          allowedBy allowed: WorkLease?) async throws -> Any {
        let given = plan.released.compactMap { step in
            index.takenOut?[step.id].map {
                LibraryUnlinked(address: step.address, id: $0.id, name: $0.name, version: step.version, by: $0.by,
                                why: "the registry gave this body back")
            }
        }
        let body = try await leaveBody(LibrarySettlement(leave: given), index: index)
        return (try JSONSerialization.jsonObject(
            with: try await write(module, "/v1/library/release", body: body, byHost: true, allowedBy: allowed)) as? [String: Any])?["items"] ?? []
    }
}
