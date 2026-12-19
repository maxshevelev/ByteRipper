import CodeAnalysis
import Foundation

/// Modules published again by the server, so that their C is what this
/// server's Ghidra and its patches print — braces in their places, a patch
/// added since — without an agent per module (the person's decision of
/// 2026-12-19, `Design/TOOL_CONTRACTS.md` §8.5). Any set of modules: an
/// administrator names them, or a document they were made from.
///
/// A module is published only when nothing but its C and the levels that
/// follow from it would change. Anything else the publish would carry — a
/// name, a signature, a plate or a comment, a library link, a registry entry,
/// a shared type or a conflict of one, the description — puts the module on
/// the list with what it is, and nothing of it is stored.
extension GhidraHost {
    /// One module's line of the job.
    public struct RepublishRow: Codable, Equatable, Sendable {
        public var module: String
        public var name: String
        /// `published`; `unchanged` (the export is what the store has);
        /// `listed` (something besides the C would change: `reasons`);
        /// `skipped` (in work, unpublished writes, never published: `reasons`);
        /// `failed` (an owner, the store or a refused publish: the job stopped).
        public var outcome: String
        public var revision: Int?
        public var reasons: [String]
        public var seconds: Double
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

    /// Why the job does not publish a module: what besides the C would change,
    /// or nothing at all.
    struct RepublishHeld: Error {
        var reasons: [String]
        var unchanged: Bool { reasons.isEmpty }
    }

    /// Asked of a publish before it commits: set by the job, nil otherwise.
    @TaskLocal static var publishVet: (@Sendable (PublishPlan) async throws -> Void)?

    /// The functions the job's publish links or releases, which the vet takes
    /// for no change, and whether the links were written to the program. Only
    /// the host's actor touches it.
    final class RepublishLinks: @unchecked Sendable {
        var addresses: Set<String> = []
        var written = false
    }
    @TaskLocal static var republishLinks: RepublishLinks?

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
            let row = await republishOne(module, by: by)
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
            return row
        }
        guard project.exists, let state else { return done("skipped", ["no project of it on this server"]) }
        guard state.published != nil else { return done("skipped", ["never published: nothing to compare with"]) }
        if let held = leaseBook.leases[module.hex] { return done("skipped", ["in work by \(held.holder)"]) }
        if unfinished[module] != nil { return done("skipped", ["a publish of it is unfinished"]) }
        if await holdsUnpublishedWrites(module) {
            return done("skipped", ["its project holds writes not yet published"])
        }
        let wasRunning = await runningOwner(project) != nil
        do {
            try await take(module, holder: Self.republishHolder)
        } catch {
            return done("skipped", ["not taken: \(Self.said(error))"])
        }
        defer { if !wasRunning { Task { await self.stop(module) } } }
        let links = RepublishLinks()
        do {
            // The publish settles nothing with the registry under the job: a
            // link to make lists the module instead (`settledUnapplied`).
            let publication = try await Self.$republishLinks.withValue(links) {
                try await Self.$publishVet.withValue({ plan in try await self.vetRepublish(plan) }) {
                    try await publish(module, by: by, holder: Self.republishHolder)
                }
            }
            var revision = publication.manifest.reading?.rev
            if revision == nil { revision = (try? await writer.latestRevision(module: module))?.rev }
            row.revision = revision
            await giveBack(module, revision: revision, reason: nil)
            return done("published")
        } catch let held as RepublishHeld where !links.written {
            await giveBack(module, revision: nil, reason: "not republished")
            return held.unchanged ? done("unchanged") : done("listed", held.reasons)
        } catch let refused as GhidraHostError where refused.status == 409 && !links.written {
            // The registry or the shared types refuse what the module holds: a
            // difference of the module's, not a failure of the job.
            await giveBack(module, revision: nil, reason: "not republished")
            return done("listed", [refused.message])
        } catch {
            await giveBack(module, revision: nil, reason: "republish failed")
            // Links made and then no publish: the program holds them unpublished.
            let note = links.written ? ["its library links were made and not published: the project holds them"] : []
            return done("failed", [Self.said(error)] + note)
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

    static func reasons(of settled: LibrarySettlement) -> [String] {
        var said: [String] = []
        if !settled.link.isEmpty {
            said.append("library links would be applied: " + settled.link.map { "\($0.address) \($0.entryName)" }
                .joined(separator: ", "))
        }
        if !settled.move.isEmpty {
            said.append("library links would move: " + settled.move.map { "\($0.address) \($0.entryName)" }
                .joined(separator: ", "))
        }
        if !settled.leave.isEmpty {
            said.append("library links would be released: " + settled.leave.map(\.address).joined(separator: ", "))
        }
        return said
    }

    /// Throws `RepublishHeld` unless the plan changes nothing but the C.
    private func vetRepublish(_ plan: PublishPlan) async throws {
        let reasons = try await Self.$draft.withValue(plan.draft) { try await republishReasons(plan) }
        if let reasons { throw RepublishHeld(reasons: reasons) }
    }

    /// What besides the C the plan would change; empty when it would change
    /// nothing at all; nil when only the C would.
    private func republishReasons(_ plan: PublishPlan) async throws -> [String]? {
        let journal = plan.journal
        var said: [String] = []
        if !plan.libraryAgreed.isEmpty {
            said.append("registry entries agreed by vote would be applied: " + plan.libraryAgreed.joined(separator: ", "))
        }
        if !plan.libraryTakenAsOrigin.isEmpty {
            said.append("registry entries this module is the source of would change: "
                        + plan.libraryTakenAsOrigin.joined(separator: ", "))
        }
        if let library = plan.library {
            let changes = library.added + library.updated + (library.variants ?? [])
            if !changes.isEmpty {
                said.append("registry entries would change: "
                            + changes.map { "\($0.name) to version \($0.version)" }.joined(separator: ", "))
            }
            if !library.conflicts.isEmpty {
                said.append("registry conflicts: " + library.conflicts.map(\.name).joined(separator: ", "))
            }
            if let names = library.nameConflicts, !names.isEmpty { said.append("registry name conflicts: \(names.count)") }
        }
        if let types = plan.snapshot.types {
            if let version = types.version { said.append("shared types would change, to version \(version.version)") }
            if !types.proposals.isEmpty {
                said.append("type proposals would be applied: " + types.proposals.joined(separator: ", "))
            }
        }
        if !journal.typeConflicts.isEmpty {
            said.append("type conflicts: " + journal.typeConflicts.joined(separator: ", "))
        }
        guard let last = plan.last, let lastArtifact = last.artifact else {
            return said + ["the last revision kept no code to compare with"]
        }
        guard let artifact = journal.stored, let review = journal.review else {
            return said + ["the publish worked out no artifact"]
        }
        let description = plan.snapshot.description.isEmpty ? nil : SHA256Digest(data: plan.snapshot.description)
        if description != last.description { said.append("the module description differs") }
        let linked = Self.republishLinks?.addresses ?? []
        let oldArtifact = try await Self.object(writer.readObject(lastArtifact))
        let newArtifact = artifact == lastArtifact ? oldArtifact : try await Self.object(writer.readObject(artifact))
        if review != last.review {
            // The body from both: an older exporter may not have written it.
            said += Self.reviewDifferences(old: try await Self.object(writer.readObject(last.review)),
                                           new: try await Self.object(writer.readObject(review)),
                                           within: Self.body(of: linked, in: oldArtifact)
                                               .union(Self.body(of: linked, in: newArtifact)))
        }
        if artifact == lastArtifact { return said.isEmpty && review == last.review ? [] : said }
        said += Self.artifactDifferences(old: oldArtifact, new: newArtifact, linked: linked)
        return said.isEmpty ? nil : Self.capped(said)
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private static func capped(_ said: [String], at most: Int = 25) -> [String] {
        said.count <= most ? said : Array(said.prefix(most)) + ["and \(said.count - most) more"]
    }

    // MARK: - The comparison

    /// A function's fields that its C makes: the text and what is read off it,
    /// and the levels a review reaches by it.
    static let republishCFields: Set<String> = [
        "c", "c_spans", "c_sites", "c_fields", "c_unreachable", "review_level", "review_gaps", "fingerprint"]
    /// The artifact's fields that say what made it.
    static let republishRecipeFields: Set<String> = ["script_version", "ghidra", "language_patch", "decompiler_patch"]

    /// What differs between two stored artifacts besides the C, by place. A
    /// part the old artifact has nowhere — a field no function of it carries,
    /// a section it lacks — is one its exporter did not write yet: what the
    /// current one writes there is no change of the review.
    static func artifactDifferences(old: [String: Any], new: [String: Any], linked: Set<String> = []) -> [String] {
        var said: [String] = []
        let keys = Set(old.keys).subtracting(republishRecipeFields).subtracting(["functions", "types"])
        for key in keys.sorted() where !same(old[key], new[key]) { said.append("`\(key)` differs") }
        if let types = old["types"] as? [[String: Any]] {
            // A linked function takes its entry's signature, and the types it
            // names come into the program with it.
            let linkedSignatures = (new["functions"] as? [[String: Any]] ?? []).compactMap { function -> String? in
                guard let entry = function["entry"] as? String, linked.contains(entry.lowercased()) else { return nil }
                return function["signature"] as? String
            }.joined(separator: "\n")
            said += typeDifferences(old: types, new: new["types"] as? [[String: Any]] ?? [],
                                    namedIn: usedText(old) + "\n" + linkedSignatures, broughtBy: linkedSignatures)
        }
        let written = Set((old["functions"] as? [[String: Any]] ?? []).flatMap(\.keys))
        func byEntry(_ artifact: [String: Any]) -> [String: [String: Any]] {
            Dictionary((artifact["functions"] as? [[String: Any]] ?? []).compactMap { function in
                (function["entry"] as? String).map { entry in
                    (entry, function.filter { !republishCFields.contains($0.key) && written.contains($0.key) })
                }
            }, uniquingKeysWith: { first, _ in first })
        }
        let before = byEntry(old), after = byEntry(new)
        func name(_ function: [String: Any]?, _ entry: String) -> String { function?["name"] as? String ?? entry }
        for entry in Set(before.keys).union(after.keys).sorted() where !linked.contains(entry.lowercased()) {
            guard let was = before[entry] else { said.append("function \(name(after[entry], entry)) is new"); continue }
            guard let now = after[entry] else { said.append("function \(name(was, entry)) is gone"); continue }
            let fields = Set(was.keys).union(now.keys).filter { !same(was[$0], now[$0]) }.sorted()
            guard !fields.isEmpty else { continue }
            if fields.contains("name") {
                said.append("function \(name(was, entry)) is named \(name(now, entry))")
            }
            let rest = fields.filter { $0 != "name" }
            if !rest.isEmpty { said.append("function \(name(now, entry)): " + rest.joined(separator: ", ") + " differ") }
        }
        return said
    }

    /// The text an artifact names its types in: the types' own, the functions'
    /// C and signatures, the data's types.
    static func usedText(_ artifact: [String: Any]) -> String {
        let types = (artifact["types"] as? [[String: Any]] ?? []).compactMap { $0["c"] as? String }
        let functions = (artifact["functions"] as? [[String: Any]] ?? []).flatMap { function in
            [function["c"] as? String, function["signature"] as? String].compactMap { $0 }
        }
        let data = (artifact["symbols"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String }
        return (types + functions + data).joined(separator: "\n")
    }

    /// Types by name; a definition's text compared without its white space,
    /// which is where a brace moved. A new type the old artifact already names
    /// — a field's type, a parameter's — is one an older exporter did not write
    /// out: no change.
    static func typeDifferences(old: [[String: Any]], new: [[String: Any]], namedIn used: String? = nil,
                                broughtBy linked: String = "") -> [String] {
        let named = used ?? old.compactMap { $0["c"] as? String }.joined(separator: "\n")
        func key(_ type: [String: Any]) -> String { (type["path"] as? String) ?? (type["name"] as? String ?? "") }
        func plain(_ type: [String: Any]) -> [String: Any] {
            var type = type
            if let c = type["c"] as? String { type["c"] = String(c.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init)) }
            return type
        }
        let before = Dictionary(old.map { (key($0), plain($0)) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(new.map { (key($0), plain($0)) }, uniquingKeysWith: { first, _ in first })
        // Written out now: named by the old artifact, or by a type that is.
        var text = named
        var writtenOut = Set<String>()
        var grew = true
        while grew {
            grew = false
            for type in new where before[key(type)] == nil && !writtenOut.contains(key(type)) {
                let bare = (type["name"] as? String) ?? String(key(type).split(separator: "/").last ?? "")
                guard names(text, contain: bare) else { continue }
                writtenOut.insert(key(type))
                text += "\n" + (type["c"] as? String ?? "")
                grew = true
            }
        }
        var said: [String] = []
        for name in Set(before.keys).union(after.keys).sorted() {
            switch (before[name], after[name]) {
            case (nil, _?):
                if !writtenOut.contains(name) { said.append("type \(name) is new") }
            case (_, nil): said.append("type \(name) is gone")
            case let (was?, now?) where !same(was, now):
                let bare = (now["name"] as? String) ?? String(name.split(separator: "/").last ?? "")
                if !names(linked, contain: bare) { said.append("type \(name) differs") }
            default: break
            }
        }
        return said
    }

    /// What differs between two review documents: names and plates by
    /// function, comments by address.
    static func reviewDifferences(old: [String: Any], new: [String: Any], within linked: Set<UInt64> = []) -> [String] {
        func isLinked(_ address: String) -> Bool {
            guard let at = CodeAddress(hex: address)?.value else { return false }
            return linked.contains(at)
        }
        var said: [String] = []
        let was = old["functions"] as? [String: Any] ?? [:], now = new["functions"] as? [String: Any] ?? [:]
        for entry in Set(was.keys).union(now.keys).sorted() where !isLinked(entry) && !same(was[entry], now[entry]) {
            said.append("the review of the function at \(entry) differs")
        }
        func comments(_ document: [String: Any]) -> [String: [[String: Any]]] {
            Dictionary(grouping: document["comments"] as? [[String: Any]] ?? []) { $0["address"] as? String ?? "" }
        }
        let before = comments(old), after = comments(new)
        for address in Set(before.keys).union(after.keys).sorted()
            where !isLinked(address) && !same(before[address], after[address]) {
            said.append("comments at \(address) differ")
        }
        let rest = Set(old.keys).union(new.keys).subtracting(["functions", "comments"])
        for key in rest.sorted() where !same(old[key], new[key]) { said.append("the review's `\(key)` differs") }
        return said
    }

    /// Whether `text` holds `name` as a whole identifier.
    static func names(_ text: String, contain name: String) -> Bool {
        guard !name.isEmpty else { return false }
        func part(_ c: Character?) -> Bool { c.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false }
        var from = text.startIndex
        while let found = text.range(of: name, range: from..<text.endIndex) {
            let before = found.lowerBound == text.startIndex ? nil : text[text.index(before: found.lowerBound)]
            let after = found.upperBound == text.endIndex ? nil : text[found.upperBound]
            if !part(before) && !part(after) { return true }
            from = found.upperBound
        }
        return false
    }

    /// Every instruction of the functions at `entries`, their entries
    /// included: a body in pieces is still the function's.
    static func body(of entries: Set<String>, in artifact: [String: Any]) -> Set<UInt64> {
        var addresses = Set<UInt64>()
        for function in artifact["functions"] as? [[String: Any]] ?? [] {
            guard let entry = function["entry"] as? String, entries.contains(entry.lowercased()) else { continue }
            if let at = CodeAddress(hex: entry)?.value { addresses.insert(at) }
            for instruction in function["instructions"] as? [[String: Any]] ?? [] {
                if let at = (instruction["address"] as? String).flatMap({ CodeAddress(hex: $0)?.value }) { addresses.insert(at) }
            }
        }
        return addresses
    }

    /// The same JSON value, whatever order its keys came in.
    static func same(_ a: Any?, _ b: Any?) -> Bool {
        func text(_ value: Any?) -> Data? {
            guard let value else { return nil }
            return try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
        }
        return text(a) == text(b)
    }
}
