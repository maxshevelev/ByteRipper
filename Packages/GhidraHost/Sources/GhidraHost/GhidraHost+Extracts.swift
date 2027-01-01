import CodeAnalysis
import Foundation
import PlatformKit

/// Who holds a type or a registry entry, asked of the extracts of every
/// module's last analysis and review (`Design/TOOL_CONTRACTS.md` M14): no other
/// module's analysis is opened for it.
extension GhidraHost {
    /// How long a call that is not a publish waits for extracts still to be made.
    static let extractPatience: TimeInterval = 40

    /// What one module's stored analysis and review say of types and entries.
    struct ModuleExtracts: Sendable {
        let manifest: AnalysisManifest
        let review: AnalysisExtract?
        let analysis: AnalysisExtract
    }

    /// When a call that began at `began` stops waiting for extracts; nil for a
    /// publish and its dry run, which wait under P16.
    nonisolated static func extractDeadline(since began: Date = Date()) -> Date? {
        waitsForOwner ? nil : began.addingTimeInterval(max(0, extractPatience - (patience?.spent ?? 0)))
    }

    /// The extracts of the analysis and the review `manifest` names. One that
    /// cannot be read ends with `store_unreadable`, and one not made by `until`
    /// is `busy`.
    nonisolated func moduleExtracts(_ manifest: AnalysisManifest, until: Date?) async throws -> ModuleExtracts {
        var review: AnalysisExtract?
        if let digest = manifest.reading?.review { review = try await extract(digest, .review, of: manifest, until: until) }
        return ModuleExtracts(manifest: manifest, review: review,
                              analysis: try await extract(manifest.artifact.sha256, .analysis, of: manifest, until: until))
    }

    /// Every other module's newest analysis, for what decides by who holds
    /// something: one that cannot be read ends it (rule 4).
    nonisolated func analysesThatDecide(besides module: SHA256Digest) async throws -> [AnalysisManifest] {
        let found = await writer.newestAnalysesAndUnreadable()
        if let lost = found.unreadable.first(where: { $0.module != module }) {
            throw CodeAnalysisError.storeUnreadable(file: lost.file, module: lost.module.hex, why: lost.why)
        }
        return found.analyses.filter { $0.module.sha256 != module }
    }

    nonisolated func extract(_ object: SHA256Digest, _ kind: AnalysisExtract.Kind, of manifest: AnalysisManifest,
                                     until: Date?) async throws -> AnalysisExtract {
        // One that is there is read whatever the time.
        if let kept = extracts.kept(object) { return kept }
        let spent = Self.patience
        spent?.begin()
        defer { spent?.end() }
        let writer = self.writer, extracts = self.extracts
        let read: @Sendable () async throws -> Data = { try await writer.readObject(object) }
        do {
            guard let until else { return try await extracts.extract(object, kind, read: read) }
            return try await withThrowingTaskGroup(of: AnalysisExtract.self) { group in
                group.addTask { try await extracts.extract(object, kind, read: read) }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(max(until.timeIntervalSinceNow, 0) * 1_000_000_000))
                    throw GhidraHostError(.refused, "the server is still reading the stored analyses, as it does once "
                                          + "after a start with a new version. Nothing was changed: send the same call "
                                          + "again. This is not a defect to report", status: 503)
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
        } catch let error where !(error is GhidraHostError || error is CancellationError) {
            if case .storeUnreadable? = error as? CodeAnalysisError { throw error }
            throw CodeAnalysisError.storeUnreadable(file: store.objectURL(object).path,
                                                    module: "\(manifest.module.name) (\(manifest.module.sha256.hex))",
                                                    why: "\(error)")
        }
    }

    /// The extracts of every analysis that has none yet, made in the
    /// background, and those of analyses that are no module's last any more
    /// deleted.
    public nonisolated func prepareExtracts() async {
        let store = self.store
        let manifests = await store.newestAnalysesAndUnreadable().analyses
        var objects: Set<SHA256Digest> = []
        for manifest in manifests {
            let artifact = manifest.artifact.sha256
            objects.insert(artifact)
            await extracts.prepare(artifact, .analysis) { try await store.readObject(artifact) }
            if let review = manifest.reading?.review {
                objects.insert(review)
                await extracts.prepare(review, .review) { try await store.readObject(review) }
            }
        }
        await extracts.keepOnly(objects)
    }

    // MARK: - Where a type is named

    /// One question that opens analyses runs at a time (M14 rule 5).
    actor Turn {
        private var began: Date?
        private var waiting: [(id: UUID, go: CheckedContinuation<Void, Error>)] = []

        func enter(patience: TimeInterval) async throws {
            guard began != nil else { began = Date(); return }
            let id = UUID()
            let timer = Task {
                try await Task.sleep(nanoseconds: UInt64(patience * 1_000_000_000))
                self.giveUp(id)
            }
            defer { timer.cancel() }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { waiting.append((id, $0)) }
            } onCancel: {
                Task { await self.drop(id, CancellationError()) }
            }
        }

        private func giveUp(_ id: UUID) {
            let since = began.map { ISO8601DateFormatter().string(from: $0) } ?? "just now"
            drop(id, GhidraHostError(.refused, "the server answers one `ghidra_type_uses` at a time, and has been "
                                     + "answering another since \(since). Send the same call again. This is not a "
                                     + "defect to report", status: 503))
        }

        private func drop(_ id: UUID, _ error: Error) {
            guard let at = waiting.firstIndex(where: { $0.id == id }) else { return }
            waiting.remove(at: at).go.resume(throwing: error)
        }

        func leave() {
            guard !waiting.isEmpty else { began = nil; return }
            began = Date()
            waiting.removeFirst().go.resume()
        }
    }

    static let typeUsesPatience: TimeInterval = 10
    static let typeUsesReading: TimeInterval = 30

    /// Where each module's last published analysis names a type, by its name
    /// and its tag — `NAME` and `_NAME` are the one type. It reads the store, so
    /// it reaches modules with no project here, and an owner's unpublished
    /// writes are not in it. The extracts say which modules name it; their
    /// analyses are opened, one at a time, until `limit` functions are quoted or
    /// `reading` seconds have passed, and the others are listed unopened.
    public nonisolated func typeUses(name: String, limit: Int) async throws -> Data {
        try await typeUses(name: name, limit: limit, patience: Self.typeUsesPatience, reading: Self.typeUsesReading)
    }

    nonisolated func typeUses(name: String, limit: Int, patience: TimeInterval, reading: TimeInterval) async throws -> Data {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let names: Set<String> = [trimmed, Self.typeTwin(trimmed)]
        struct Row: Encodable {
            let module: String
            let name: String
            let revision: Int?
            let opened: Bool
            let uses: CodeTypeUses?
        }
        struct Unreadable: Encodable { let module: String, name: String? }
        struct Answer: Encodable {
            let names: [String]
            let reads = "each module's last published analysis"
            let modulesRead: Int
            let functions: Int
            let truncated: Bool
            let modules: [Row]
            let notOpened: Int
            let unreadable: [Unreadable]
            enum CodingKeys: String, CodingKey {
                case names, reads, functions, truncated, modules, unreadable
                case modulesRead = "modules_read"
                case notOpened = "not_opened"
            }
        }
        var unreadable: [Unreadable] = []
        func lost(_ manifest: AnalysisManifest) {
            unreadable.append(Unreadable(module: manifest.module.sha256.hex, name: manifest.module.name))
        }
        let stored = await writer.newestAnalysesAndUnreadable()
        unreadable = stored.unreadable.map { Unreadable(module: $0.module.hex, name: nil) }
        let manifests = stored.analyses.sorted { $0.module.name < $1.module.name }
        // One end for the extracts, the turn and the reading, within a client's time.
        let asked = Date().addingTimeInterval(Self.extractPatience)
        var naming: [AnalysisManifest] = []
        for manifest in manifests {
            do {
                let analysis = try await extract(manifest.artifact.sha256, .analysis, of: manifest, until: asked)
                if names.contains(where: analysis.names) { naming.append(manifest) }
            } catch is CodeAnalysisError {
                lost(manifest)
            }
        }
        var rows: [Row] = []
        var functions = 0, room = limit, truncated = false
        if !naming.isEmpty {
            let spent = Self.patience
            spent?.begin()
            defer { spent?.end() }
            try await typeUsesTurn.enter(patience: min(patience, max(asked.timeIntervalSinceNow, 0)))
            defer {
                Platform.giveBackFreedMemory()
                Task { await typeUsesTurn.leave() }
            }
            let end = min(Date().addingTimeInterval(reading), asked)
            for manifest in naming {
                if Task.isCancelled || Self.callerGone?() == true { throw CancellationError() }
                let row = { (uses: CodeTypeUses?) in
                    Row(module: manifest.module.sha256.hex, name: manifest.module.name,
                        revision: manifest.reading?.rev, opened: uses != nil, uses: uses)
                }
                guard room > 0, Date() < end else {
                    truncated = true
                    rows.append(row(nil))
                    continue
                }
                guard let data = try? await writer.readObject(manifest.artifact.sha256),
                      let uses = try? Platform.step({
                          try JSONDecoder().decode(CodeArtifact.self, from: data).typeUses(of: names)
                      }) else {
                    lost(manifest)
                    continue
                }
                functions += uses.functions.count
                let shown = Array(uses.functions.prefix(room))
                if shown.count < uses.functions.count { truncated = true }
                room -= shown.count
                rows.append(row(CodeTypeUses(functions: shown, data: uses.data, types: uses.types,
                                             holdsTheType: uses.holdsTheType)))
            }
        }
        return try JSONEncoder().encode(Answer(
            names: [trimmed, Self.typeTwin(trimmed)], modulesRead: manifests.count + stored.unreadable.count - unreadable.count,
            functions: functions, truncated: truncated, modules: rows,
            notOpened: rows.filter { !$0.opened }.count, unreadable: unreadable))
    }
}
