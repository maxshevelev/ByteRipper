import AnalysisProfiles
import CodeAnalysis
import Foundation

/// A publish in four phases (`Design/TOOL_CONTRACTS.md` §8.1): the program of
/// one moment is read, everything that is to be stored is worked out on a draft
/// of the store, the draft's files are put in their places, and the project is
/// told. A dry run is the first two.
extension GhidraHost {
    /// What the owner gave of one moment.
    struct PublishSnapshot: Sendable {
        var raw: Data
        var document: Data
        var description: Data
        /// The owner's `GET /v1/library`.
        var offer: Data
        /// What the registry may learn of its entries' data.
        var facts: OwnerCalls.Facts?
        var reviewed: Bool
        var typeConflicts: [String]
        var typeConflictsTaken: [String]
        var typeConflictOrigins: [String: String]
        var types: TypesDecision?
        /// The owner's count of writes at that moment.
        var writes: Int?
        var staleLinks: [StaleLink]
        /// Whether the module's writes were kept out while it was read.
        var held: Bool
        /// Agreed proposals closed since the refresh, or in a dry run to be.
        var closed: Set<String> = []
    }

    /// What a publish would store and why it would not. A plan with a refusal
    /// has stored nothing in its draft past the point of it.
    struct PublishPlan: Sendable {
        var snapshot: PublishSnapshot
        /// The publish as decided, before a step of it is worked out.
        var decided: PublishJournal
        /// The same with every store step done on the draft.
        var journal: PublishJournal
        var draft: ContentStore
        var last: ReviewRevision?
        var libraryRefusal: String?
        var typesRefusal: String?
        /// What the registry answered, refused or not.
        var library: LibraryWriteResult?
        var libraryAgreed: [String] = []
        var libraryTakenAsOrigin: [String] = []
        var libraryKeptInModule: [String] = []
        var evidence: (warnings: [GhidraHost.EvidenceWarning], checked: Int, unchecked: String?)

        var refusal: String? {
            let said = [libraryRefusal, typesRefusal].compactMap { $0 }
            return said.isEmpty ? nil : said.joined(separator: " ")
        }
    }

    /// The store as this call sees it: the draft of the publish it is part of,
    /// or the store itself.
    @TaskLocal static var draft: ContentStore?
    /// Set in a publish's own writes, which pass the hold they are made under.
    @TaskLocal static var passesHold = false

    // MARK: - Snapshot

    /// The module's writes kept out while `body` runs, and those running let
    /// finish first. One that waits longer than a call can is told to come again.
    func holdingWrites<T: Sendable>(_ module: SHA256Digest, _ body: () async throws -> T) async throws -> T {
        while held.contains(module) { try await Task.sleep(nanoseconds: 50_000_000) }
        held.insert(module)
        defer { held.remove(module) }
        while writesRunning[module, default: 0] > 0 { try await Task.sleep(nanoseconds: 50_000_000) }
        return try await Self.$passesHold.withValue(true) { try await body() }
    }

    /// Where a write waits for a snapshot.
    func waitForHold(_ module: SHA256Digest) async throws {
        guard !Self.passesHold else { return }
        let end = Date().addingTimeInterval(holdPatience)
        while held.contains(module) {
            guard Date() < end else {
                throw GhidraHostError(.refused, "the module is being published, and nothing was written. "
                                      + "Send the same call again", status: 503)
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Several writes of one call as one: a snapshot is taken before the first of
    /// them or after the last, and so is the module given back (M15).
    func asOneWrite<T>(_ module: SHA256Digest, allowedBy allowed: WorkLease?, _ body: () async throws -> T) async throws -> T {
        try await beginOneWrite(module, allowedBy: allowed)
        defer { writesRunning[module, default: 1] -= 1 }
        return try await Self.$passesHold.withValue(true) { try await body() }
    }

    /// Apart and never inlined, as `takeTurn` is, for the same fault.
    @inline(never)
    private func beginOneWrite(_ module: SHA256Digest, allowedBy allowed: WorkLease?) async throws {
        try await waitForHold(module)
        if let allowed { try requireSameLease(module, allowed) }
        writesRunning[module, default: 0] += 1
    }

    /// The program and everything said of it, changing nothing. Only the
    /// module's holder keeps the writes out: anyone else's dry run reads a
    /// program its holder goes on writing, and its answer says so.
    private func snapshot(_ module: SHA256Digest, port: Int, holding: Bool, by: String?, settled: LibrarySettlement) async throws -> PublishSnapshot {
        guard holding else { return try await read(module, port: port, held: false, by: by, settled: settled) }
        return try await holdingWrites(module) { try await read(module, port: port, held: true, by: by, settled: settled) }
    }

    private func read(_ module: SHA256Digest, port: Int, held: Bool, by: String?,
                      settled: LibrarySettlement) async throws -> PublishSnapshot {
        // The export only: the review's types are merged by the decision below.
        let (raw, headers) = try await Self.call(port, "POST", "/v1/publish?dry_run=1&for_publish=1", timeout: 3600)
        await Self.readings?.ended("export")
        func list(_ name: String) -> [String] { (headers[name] ?? "").split(separator: ",").map(String.init) }
        let reviewed = headers["x-owner-reviewed"] == "true"
        guard let artifact = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            throw GhidraHostError(.owner, "the owner's artifact is not a JSON object")
        }
        let language = (artifact["program"] as? [String: Any])?["language"] as? String ?? "unknown"
        let offer = try await Self.call(port, "GET", "/v1/library").data
        let dry = Self.rehearsal != nil || !held
        let entries = reviewed ? try await settleEntries(module, raw: raw, offer: offer, settled: settled, dry: dry) : SettledProposals()
        var types = writer.keepsTypeArchives && reviewed
            ? try await decideTypes(module, language: language, by: by, except: entries.closed) : nil
        if dry { types?.warnings.insert(contentsOf: entries.warnings.map(\.text), at: 0) }
        await Self.readings?.ended("types")
        var seen = PublishSnapshot(
            raw: raw, document: try await Self.call(port, "GET", "/v1/review").data,
            description: try await Self.call(port, "GET", "/v1/review/description").data,
            offer: offer,
            facts: reviewed ? try await Self.ask(port, OwnerCalls.facts, .init(constantsOf: [])) : nil,
            reviewed: reviewed, typeConflicts: list("x-owner-type-conflicts"), typeConflictsTaken: list("x-owner-type-taken"),
            typeConflictOrigins: Self.typeOrigins(headers["x-owner-type-origins"]), types: types,
            staleLinks: await staleLinks(port: port), held: held, closed: entries.closed)
        await Self.readings?.ended("offers and facts")
        // The module still held. The export saved the program before it read
        // it, so the disk holds every write this number counts: an owner that
        // dies later comes back with no smaller one. Without the number there
        // is no snapshot: one asked for later would count a later write.
        seen.writes = try await Self.ask(port, OwnerCalls.hello, timeout: 60).writes
        return seen
    }

    // MARK: - Plan

    /// Everything the publish decides, worked out on a draft of the store as it
    /// is now. The dry run and the publish are this call.
    func publishPlan(_ module: SHA256Digest, record: OwnerRecord, by: String?, entryReasons: [String: String],
                     settled: LibrarySettlement, holding: Bool) async throws -> PublishPlan {
        let draft = store.drafting()
        return try await Self.$draft.withValue(draft) {
            let seen = try await snapshot(module, port: record.port, holding: holding, by: by, settled: settled)
            return try await plan(module, seen, draft: draft, by: by, entryReasons: entryReasons, settled: settled)
        }
    }

    private func plan(_ module: SHA256Digest, _ seen: PublishSnapshot, draft: ContentStore, by: String?,
                      entryReasons: [String: String], settled: LibrarySettlement) async throws -> PublishPlan {
        let state = try project(module).state()
        let published = state.published
        let artifact = try JSONSerialization.jsonObject(with: seen.raw) as? [String: Any] ?? [:]
        let recipe = Self.recipe(for: artifact, types: state.madeWith.types, passes: state.madeWith.passes)
        if let refusal = Self.languagePatchRefusal(language: artifact["language_patch"] as? String,
                                                   decompiler: artifact["decompiler_patch"] as? String,
                                                   over: published?.recipe) {
            throw GhidraHostError(.refused, refusal, status: 409)
        }
        var offer = try Self.libraryOffer(seen.offer, artifact: seen.raw, guids: try? await writer.readGuidRegistry())
        offer.proposals = settled.offers(offer.proposals)
        // The revision this publish would be, as the store numbers them.
        let last = try await writer.latestRevision(module: module)
        let next = (last?.rev ?? 0) + 1
        // A replacement of registry entries is an agreed proposal's, and only
        // for what the voters read. Or the author's own correction: entries
        // this module wrote, which no other module of its size holds, are
        // taken without a vote.
        var take = LibraryTake.none.with(entryReasons: entryReasons)
        var agreed: [String] = [], ownEntries: [String] = []
        var blocking: [String: [String]] = [:]
        // One whose types stay out leaves its entries out too: it is applied whole.
        var out = seen.closed
        // A refused decision names no proposal: it says nothing of the entries.
        if let types = seen.types, types.refusal == nil {
            out.formUnion(await agreedOpen(module).filter { !$0.names.isEmpty && !types.proposals.contains($0.id) }.map(\.id))
        }
        if let found = try await agreedLibraryTake(module, raw: seen.raw, offer: offer.proposals, reviewed: seen.reviewed,
                                                   except: out) {
            take = LibraryTake.these(found.reasons).with(entryReasons: entryReasons)
            agreed = found.proposals
        } else if let own = try await originLibraryTake(module, raw: seen.raw, offer: offer.proposals, reviewed: seen.reviewed) {
            blocking = own.blocking
            if !own.reasons.isEmpty {
                take = LibraryTake.these(own.reasons).with(entryReasons: entryReasons)
                ownEntries = own.names
            }
        }
        await Self.readings?.ended("agreed changes")
        let shared = try await keptSharedBodies(
            try await ownWidth(try await Self.withoutLinked(offer.proposals, module: module, writer: writer), module: module), module: module)
        var offered = shared.proposals
        // A link reads its entry's text: an entry with none learns it from here.
        let completion = try await Self.completions(seen.raw, module: module, offer: offer.proposals, offered: offered,
                                                    reviewed: seen.reviewed, take: take, writer: writer)
        offered += completion.proposals
        await Self.readings?.ended("completions")
        var libraryRefusal = LibraryRefusal.refusal(completion.refused)
        var would: LibraryWriteResult?
        var boards: (refused: [LibraryRefusal.Row], listed: [String]) = ([], [])
        if libraryRefusal == nil {
            would = offered.isEmpty ? nil : try await writer.previewLibraryEntries(
                module: module, rev: next - 1, by: by, proposals: offered, take: take)
            boards = try await boardTypesOffered(offered, would: would, types: seen.types, artifact: artifact, bits: Self.typeGroup(state))
            libraryRefusal = Self.offerRefusal(offer.shortfalls, would: would, more: boards.refused)
        }
        // Why an agreed proposal does not cover an entry; a types' refusal says its own.
        let heldBack = seen.types?.refusal == nil ? seen.types?.warnings ?? [] : []
        libraryRefusal = libraryRefusal.map { $0 + Self.holdersNote(blocking) + heldBack.map { "; " + $0 }.joined() }

        await Self.readings?.ended("registry's answer")
        let program = artifact["program"] as? [String: Any] ?? [:]
        let identity = ModuleIdentity(sha256: module, size: state.module.size, name: state.module.name,
                                      kind: state.module.kind,
                                      language: program["language"] as? String ?? "unknown",
                                      imageBase: program["image_base"] as? String ?? "0x0",
                                      phase: state.module.phase, ec: state.module.ec)
        // A mechanical artifact never replaces another — except this project's
        // own last publish, which a new one of the same program supersedes.
        // One that cannot be read is no analysis: this publish is its repair (§7.7, S3).
        let stored = (try? await writer.storedAnalysis(module: module, recipe: recipe.id)) ?? nil
        let ours = stored != nil && published != nil
            && (stored?.artifact.sha256.hex == published?.artifact || stored?.relinkedFrom?.hex == published?.artifact)
        let types = seen.types
        var journal = PublishJournal(
            id: "\(Self.journalStamp())-\(module.hex.prefix(16))", module: module, by: by, startedAt: Self.now(),
            planned: next, reviewed: seen.reviewed, takeTypeConflicts: false, take: take, offered: offered,
            exported: try await writer.writeObject(seen.raw), document: try await writer.writeObject(seen.document),
            description: try await writer.writeObject(seen.description), identity: identity, recipe: recipe,
            source: SourceIdentity(path: state.source?.path, document: state.source?.document, node: state.source?.node),
            replace: ours, typeConflicts: types?.merged.conflicts ?? seen.typeConflicts,
            typeConflictsTaken: types?.merged.taken ?? seen.typeConflictsTaken,
            typeConflictOrigins: types?.merged.origins ?? seen.typeConflictOrigins)
        journal.objects = [journal.exported, journal.document, journal.description]
        journal.writesAt = seen.writes
        for each in boards.listed { journal.warn(.boardType, each) }
        journal.typesInOwner = false
        if let types {
            journal.typesBits = types.bits
            journal.typesVersion = types.version
            if !types.proposals.isEmpty { journal.typeProposals = types.proposals }
            for warning in types.warnings { journal.warn(.typesMerge, warning) }
            for each in types.boardMembers { journal.warn(.boardMember, each.text) }
            for object in types.version?.files.values.sorted() ?? [] { journal.keep(object) }
        }
        let applying = Set(journal.typeProposals ?? []).union(agreed)
        if !applying.isEmpty { journal.typeProposals = applying.sorted() }

        var plan = PublishPlan(snapshot: seen, decided: journal, journal: journal, draft: draft, last: last,
                               libraryRefusal: libraryRefusal, typesRefusal: types?.refusal, library: would,
                               libraryAgreed: agreed, libraryTakenAsOrigin: ownEntries,
                               libraryKeptInModule: shared.kept, evidence: evidenceCheck(offered))
        await Self.readings?.ended("journal")
        guard plan.refusal == nil else { return plan }
        // The stored analysis this publish replaces may be one nobody can read.
        var steps = draft
        steps.replacing = AnalysisKey(module: module, recipe: recipe.id)
        var stepped = plan.journal
        try await Self.$draft.withValue(steps) {
            try await applyStoreSteps(&stepped)
            if seen.reviewed, let facts = seen.facts, let rev = stepped.rev {
                try await teachEntryBytes(module, facts: facts, rev: rev, by: by)
            }
        }
        plan.journal = stepped
        // §7.7, S4, said by the dry run as the commit would refuse it.
        if let bare = try steps.entriesWithoutCode().first {
            plan.libraryRefusal = "the library entry \(bare.name) (\(bare.id)) would have no code of its body \(bare.body), "
                + "and an entry has its code: offer it once every function it calls is an entry or offered with it"
        }
        await Self.readings?.ended("entry bytes")
        plan.library = plan.journal.library ?? would
        return plan
    }

    // MARK: - Commit

    /// The plan's files in their places, with the journal down before the first
    /// of them; false when something the plan read was written since.
    private func commit(_ plan: inout PublishPlan) async throws -> Bool {
        // Nothing is awaited from here to the journal: a close comes before
        // it and ends this publish, or after it and waits.
        try refuseWhenPuttingAway(plan.journal.module)
        var journal = plan.journal
        journal.schema = 2
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let stop = publishStop
        let manifest = AnalysisKey(module: journal.module, recipe: journal.recipe.id).map(store.manifestURL)
        let done = try plan.draft.commitDraft(id: journal.id, last: manifest, journal: { files, objects in
            journal.files = files
            for object in objects { journal.keep(object) }
            return try encoder.encode(journal)
        }, after: { position, count in
            if let stop, stop.step == .files, !stop.marked, stop.file ?? count == position {
                throw PublishStopped(stop: stop)
            }
        })
        if done {
            plan.journal = journal
            publishing[journal.module]?.phase = .storing
        }
        return done
    }

    /// What follows the store's new state and is no part of it: the copy of the
    /// shared types the owners read, the module's bytes and the code index.
    func afterCommit(_ journal: PublishJournal) async {
        if journal.typesVersion != nil, let bits = journal.typesBits { try? await refreshArchiveCopy(bits: bits) }
        guard let stored = journal.stored else { return }
        // The code index is the store's own, made again whenever it is asked
        // for and missing: the publish does not wait for it, and a failure
        // costs a reader the wait.
        let module = journal.module, store = self.store, log = configuration.log
        await keepModuleBytes(module)
        Task.detached(priority: .utility) {
            do {
                try await store.writeCodeIndex(artifact: stored, module: module)
            } catch {
                log("code index of \(stored.hex) (module \(module.hex)) not made: \(error)")
            }
        }
    }

    // MARK: - One publish of a module at a time

    /// The module whose turn this call has: what it calls takes none again.
    @TaskLocal static var turn: SHA256Digest?

    /// `body` while no other publish of the module runs. Publishes of other
    /// modules go on beside it: what they decide is compared with the store as
    /// they commit, not kept apart by a lock. A call given up while it waits
    /// still has its turn: a publish does not depend on who asked for it. The
    /// turns are this process's; no other holds the same module's project.
    func takingTurn<T: Sendable>(_ module: SHA256Digest, _ body: () async throws -> T) async throws -> T {
        if Self.turn == module { return try await body() }
        await takeTurn(module)
        defer { passTurn(module) }
        return try await Self.$turn.withValue(module) { try await body() }
    }

    /// Apart and never inlined: with the wait and `withValue` in one function
    /// Swift 6.2.4's optimizer on Linux frees the task's memory out of order,
    /// and the server aborts at the end of the publish.
    @inline(never)
    private func takeTurn(_ module: SHA256Digest) async {
        if turns[module] == nil {
            turns[module] = []
        } else {
            // The turn passes straight on: the entry stays while anyone waits.
            await withCheckedContinuation { turns[module, default: []].append($0) }
        }
    }

    private func passTurn(_ module: SHA256Digest) {
        if turns[module]?.isEmpty ?? true { turns[module] = nil } else { turns[module]?.removeFirst().resume() }
    }

    /// A publish whose revision is stored and whose project has not followed.
    public struct UnfinishedPublish: Codable, Equatable, Sendable {
        /// The first step not done: `marks`, `bytes`, `types`, `state`, `project`.
        public var step: String
        public var reason: String
        public var rev: Int?
        /// When it was last tried.
        var at = Date()

        private enum CodingKeys: String, CodingKey { case step, reason, rev }

        /// Until `state` is done the project says other things of its functions
        /// than the store; the packed copy alone holds nothing up.
        var holdsWrites: Bool { step != PublishJournal.Step.project.rawValue }

        init(step: String, reason: String, rev: Int?) {
            self.step = step
            self.reason = reason
            self.rev = rev
        }

        init(_ journal: PublishJournal, reason: String) {
            step = (PublishJournal.Step.owner.first { !journal.did($0) } ?? .project).rawValue
            self.reason = reason
            rev = journal.rev
        }
    }

    /// Refuses what would write into a project its last publish has not caught
    /// up with. The call that brought us here has just tried to finish it.
    func refuseUnlessFollowed(_ module: SHA256Digest) throws {
        guard let left = unfinished[module], left.holdsWrites else { return }
        throw GhidraHostError(.refused, "the module's last publish is stored" + (left.rev.map { " as revision \($0)" } ?? "")
                              + ", and its project has not followed it yet (\(left.step): \(left.reason)). "
                              + "Nothing was written. The next call tries again", status: 503)
    }

    // MARK: - The publish and its dry run

    func publishBody(_ module: SHA256Digest, by: String?, options: PublishOptions, holder: String?,
                     byHost: Bool) async throws -> Publication {
        if !byHost { try requireLease(module, holder: holder) }
        beginCall(module)
        defer { endCall(module) }
        let record = try await owner(of: module)
        return try await takingTurn(module) {
            publishingOwners[module] = record.pid
            publishing[module] = PublishProgress()
            defer {
                publishingOwners[module] = nil
                publishing[module] = nil
            }
            return try await publishInTurn(module, record: record, by: by, options: options, holder: holder, byHost: byHost)
        }
    }

    /// What the registry says of the module's functions, settled as at any other
    /// call and in writes of their own: the C the publish stores then reads so.
    /// In the publish's turn: another publish's marks are on the functions by now.
    private func settleFirst(_ module: SHA256Digest, port: Int) async -> Settled {
        var settled = Settled()
        if (try? project(module).state())?.reviewed == true {
            do {
                let found = try await settlement(module, port: port)
                settled.plan = found.settlement
                (settled.linked, settled.unlinked, settled.error) = await settle(found.settlement, in: module, index: found.index)
            } catch {
                settled.error = "not settled with the registry: \(error)"
            }
        }
        return settled
    }

    private struct Settled: Sendable {
        var plan = LibrarySettlement()
        var linked: [LibraryLinked] = []
        var unlinked: [LibraryUnlinked] = []
        var error: String?

        var warnings: [PublishWarning] { error.map { [PublishWarning(.librarySettle, $0)] } ?? [] }
    }

    private func publishInTurn(_ module: SHA256Digest, record: OwnerRecord, by: String?, options: PublishOptions,
                               holder: String?, byHost: Bool) async throws -> Publication {
        try refuseUnlessFollowed(module)
        let settled = await settleFirst(module, port: record.port)
        proposalClosings[module] = nil
        defer { proposalClosings[module] = nil }
        let refreshed = await refreshTaken(module)
        lastTakenRefresh[module] = (refreshed.adopted, refreshed.migration)
        var made: PublishPlan?
        // Each round reads the program again: the writes it let in are in it,
        // and the types' decision is about the program it came from.
        do {
            for _ in 0..<4 {
                var plan = try await publishPlan(module, record: record, by: by, entryReasons: options.entryReasons,
                                                 settled: settled.plan, holding: true)
                if let refusal = plan.refusal { throw GhidraHostError(.refused, refusal, status: 409) }
                try await planned?()
                if try await commit(&plan) {
                    made = plan
                    break
                }
            }
            if made == nil {
                throw GhidraHostError(.refused, "the registry was written again and again while this publish was decided, "
                                      + "and nothing was stored. Publish again", status: 503)
            }
        } catch let refusal as GhidraHostError {
            // A closing stays though the publish is refused, and is told with it.
            throw refusal.adding((proposalClosings[module] ?? []).map(\.text))
        }
        guard let plan = made else { throw GhidraHostError(.owner, "the publish stored nothing") }
        var journal = plan.journal
        try await mark(.files, in: &journal)
        guard let manifest = journal.manifest else { throw GhidraHostError(.owner, "the publish stored no analysis") }
        await afterCommit(journal)
        // An earlier publish with only its copy of the project to pack: this
        // one packs the project as it is now.
        await dropFollowed(module, before: journal)
        publishing[module]?.phase = .following
        try await follow(&journal, record: record)
        var publication = Publication(manifest: manifest, typeConflicts: journal.typeConflicts,
                                      typeConflictsTaken: journal.typeConflictsTaken,
                                      typeConflictOrigins: journal.typeConflictOrigins, library: journal.library,
                                      staleLinks: await staleLinks(port: record.port))
        let told = settled.warnings + (proposalClosings[module] ?? []) + refreshed.warnings
        publication.warnings = told + (journal.warnings ?? []).filter { Self.isNew($0.text, after: told.map(\.text)) }
        publication.typesRefreshed = refreshed.updated
        publication.typesCameAlong = refreshed.updated.flatMap { $0.cameAlong ?? [] }
        publication.typesReturned = refreshed.returned
        publication.typesAdopted = refreshed.adopted
        publication.typesHeld = refreshed.held
        publication.typesRenamed = refreshed.renamed
        publication.typesSetAside = refreshed.setAside
        publication.typesReturnedAs = refreshed.returnedAs
        publication.typeMigration = refreshed.migration
        publication.typesVersion = journal.typesVersion?.version
        publication.typesTakenAsOrigin = plan.snapshot.types?.takenAsOrigin ?? []
        publication.libraryTakenAsOrigin = plan.libraryTakenAsOrigin
        publication.libraryKeptInModule = plan.libraryKeptInModule
        publication.libraryLinked = settled.linked
        publication.libraryUnlinked = settled.unlinked
        publication.project = journal.project
        publication.unfinished = unfinished[module]
        // With the state not written yet the count would be the last publish's.
        if publication.unfinished?.holdsWrites != true, let left = await unpublishedWrites(module), left > 0 {
            publication.unpublishedWrites = left
        }
        publication.evidence = plan.evidence.warnings
        publication.evidenceUnchecked = plan.evidence.unchecked
        publication.evidenceChecked = plan.evidence.checked
        if !byHost { noteActivity(module, holder: holder, call: "publish", kind: .publish, revision: journal.rev) }
        return publication
    }

    /// The project's steps of a stored publish, and its journal gone. A step
    /// that fails leaves the journal, and the module's next call goes on from it.
    func follow(_ journal: inout PublishJournal, record: OwnerRecord) async throws {
        do {
            try await applyOwnerSteps(&journal, record: record)
            try await finish(journal)
            unfinished[journal.module] = nil
        } catch let stopped as PublishStopped {
            throw stopped
        } catch {
            unfinished[journal.module] = UnfinishedPublish(journal, reason: "\(error)")
        }
    }

    /// Those its proposals concern told, then the journal gone: a stop between
    /// the two tells them twice rather than never.
    private func finish(_ journal: PublishJournal) async throws {
        await noteApplied(by: journal)
        try await store.removeJournal(id: journal.id)
        toldApplied.subtract(journal.typeProposals ?? [])
    }

    func noteApplied(by journal: PublishJournal) async {
        await noteProposalsApplied(journal.typeProposals ?? [], module: journal.module, revision: journal.rev,
                                   version: journal.typesVersion?.version, relinked: journal.library?.relinked ?? [])
    }

    /// The module's stored publishes that its project has not followed, their
    /// store steps done.
    func storedPublishes(of module: SHA256Digest) async throws -> [PublishJournal] {
        var found: [PublishJournal] = []
        for data in try await store.readJournals() {
            guard var journal = try? JSONDecoder().decode(PublishJournal.self, from: data),
                  journal.module == module else { continue }
            try await finishStore(&journal)
            found.append(journal)
        }
        return found
    }

    /// Their project is gone, and nothing follows them any more.
    func dropPublishes(_ stored: [PublishJournal], of module: SHA256Digest) async throws {
        for journal in stored { try await finish(journal) }
        unfinished[module] = nil
    }

    private func dropFollowed(_ module: SHA256Digest, before journal: PublishJournal) async {
        for data in (try? await store.readJournals()) ?? [] {
            guard let earlier = try? JSONDecoder().decode(PublishJournal.self, from: data),
                  earlier.module == module, earlier.id != journal.id, earlier.did(.state) else { continue }
            try? await finish(earlier)
        }
    }

    func previewBody(_ module: SHA256Digest, entryReasons: [String: String], holder: String?) async throws -> Data {
        try tellClosed(module, holder: holder)
        beginCall(module)
        defer { endCall(module) }
        let record = try await owner(of: module)
        try refuseUnlessFollowed(module)
        let holding = (try? requireLease(module, holder: holder, lossAllowed: true)) != nil
        let settled = (try? project(module).state())?.reviewed == true
            ? try await settlement(module, port: record.port).settlement : LibrarySettlement()
        // Together: a new version of the shared types changes the steps too.
        func planned() async throws -> (PublishPlan, TypesRehearsal) {
            let types = await rehearseTaken(module)
            let plan = try await Self.$rehearsal.withValue(types) {
                try await publishPlan(module, record: record, by: nil, entryReasons: entryReasons, settled: settled,
                                      holding: holding)
            }
            return (plan, types)
        }
        var (plan, types) = try await planned()
        // A publish or another write went in while this one was worked out: the
        // answer is to be about one state of the store.
        for _ in 0..<3 where try !plan.draft.holdsGround() {
            (plan, types) = try await planned()
        }
        let (decided, rehearsed) = (plan, types)
        let answer = try await Self.$draft.withValue(decided.draft) {
            try await previewAnswer(decided, settled: settled, types: rehearsed)
        }
        await Self.readings?.ended("answer")
        return answer
    }

    /// Whether one of `told` is about the proposal `warning` begins with.
    private static func tellsOfTheSameProposal(_ warning: PublishWarning, _ told: [PublishWarning]) -> Bool {
        let words = warning.text.split(separator: " ", maxSplits: 2)
        guard words.count > 1, words[0] == "proposal" else { return false }
        return told.contains { $0.text.contains(words[1]) }
    }

    private func previewAnswer(_ plan: PublishPlan, settled: LibrarySettlement,
                               types rehearsed: TypesRehearsal) async throws -> Data {
        let seen = plan.snapshot, journal = plan.journal
        // Refused, the plan stops before the artifact: the answer then says
        // what the program would be stored as with the registry as it is.
        let stored = try await Self.stored(
            plan.refusal == nil ? try await writer.readObject(journal.decided ?? journal.exported) : seen.raw, writer: writer)
        let storedDocument = ModuleFormat.review(seen.document, of: stored)
        let artifact = try JSONSerialization.jsonObject(with: seen.raw) as? [String: Any] ?? [:]
        let artifactDigest = (journal.stored ?? SHA256Digest(data: stored.artifact)).hex
        let documentDigest = (journal.review ?? SHA256Digest(data: storedDocument)).hex
        let descriptionDigest: String? = seen.description.isEmpty ? nil : SHA256Digest(data: seen.description).hex
        let last = plan.last
        let changed = last?.artifact?.hex != artifactDigest || last?.review.hex != documentDigest
            || last?.description?.hex != descriptionDigest
        let functions = artifact["functions"] as? [[String: Any]] ?? []
        var preview: [String: Any] = [
            "dry_run": true,
            // False for anyone but the holder: the program may have been written
            // while it was read.
            "snapshot_held": seen.held,
            "reviewed": seen.reviewed && Self.holdsOwnReview(document: storedDocument, description: seen.description),
            "changed": changed,
            "artifact": ["sha256": artifactDigest, "size": stored.artifact.count],
            "document": ["sha256": documentDigest, "size": storedDocument.count],
            "functions": functions.count,
            "instructions": functions.reduce(0) { $0 + (($1["instructions"] as? [Any])?.count ?? 0) },
            "types": (artifact["types"] as? [Any])?.count ?? 0,
            "strings": (artifact["strings"] as? [Any])?.count ?? 0,
            "type_conflicts": journal.typeConflicts,
            // Always present, empty included: a reader tells "nothing to take"
            // from "this build has no such field".
            "type_conflicts_taken": journal.typeConflictsTaken,
            "type_conflict_origins": journal.typeConflictOrigins,
            "links": stored.functions.count,
            "stale_links": try Self.plain(seen.staleLinks)
        ]
        if let types = seen.types {
            if !types.takenAsOrigin.isEmpty { preview["types_taken_as_origin"] = types.takenAsOrigin }
            preview["types_version"] = types.version?.version
        }
        // Refused, the publish applies none of them.
        if plan.typesRefusal == nil, let applies = seen.types?.proposals, !applies.isEmpty { preview["types_agreed"] = applies.sorted() }
        preview["types_refused"] = plan.typesRefusal
        // TOOL_CONTRACTS §16.1 L3 and L5, as the publish would do them first.
        // The C, the digests and `changed` are from before these steps (M6).
        if !rehearsed.steps.isEmpty { preview["before_type_steps"] = true }
        if let refresh = rehearsed.refresh { preview["types_refresh"] = try JSONSerialization.jsonObject(with: refresh) }
        if let descriptionDigest {
            preview["description"] = ["sha256": descriptionDigest, "size": seen.description.count]
        }
        if seen.reviewed { preview["revision"] = journal.rev ?? max(1, (last?.rev ?? 0) + (changed ? 1 : 0)) }
        if !plan.libraryAgreed.isEmpty { preview["library_agreed"] = plan.libraryAgreed }
        if !plan.libraryTakenAsOrigin.isEmpty { preview["library_taken_as_origin"] = plan.libraryTakenAsOrigin }
        if !plan.libraryKeptInModule.isEmpty { preview["library_kept_in_module"] = plan.libraryKeptInModule }
        if !settled.link.isEmpty {
            preview["library_linked"] = try Self.plain(settled.link.map { step in
                LibraryLinked(address: step.address, id: step.id, name: step.entryName,
                              was: step.name == step.entryName ? nil : step.name, ownText: step.ownText)
            })
        }
        if !settled.leave.isEmpty { preview["library_unlinked"] = try Self.plain(settled.leave) }
        if var library = plan.library {
            library.became = nil
            preview["library"] = try Self.plain(library)
        }
        preview["library_refused"] = plan.libraryRefusal
        // One the archive has moved past is told by the plan already.
        let planned = journal.warnings ?? []
        let warnings = planned + rehearsed.warnings.filter { !Self.tellsOfTheSameProposal($0, planned) }
        if !warnings.isEmpty { preview["warnings"] = try Self.plain(warnings) }
        if !plan.evidence.warnings.isEmpty { preview["evidence"] = try Self.plain(plan.evidence.warnings) }
        if let unchecked = plan.evidence.unchecked { preview["evidence_unchecked"] = unchecked }
        if plan.evidence.checked > 0 { preview["evidence_checked"] = plan.evidence.checked }
        return try JSONSerialization.data(withJSONObject: preview, options: [.sortedKeys])
    }
}
