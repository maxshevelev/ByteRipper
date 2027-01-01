import CodeAnalysis
import Foundation

/// Modules published again by the server, so that their C is what this
/// server's Ghidra and its patches print — braces in their places, a patch
/// added since — without an agent per module (the person's decision of
/// 2026-12-19, `Design/TOOL_CONTRACTS.md` §8.5). Any set of modules: an
/// administrator names them, or a document they were made from.
///
/// Each module is published as an agent publishes it: the library links it
/// settles, the registry entries and shared types it offers, in one revision.
/// What the server would refuse an agent — a type conflict, a registry
/// refusal — lists the module with the reason, and nothing of it is stored.
extension GhidraHost {
    /// One module's line of the job.
    public struct RepublishRow: Codable, Equatable, Sendable {
        public var module: String
        public var name: String
        /// `published`; `unchanged` (the export is what the store has);
        /// `listed` (the publish was refused, as it would be an agent's: `reasons`);
        /// `skipped` (in work, unpublished writes, never published: `reasons`);
        /// `failed` (an owner, the store or a refused publish: the job stopped).
        public var outcome: String
        public var revision: Int?
        public var reasons: [String]
        public var seconds: Double
        /// TOOL_CONTRACTS §16.1 L5, done by the publish even when it was then
        /// refused: own copies taken, and the proposal that kept differing ones.
        public var typesAdopted: [String]?
        public var typeMigration: String?

        private enum CodingKeys: String, CodingKey {
            case module, name, outcome, revision, reasons, seconds
            case typesAdopted = "types_adopted"
            case typeMigration = "type_migration"
        }
    }

    /// The holder the job takes each module as.
    public static let republishHolder = "Republish job"

    /// What `GET …/republish` answers.
    public struct RepublishProgress: Codable, Sendable {
        public var running: Bool
        /// Modules the job was given, and those it has answered for.
        public var total: Int
        public var rows: [RepublishRow]
        public var counts: [String: Int]
    }

    public func republishProgress() -> RepublishProgress {
        RepublishProgress(running: republishRunning, total: republishTotal, rows: republishRows,
                          counts: Dictionary(republishRows.map { ($0.outcome, 1) }, uniquingKeysWith: +))
    }

    /// Starts the job over `modules` in the background, one module at a time,
    /// in the order given; refused while one is going. Each row is also written
    /// to `republish-<date>.json` beside the projects, so the table outlives
    /// the process.
    public func startRepublish(_ modules: [SHA256Digest], by: String) throws {
        guard !republishRunning else { throw GhidraHostError(.refused, "a republish job is going", status: 409) }
        guard !modules.isEmpty else { throw GhidraHostError(.refused, "no modules to republish", status: 400) }
        republishRunning = true
        republishStopAsked = false
        republishRows = []
        republishTotal = modules.count
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let file = configuration.projectsRoot.appendingPathComponent("republish-\(stamp).json")
        Task {
            _ = await self.republish(modules, by: by) { row in await self.noteRepublish(row, file: file) }
            await self.finishRepublish()
        }
    }

    /// The job stops after the module in hand.
    public func stopRepublish() { republishStopAsked = true }

    /// Each module in turn until one fails or a stop is asked: the rows.
    public func republish(_ modules: [SHA256Digest], by: String,
                          progress: @escaping @Sendable (RepublishRow) async -> Void = { _ in }) async -> [RepublishRow] {
        var rows: [RepublishRow] = []
        for module in modules {
            if republishStopAsked { break }
            // The server's, whoever asked for the job.
            let row = await Self.$publisher.withValue(.republish) {
                // Nobody waits for it: it waits for its place as long as it takes (M10).
                await Self.$waitsForOwner.withValue(true) { await republishOne(module, by: by) }
            }
            rows.append(row)
            await progress(row)
            if row.outcome == "failed" { break }
        }
        return rows
    }

    private func noteRepublish(_ row: RepublishRow, file: URL) {
        republishRows.append(row)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(republishRows).write(to: file, options: .atomic)
    }

    private func finishRepublish() { republishRunning = false }

    private func republishOne(_ module: SHA256Digest, by: String) async -> RepublishRow {
        let begun = Date()
        let project = self.project(module)
        let state = try? project.state()
        var row = RepublishRow(module: module.hex, name: state?.module.name ?? module.hex, outcome: "skipped",
                               revision: nil, reasons: [], seconds: 0)
        func done(_ outcome: String, _ reasons: [String] = []) -> RepublishRow {
            row.outcome = outcome
            row.reasons = reasons
            row.seconds = (Date().timeIntervalSince(begun) * 10).rounded() / 10
            if let migrated = lastTakenRefresh.removeValue(forKey: module) {
                row.typesAdopted = migrated.adopted.isEmpty ? nil : migrated.adopted
                row.typeMigration = migrated.migration
            }
            return row
        }
        guard project.exists, let state else { return done("skipped", ["no project of it on this server"]) }
        // Each EC revision is the person's to approve: the job never publishes one.
        if state.module.kind == "EC" { return done("skipped", ["an EC module: its revisions are approved one by one"]) }
        guard state.published != nil else { return done("skipped", ["never published: nothing to compare with"]) }
        if let held = leaseBook.leases[module.hex] { return done("skipped", ["in work by \(held.holder)"]) }
        if unfinished[module] != nil { return done("skipped", ["a publish of it is unfinished"]) }
        // Before the settling, which may start the owner.
        let wasRunning = livingOwner(project) != nil
        defer { if !wasRunning { Task { await self.stopUnlessAtWork(module) } } }
        try? await settleWrites(module)
        if mayHaveLost(module) { return done("skipped", ["writes of it were lost, and its holder has not been told"]) }
        if await unpublishedWrites(module) != 0 {
            return done("skipped", ["its project holds writes not yet published"])
        }
        do {
            try await take(module, holder: Self.republishHolder)
        } catch {
            return done("skipped", ["not taken: \(Self.said(error))"])
        }
        let before = (try? await writer.latestRevision(module: module))?.rev
        do {
            // A reader's dry run may hold the owner for minutes: it is waited for.
            let publication = try await Self.$waitsForOwner.withValue(true) {
                try await publish(module, by: by, holder: Self.republishHolder)
            }
            var revision = publication.manifest.reading?.rev
            if revision == nil { revision = (try? await writer.latestRevision(module: module))?.rev }
            row.revision = revision
            await giveBack(module, revision: revision, reason: nil)
            return done(revision == before ? "unchanged" : "published")
        } catch let refused as GhidraHostError where refused.status == 409 {
            // Refused as an agent's publish would be: the module's to resolve.
            await giveBack(module, revision: nil, reason: "not republished")
            return done("listed", [refused.message])
        } catch {
            await giveBack(module, revision: nil, reason: "republish failed")
            return done("failed", [Self.said(error)])
        }
    }

    /// The lease given back with nothing more published, whatever the levels
    /// of the store say: `release` would publish for those.
    private func giveBack(_ module: SHA256Digest, revision: Int?, reason: String?) async {
        if let token = leases.removeValue(forKey: module), let record = await runningOwner(project(module)) {
            _ = try? await Self.ask(record.port, OwnerCalls.releaseLease, lease: token)
        }
        try? dropLease(module, reason: reason, revision: revision)
    }

    private static func said(_ error: Error) -> String { (error as? GhidraHostError)?.message ?? "\(error)" }
}
