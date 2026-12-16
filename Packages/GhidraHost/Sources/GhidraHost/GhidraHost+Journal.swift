import AnalysisProfiles
import CodeAnalysis
import Foundation

/// A publish as one transaction. What the owner gives and what the registry
/// decides is gathered first, and nothing is written until the decision is
/// yes; then the journal goes down, with everything the publish will write,
/// and the steps follow, each marked in it as it is done and each safe to do
/// again. The store's steps need nothing but the store: a server that stopped
/// part way finishes them when it starts. The owner's steps — the marks in
/// the project, the bytes the registry learns from it, the review's types,
/// `state.json`, the kept project — need the module's owner, and are finished
/// the next time the module is opened. The last step removes the journal.
struct PublishJournal: Codable, Sendable {
    enum Step: String, Codable, CaseIterable, Sendable {
        // The store's.
        case library, code, revision, sources, equates, analysis, typeVersion
        // The owner's.
        case marks, bytes, types, state, project
        // The whole of the store's part, worked out on a draft and put down at once.
        case files

        var isStore: Bool { Self.store.contains(self) }
        static let store: [Step] = [.library, .code, .revision, .sources, .equates, .analysis, .typeVersion]
        static let owner: [Step] = [.marks, .bytes, .types, .state, .project]
    }

    /// 1: the store's steps are done one after another, each deciding again
    /// what a server stopped part way has to finish. No publish writes one any
    /// more; those found are finished. 2: `files` is the store's part.
    var schema = 1
    /// What the store is to hold in place of what it holds, the module's
    /// analysis last, with the contents beside the journal.
    var files: [StagedFile]?
    /// The owner's counts when the program was read, and whether nothing was
    /// written between that and the marks.
    var writesAt: Int?
    var modificationAt: Int?
    var quiet: Bool?
    /// How often the owner failed at a step, by the step.
    var failed: [String: Int]?
    var id: String
    var module: SHA256Digest
    var by: String?
    var startedAt: String
    /// The revision this publish would be, as the registry is told before the
    /// store records it.
    var planned: Int
    var reviewed: Bool
    var takeTypeConflicts: Bool
    var take: LibraryTake
    var offered: [LibraryProposal]
    /// The owner's export, its review document and its module description, as
    /// objects: the steps read them from the store.
    var exported: SHA256Digest
    var document: SHA256Digest
    var description: SHA256Digest
    var identity: ModuleIdentity
    var recipe: AnalysisRecipe
    var source: SourceIdentity
    var replace: Bool
    /// The shared types' conflicts as the export's dry merge found them; the
    /// merge step's answer replaces them.
    var typeConflicts: [String]
    var typeConflictsTaken: [String]
    var typeConflictOrigins: [String: String]
    /// The shared types' next version, decided before the journal went down,
    /// and its pointer size; nil when the merge changed nothing.
    var typesBits: String?
    var typesVersion: TypeArchiveVersion?
    /// Merged by the owner after the registry's decision, into the archive
    /// beside the projects: a store that keeps no versions.
    var typesInOwner: Bool?
    /// The agreed type proposals this publish applies (`TypeProposalBook`).
    var typeProposals: [String]?
    /// Every object the journal names, for `gc` to keep while it is there.
    var objects: [SHA256Digest] = []

    var done: [Step] = []
    var library: LibraryWriteResult?
    var libraryError: String?
    var typesError: String?
    /// The marks the project gets, as the owner's `/v1/library/mark` takes them.
    var marks: Data?
    /// The export with the registry's decisions written in, and the artifact
    /// the module stores.
    var decided: SHA256Digest?
    var stored: SHA256Digest?
    var review: SHA256Digest?
    var described: SHA256Digest?
    /// Whose code the module is, as the review document says.
    var origin: ModuleOrigin?
    /// The review's record of the module's interfaces, from its document.
    var interfaces: ModuleInterfaces?
    /// Each record's status, from the document (`ModuleRecords`).
    var records: [String: String]?
    var rev: Int?
    var manifest: AnalysisManifest?
    var project: ProjectRecord?
    var projectError: String?

    /// The analysis profile the module's facts derive, as the revision records it.
    var profileStamp: String? { AnalysisProfile.derive(for: identity)?.stamp }

    func did(_ step: Step) -> Bool { done.contains(step) }

    var storeDone: Bool { Step.store.allSatisfy(did) }

    mutating func keep(_ object: SHA256Digest?) {
        if let object, !objects.contains(object) { objects.append(object) }
    }

    var reading: AnalysisReading? {
        guard reviewed, let rev, let review else { return nil }
        return AnalysisReading(rev: rev, review: review, description: described, origin: origin,
                               interfaces: interfaces, profile: profileStamp, records: records)
    }
}

/// Where a test stops a publish: after a step's writes, with the journal
/// marking it done or — as a crash between the two would leave it — not.
struct PublishStop: Equatable, Sendable {
    var step: PublishJournal.Step
    var marked: Bool
    /// Of `files`: after how many are in their places, nil for all of them.
    var file: Int?
}

struct PublishStopped: Error, CustomStringConvertible {
    var stop: PublishStop
    var description: String {
        "the publish was stopped after its \(stop.step.rawValue) step, " + (stop.marked ? "marked" : "not marked")
    }
}

extension GhidraHost {
    func writeDown(_ journal: PublishJournal) async throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try await writer.writeJournal(id: journal.id, data: try encoder.encode(journal))
    }

    /// A step done: marked in the journal, and the test's stop, if it is this one.
    func mark(_ step: PublishJournal.Step, in journal: inout PublishJournal) async throws {
        await Self.readings?.ended(step.rawValue)
        // On a draft nothing is done yet that a journal could say.
        guard Self.draft == nil else { return journal.done.append(step) }
        if let stop = publishStop, stop.step == step, !stop.marked {
            publishStop = nil
            throw PublishStopped(stop: stop)
        }
        if !journal.did(step) { journal.done.append(step) }
        try await writeDown(journal)
        if let stop = publishStop, stop.step == step {
            publishStop = nil
            throw PublishStopped(stop: stop)
        }
    }

    /// The store's steps not yet done, from the journal alone: on a draft for
    /// a publish, on the store for a journal of the first schema.
    func applyStoreSteps(_ journal: inout PublishJournal) async throws {
        let module = journal.module
        if !journal.did(.library) {
            var raw = try await writer.readObject(journal.exported)
            if journal.reviewed, !journal.offered.isEmpty {
                let written = try await writer.writeLibraryEntries(
                    module: module, rev: journal.planned, by: journal.by, proposals: journal.offered,
                    take: journal.take)
                journal.library = written
                // A store older than take_ids ignores them and answers with
                // the conflict: say which entries were not taken, rather
                // than let the publish read as if it had taken them.
                let missed = journal.take.ids.intersection(Set(written.conflicts.map(\.id)))
                if !missed.isEmpty {
                    journal.libraryError = "the store did not take " + missed.sorted().joined(separator: ", ")
                        + ": its server predates take_ids"
                }
                let marks = Self.libraryMarks(journal.offered, result: written,
                                              index: try await writer.readLibraryIndex())
                var entries: [String: String] = [:]
                for mark in marks {
                    if let address = mark["address"] as? String, let id = mark["id"] as? String { entries[address] = id }
                }
                raw = ModuleFormat.decided(raw, entries: entries)
                journal.marks = marks.isEmpty ? nil : try JSONSerialization.data(withJSONObject: ["items": marks])
            }
            let decided = try await writer.writeObject(raw)
            journal.decided = decided
            journal.keep(decided)
            try await mark(.library, in: &journal)
        }
        guard let decided = journal.decided else { throw GhidraHostError(.owner, "the journal names no decided export") }
        if !journal.did(.code) {
            // The registry takes each body's ASM from here, and every module
            // holding the body links to it at once.
            if journal.reviewed,
               let taught = try await teachEntryCode(module, artifact: try await writer.readObject(decided),
                                                     rev: journal.planned, by: journal.by) {
                if let relinked = taught.relinked {
                    var answer = journal.library ?? LibraryWriteResult()
                    answer.relinked = (answer.relinked ?? []) + relinked
                    journal.library = answer
                }
                if let error = taught.relinkError { journal.libraryError = error }
                // A body whose code the registry refused stays the module's:
                // the answer says so rather than leave the link count to tell.
                if let refused = taught.notLibrary, !refused.isEmpty {
                    var answer = journal.library ?? LibraryWriteResult()
                    answer.notLibrary = (answer.notLibrary ?? []) + refused
                    journal.library = answer
                }
            }
            try await mark(.code, in: &journal)
        }
        if !journal.did(.revision) {
            // What a module stores is its own facts: the text of a registry
            // function is the entry's.
            let first = try await Self.stored(try await writer.readObject(decided), writer: writer)
            let code = try await writer.writeObject(first.artifact)
            journal.stored = code
            journal.keep(code)
            if journal.reviewed {
                let document = try await writer.readObject(journal.document)
                let review = try await writer.writeObject(ModuleFormat.review(document, of: first))
                journal.review = review
                journal.origin = ModuleOrigin.of(reviewDocument: document)
                journal.interfaces = ModuleInterfaces.of(reviewDocument: document)
                journal.records = ModuleRecords.of(reviewDocument: document).statuses
                journal.keep(review)
                let description = try await writer.readObject(journal.description)
                journal.described = description.isEmpty ? nil : try await writer.writeObject(description)
                // The code goes into the store before the revision that names
                // it: a revision without its artifact is one nobody can diff.
                // The store numbers it: the last one again when nothing changed.
                journal.rev = try await writer.writeRevision(
                    module: module, reading: AnalysisReading(rev: journal.planned, review: review,
                                                             description: journal.described, origin: journal.origin,
                                                             interfaces: journal.interfaces,
                                                             profile: journal.profileStamp,
                                                             records: journal.records),
                    artifact: code, by: journal.by)
            }
            try await mark(.revision, in: &journal)
        }
        if !journal.did(.sources) {
            // What the registry was given — entries, their code — names the
            // revision this publish would have been; the store kept the last
            // one, unchanged, so it names that.
            if let rev = journal.rev, rev != journal.planned {
                try await writer.renumberLibrarySources(module: module, from: journal.planned, to: rev)
            }
            try await mark(.sources, in: &journal)
        }
        if !journal.did(.equates) {
            if journal.reviewed, let rev = journal.rev {
                do {
                    try await teachEntryEquates(module, artifact: try await writer.readObject(journal.exported),
                                                rev: rev, by: journal.by)
                } catch {
                    // Nothing is stored yet: what cannot be done is an error,
                    // not a note beside a publish that went on without it.
                    if Self.draft != nil { throw error }
                    journal.libraryError = "\(error)"
                }
            }
            try await mark(.equates, in: &journal)
        }
        if !journal.did(.analysis) {
            guard let stored = journal.stored else { throw GhidraHostError(.owner, "the journal names no stored artifact") }
            journal.manifest = try await writer.writeAnalysis(
                module: journal.identity, recipe: journal.recipe, artifact: try await writer.readObject(stored),
                source: journal.source, reading: journal.reading, replace: journal.replace)
            try await mark(.analysis, in: &journal)
        }
        if !journal.did(.typeVersion) {
            // The shared types' next version, naming the revision that made it;
            // then the copy the owners read.
            if var version = journal.typesVersion, let bits = journal.typesBits {
                version.rev = journal.rev
                _ = try await writer.writeTypeArchive(bits: bits, version: version)
            }
            try await mark(.typeVersion, in: &journal)
        }
    }

    /// An owner that answered no: the same question gets the same answer, so it
    /// is said and the publish goes on. One that did not answer, or was busy, is
    /// asked again, and the step stays open. One that failed is asked three
    /// times in all: a fault that stays must not keep the module closed.
    private func said(_ error: Error, _ step: PublishJournal.Step, in journal: inout PublishJournal) async throws -> String {
        guard let refused = error as? GhidraHostError, refused.kind == .refused, refused.status != 503 else { throw error }
        if refused.status >= 500 {
            let failed = (journal.failed?[step.rawValue] ?? 0) + 1
            journal.failed = (journal.failed ?? [:]).merging([step.rawValue: failed]) { $1 }
            try await writeDown(journal)
            if failed < 3 { throw error }
        }
        return "\(error)"
    }

    /// The owner's steps not yet done. What the store holds is the revision
    /// whatever becomes of them.
    func applyOwnerSteps(_ journal: inout PublishJournal, record: OwnerRecord) async throws {
        let project = self.project(journal.module)
        if !journal.did(.state) {
            // The module's writes wait until the count is written down: one made
            // between would be counted as published and be in no revision.
            try await holdingWrites(journal.module) {
                try await settleProject(&journal, project: project, record: record)
            }
        }
        if !journal.did(.project) {
            // The project is kept with the revision it published, last:
            // everything the owner writes for this publish is saved by now,
            // `state.json` too.
            if let reading = journal.reading, let stored = journal.stored {
                do {
                    journal.project = try await keepProject(journal.module, state: try project.state(), rev: reading.rev,
                                                            artifact: stored, review: reading.review,
                                                            recipe: journal.recipe.id)
                    journal.projectError = nil
                } catch {
                    journal.projectError = "\(error)"
                    throw error
                }
            }
            try await mark(.project, in: &journal)
        }
    }

    /// The marks, the links' text, the types and the state: all the project says
    /// of the publish.
    private func settleProject(_ journal: inout PublishJournal, project: GhidraProject, record: OwnerRecord) async throws {
        let module = journal.module
        if !journal.did(.marks) {
            if journal.quiet == nil, let at = journal.writesAt {
                // A write since the program was read is in no revision yet.
                // Written down before the marks, which move the count too.
                journal.quiet = try await Self.ask(record.port, OwnerCalls.hello, timeout: 10).writes == at
                try await writeDown(journal)
            }
            if journal.files != nil {
                do {
                    _ = try await write(module, "/v1/settle", body: Data("{}".utf8), byHost: true)
                } catch {
                    journal.libraryError = try await said(error, .marks, in: &journal)
                }
            }
            if let marks = journal.marks {
                do {
                    _ = try await write(module, "/v1/library/mark", body: marks, byHost: true)
                } catch {
                    journal.libraryError = try await said(error, .marks, in: &journal)
                }
            }
            try await mark(.marks, in: &journal)
        }
        if !journal.did(.bytes) {
            // A journal of the second schema holds them in its files.
            if journal.files == nil, journal.reviewed, let rev = journal.rev {
                do {
                    try await teachEntryBytes(module, facts: try await Self.ask(record.port, OwnerCalls.facts, .init(constantsOf: [])),
                                              rev: rev, by: journal.by)
                } catch {
                    journal.libraryError = "\(error)"
                }
            }
            try await mark(.bytes, in: &journal)
        }
        if !journal.did(.types), journal.typesInOwner ?? true {
            // The review's types into the shared archive beside the projects,
            // now that the registry has said yes: a store that keeps versions
            // has had them decided and kept already.
            let path = journal.takeTypeConflicts ? "/v1/types/merge?take_type_conflicts=1" : "/v1/types/merge"
            do {
                let answer = try JSONSerialization.jsonObject(with: try await write(module, path, body: Data("{}".utf8), byHost: true))
                    as? [String: Any] ?? [:]
                journal.typeConflicts = answer["conflicts"] as? [String] ?? []
                journal.typeConflictsTaken = answer["taken"] as? [String] ?? []
                journal.typeConflictOrigins = answer["origins"] as? [String: String] ?? [:]
            } catch {
                journal.typesError = try await said(error, .types, in: &journal)
            }
            try await mark(.types, in: &journal)
        } else if !journal.did(.types) {
            try await mark(.types, in: &journal)
        }
        if !journal.did(.state) {
            guard let manifest = journal.manifest else { throw GhidraHostError(.owner, "the journal names no analysis") }
            var state = try project.state()
            // The number the program stood at when this publish stored it: a
            // later one is a write the store has not got. Read after the marks,
            // which save the program themselves.
            let hello = try? await Self.ask(record.port, OwnerCalls.hello, timeout: 10)
            let quiet = journal.quiet ?? true
            let number = quiet ? hello?.modification : journal.modificationAt
            let writes = quiet ? hello?.writes : journal.writesAt
            // A publish that stored nothing new keeps its time: `at` says when
            // this revision was published, and a release with no writes
            // publishes none.
            let before = state.published
            let same = before?.artifact == manifest.artifact.sha256.hex && before?.recipe == journal.recipe.id
                && before?.review == journal.review?.hex && before?.description == journal.described?.hex
                && before?.rev == journal.reading?.rev
            state.published = .init(artifact: manifest.artifact.sha256.hex, recipe: journal.recipe.id,
                                    review: journal.review?.hex, description: journal.described?.hex,
                                    rev: journal.reading?.rev,
                                    at: same ? (before?.at ?? Self.now()) : Self.now(),
                                    modification: number, writes: writes)
            // What the module's own reading says: entries it only links are
            // the registry's review, not one of this module.
            let document = try await writer.readObject(journal.review ?? journal.document)
            let description = try await writer.readObject(journal.description)
            state.reviewed = journal.reviewed && Self.holdsOwnReview(document: document, description: description)
            try project.write(state)
            // Only now are the writes published: until here a publish could
            // still be refused or cut off, and `ghidra_unpublished` lists them.
            _ = try? await Self.call(record.port, "POST", "/v1/published", body: Data("{}".utf8), timeout: 30)
            try await mark(.state, in: &journal)
        }
    }

    /// The store's part of a publish a server stopped in.
    func finishStore(_ journal: inout PublishJournal) async throws {
        if let files = journal.files {
            guard !journal.did(.files) else { return }
            try store.settleStages()
            guard !store.hasStage(id: journal.id) else {
                throw GhidraHostError(.project, "\(files.count) files of it are not in their places")
            }
            try await mark(.files, in: &journal)
        } else {
            guard !journal.storeDone else { return }
            try await applyStoreSteps(&journal)
        }
        await afterCommit(journal)
    }

    /// The journals a stopped server left: their store steps done, before any
    /// route opens. Their owner steps wait for the module's next open. One that
    /// cannot be finished stays and is named in `failed`; the others go on.
    @discardableResult
    public func recoverPublishes() async throws -> RecoveredPublishes {
        var recovered = RecoveredPublishes()
        // A version kept before a stop and not yet copied beside the projects.
        await refreshArchiveCopies()
        try store.settleStages()
        try store.dropOrphanedStages()
        for data in try await writer.readJournals() {
            do {
                var journal = try JSONDecoder().decode(PublishJournal.self, from: data)
                do {
                    try await finishStore(&journal)
                    var left = UnfinishedPublish(journal, reason: "the server stopped before it")
                    left.at = .distantPast
                    unfinished[journal.module] = left
                    recovered.finished += 1
                } catch {
                    recovered.failed.append("\(journal.id) (\(journal.identity.name)): \(error)")
                }
            } catch {
                recovered.failed.append("a journal that cannot be read: \(error)")
            }
        }
        return recovered
    }

    /// What `recoverPublishes` did with the journals it found.
    public struct RecoveredPublishes: Equatable, Sendable {
        public var finished = 0
        /// The journals left as they are, each with its module and the error.
        public var failed: [String] = []
    }

    /// The project's steps of the module's stored publishes, oldest first, now
    /// that its owner runs. A publish of the module does it in its own turn;
    /// a call made while one runs goes on without.
    func finishPublishes(_ module: SHA256Digest, record: OwnerRecord) async {
        // Not from inside a write, which a publish's last steps wait for.
        guard Self.draft == nil, !Self.passesHold, let left = unfinished[module], turns[module] == nil,
              Date().timeIntervalSince(left.at) >= (left.holdsWrites ? retryPause.steps : retryPause.project) else { return }
        try? await takingTurn(module) {
            var left: UnfinishedPublish?
            for data in try await store.readJournals() {
                guard var journal = try? JSONDecoder().decode(PublishJournal.self, from: data),
                      journal.module == module else { continue }
                do {
                    try await finishStore(&journal)
                    try await follow(&journal, record: record)
                } catch {
                    unfinished[module] = UnfinishedPublish(journal, reason: "\(error)")
                }
                // The next is a later publish of the same project: it waits for
                // this one.
                left = unfinished[module]
                if left != nil { break }
            }
            unfinished[module] = left
        }
    }
}
