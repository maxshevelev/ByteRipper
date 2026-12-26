import CodeAnalysis
import Foundation

/// The types a module took from the shared archive are a library's, not the
/// module's (TOOL_CONTRACTS §16.1): a publish brings them to the archive's
/// version before it exports, and a layout that moved is told to the module's
/// verifier on its ticket.
extension GhidraHost {
    /// One taken type a publish brought to the archive's version.
    /// A type a take or a publish brought with another (§16.1 L7).
    public struct CameAlong: Codable, Equatable, Sendable {
        public var name: String
        /// Nil when nobody has named one yet.
        public var library: String?
        public var broughtBy: String

        private enum CodingKeys: String, CodingKey { case name, library, broughtBy = "brought_by" }
    }

    public struct TakenRefreshed: Codable, Equatable, Sendable {
        public var name: String
        /// The size or a field's offset or size changed.
        public var layoutChanged: Bool
        /// `16 0+4 4+8`: the size, then each field's offset and size.
        public var oldLayout: String?
        public var newLayout: String?
        /// What uses the type: functions, their locals, data.
        public var uses: [String]?
        /// Fields the new version renamed, `Old -> New` (§16.1 L3).
        public var renamedFields: [String]?
        /// The functions whose plates, comments or locals still name an old field.
        public var stillNamedIn: [String]?
        public var cameAlong: [CameAlong]?

        public init(name: String, layoutChanged: Bool, oldLayout: String? = nil, newLayout: String? = nil,
                    uses: [String]? = nil, renamedFields: [String]? = nil, stillNamedIn: [String]? = nil) {
            self.name = name
            self.layoutChanged = layoutChanged
            self.oldLayout = oldLayout
            self.newLayout = newLayout
            self.uses = uses
            self.renamedFields = renamedFields
            self.stillNamedIn = stillNamedIn
        }

        private enum CodingKeys: String, CodingKey {
            case name
            case layoutChanged = "layout_changed"
            case oldLayout = "old_layout"
            case newLayout = "new_layout"
            case uses
            case renamedFields = "renamed_fields"
            case stillNamedIn = "still_named_in"
            case cameAlong = "came_along"
        }
    }

    /// A held type found under a name of Ghidra's (`X.conflict`), under its own
    /// again: the C of every place that uses it reads the new name (§16.1 L3).
    public struct RenamedType: Codable, Sendable, Equatable {
        public var name: String
        public var was: String
        /// The tag its structure, that had this name, has now.
        public var content: String?
        public var uses: Int
    }

    /// A held type that keeps a name of Ghidra's, because the program has other
    /// types of its own name (`beside`, with their uses): the review settles it.
    public struct SetAsideType: Codable, Sendable, Equatable {
        public var name: String
        public var uses: Int
        public var beside: [String: Int]
    }

    struct TakenRefresh: Sendable {
        var setAside: [SetAsideType] = []
        var renamed: [RenamedType] = []
        var updated: [TakenRefreshed] = []
        var returned: [String] = []
        /// L5: own types the archive holds as another module's, now taken.
        var adopted: [String] = []
        /// L2, L5: types this module wrote, whose copy is the archive's
        /// version, held from this publish on.
        var held: [String] = []
        /// L3: returned types withdrawn as a library's, with the type each is.
        var returnedAs: [String: String] = [:]
        /// L5: the migration proposal that kept the module's own versions.
        var migration: String?
        var warnings: [PublishWarning] = []
    }

    /// An own type the archive holds, as another module's, with another text.
    struct DivergedType: Decodable, Sendable {
        var name: String
        var origin: String
        var moduleC: String
        var sharedC: String

        private enum CodingKeys: String, CodingKey {
            case name, origin
            case moduleC = "module_c"
            case sharedC = "shared_c"
        }
    }

    /// A type whose archive's version could not be put into the program: the
    /// others went on (TOOL_CONTRACTS §16.1 L3).
    private struct NotTaken: Decodable {
        var name: String
        var reason: String
        /// The refusal by name, where it has one of its own.
        var code: String?

        var warning: PublishWarning {
            PublishWarning(code == "other_board" ? .otherBoard : .typesRefresh, "\(name) was not brought to the shared archive's version: \(reason)")
        }
    }

    /// The owner's `/v1/types/refresh`, in the publish's turn, with the L5
    /// migration (TOOL_CONTRACTS §16.1): an agreed migration proposal's text
    /// is the module's own again first, so this publish applies it; an own
    /// type the archive holds as another module's is taken — at once when
    /// the texts agree, after its own text is kept as a proposal when they do
    /// not. A failure is a warning: what it left is done at the next publish.
    func refreshTaken(_ module: SHA256Digest) async -> TakenRefresh {
        var done = TakenRefresh()
        // An agreed migration made the module's own again — apart from the
        // refresh, so a text that cannot be restored never stops L3.
        var restored: Set<String> = []
        if typeProposals != nil {
            do {
                let settled = try await settleProposals(module, dry: false)
                let agreed = await applicableTaken(module, settled)
                let outcome = await restoreAgreed(agreed) { _ = try await typesCall(module, $0.call, body: $0.body) }
                restored = Set(outcome.restored.flatMap { Self.toRestore([$0]).texts.keys })
                done.warnings += outcome.refused.map { refusal in
                    PublishWarning(.typesRefresh, "the agreed proposal \(refusal.item.id) of "
                        + "\(refusal.item.names.sorted().joined(separator: ", ")) was not made the module's own again: \(refusal.why)")
                }
            } catch {
                done.warnings.append(PublishWarning(.typesRefresh, "the agreed proposals were not compared with the "
                    + "shared types: \(error)"))
            }
        }
        do {
            let step = try TypesStep("/v1/types/refresh", await refreshBody(module))
            let data = try await typesCall(module, step.call, body: step.body)
            struct Answer: Decodable {
                var renamed: [RenamedType]?
                var setAside: [SetAsideType]?
                var updated: [TakenRefreshed]?
                var returned: [String]?
                var adopted: [String]?
                var held: [String]?
                var returnedAs: [String: String]?
                var diverged: [DivergedType]?
                var notTaken: [NotTaken]?
                private enum CodingKeys: String, CodingKey {
                    case renamed, updated, returned, adopted, held, diverged
                    case notTaken = "not_taken"
                    case setAside = "set_aside"
                    case returnedAs = "returned_as"
                }
            }
            let answer = try JSONDecoder().decode(Answer.self, from: data)
            done.renamed = answer.renamed ?? []
            done.setAside = answer.setAside ?? []
            done.updated = answer.updated ?? []
            done.returned = answer.returned ?? []
            done.adopted = answer.adopted ?? []
            done.held = answer.held ?? []
            done.returnedAs = answer.returnedAs ?? [:]
            done.warnings += (answer.notTaken ?? []).map(\.warning)
            let diverged = (answer.diverged ?? []).filter { !restored.contains($0.name) }
            if !diverged.isEmpty {
                done.migration = try await fileMigration(module, diverged)
                if done.migration == nil, let book = typeProposals, let first = diverged.first {
                    done.migration = await book.migrationKeeping(first.name, module: module.hex, text: Self.filedText(first).c)
                }
                let adopted = try await typesCall(module, "/v1/types/adopt", body: try JSONSerialization.data(
                    withJSONObject: ["names": diverged.map(\.name)]))
                struct Adopted: Decodable {
                    var updated: [TakenRefreshed]?
                    var notTaken: [NotTaken]?
                    private enum CodingKeys: String, CodingKey { case updated, notTaken = "not_taken" }
                }
                let took = try JSONDecoder().decode(Adopted.self, from: adopted)
                done.updated += took.updated ?? []
                done.warnings += (took.notTaken ?? []).map(\.warning)
                let left = Set((took.notTaken ?? []).map(\.name))
                done.adopted += diverged.map(\.name).filter { !left.contains($0) }
            }
        } catch {
            done.warnings.append(PublishWarning(.typesRefresh, "the types taken from the shared archive were not "
                                                + "brought to its version: \(error)"))
        }
        // L3: the verifier is told when the program takes the new layout, not
        // when a publish commits — a refused one would leave no remark, and the
        // next refresh finds nothing changed.
        noteLayoutsMoved(done.updated, module: module, revision: nil)
        // A publish refused after this answers with its refusal alone.
        if !done.renamed.isEmpty {
            configuration.log("types of \(module.hex.prefix(8)) under their own name again: "
                + done.renamed.map { "\($0.was) -> \($0.name), \($0.uses) uses" }.joined(separator: "; "))
        }
        return done
    }

    /// Whether L5 migrates the module's own copies: not an EC module's, whose
    /// board types stay its own until two boards can hold one name apart.
    func migrates(_ module: SHA256Digest) -> Bool {
        (try? project(module).state())?.module.kind != "EC"
    }

    /// Makes the agreed proposals' texts the module's own through `apply`, one
    /// proposal whole or not at all (TOOL_CONTRACTS §16.1 L2). Those that only
    /// describe have no text and are in neither list.
    private func restoreAgreed(_ proposals: [TypeProposalBook.Proposal], _ apply: (TypesStep) async throws -> Void) async
        -> (restored: [TypeProposalBook.Proposal], refused: [(item: TypeProposalBook.Proposal, why: String)]) {
        await Self.eachWhole(proposals.filter { !Self.toRestore([$0]).texts.isEmpty }) { some in
            let (texts, descriptions) = Self.toRestore(some)
            try await apply(try TypesStep("/v1/types/restore", ["types": texts, "descriptions": descriptions]))
        }
    }

    /// One call a publish makes on the module's types before it decides.
    struct TypesStep: Sendable {
        let call: String
        let body: Data

        init(_ call: String, _ body: [String: Any]) throws {
            self.call = call
            self.body = try JSONSerialization.data(withJSONObject: body)
        }

        var json: [String: Any] { ["call": call, "body": (try? JSONSerialization.jsonObject(with: body)) ?? [:]] }
    }

    /// What a dry run does in place of `refreshTaken`: the same steps, made
    /// and rolled back by each question asked of the owner (M6).
    struct TypesRehearsal: Sendable {
        var steps: [TypesStep] = []
        /// The agreed proposals whose texts the steps make the module's own.
        var restored: Set<String> = []
        /// The agreed proposals the publish would close first.
        var closed: Set<String> = []
        var warnings: [PublishWarning] = []
        /// `types_refresh` of the answer; nil when the owner could not say.
        var refresh: Data?
    }

    @TaskLocal static var rehearsal: TypesRehearsal?

    /// Whether the owner refused what it was asked, and not the lease.
    private static func isRefusal(_ error: Error) -> Bool {
        guard let error = error as? GhidraHostError else { return false }
        return error.kind == .refused && (400..<500).contains(error.status) && error.status != 403
    }

    /// All of them in one call; refused, each by itself, so that one text the
    /// program does not take holds back no other (issue cfefc20b). One refused
    /// is tried again after the others: it may name a type of theirs.
    static func eachWhole<Item>(_ items: [Item], _ apply: ([Item]) async throws -> Void) async
        -> (restored: [Item], refused: [(item: Item, why: String)]) {
        guard !items.isEmpty else { return ([], []) }
        do {
            try await apply(items)
            return (items, [])
        } catch {
            // An owner that is gone or does not answer says nothing of a text.
            guard items.count > 1, isRefusal(error) else { return ([], items.map { ($0, "\(error)") }) }
        }
        var restored: [Item] = [], refused: [(item: Item, why: String)] = [], waiting = items
        while !waiting.isEmpty {
            refused = []
            let before = restored.count
            for (place, item) in waiting.enumerated() {
                do {
                    try await apply([item])
                    restored.append(item)
                } catch {
                    guard isRefusal(error) else {
                        return (restored, refused + waiting[place...].map { ($0, "\(error)") })
                    }
                    refused.append((item, "\(error)"))
                }
            }
            guard restored.count > before else { break }
            waiting = refused.map(\.item)
        }
        return (restored, refused)
    }

    /// The C and the descriptions agreed proposals make the module's own again.
    /// A description alone goes into the archive with the merge and leaves what
    /// this module holds as it is.
    private static func toRestore(_ proposals: [TypeProposalBook.Proposal]) -> (texts: [String: String], descriptions: [String: String]) {
        var texts: [String: String] = [:], descriptions: [String: String] = [:]
        for proposal in proposals {
            let only = Set(proposal.describedOnly ?? [])
            for name in proposal.names where !only.contains(name) { texts[name] = proposal.moduleC[name] }
            for (name, words) in proposal.descriptions ?? [:] where !only.contains(name) { descriptions[name] = words }
        }
        return (texts, descriptions)
    }

    /// `first` and as many of `steps` as the owner makes over them, and why the next one fails.
    static func stepsThatHold<Step>(_ steps: [Step], after first: [Step], _ ask: ([Step]) async throws -> Void) async
        -> (steps: [Step], failed: String?) {
        var held = first
        for step in steps {
            do { try await ask(held + [step]) } catch { return (held, "\(error)") }
            held.append(step)
        }
        return (held, nil)
    }

    private func refreshBody(_ module: SHA256Digest) async -> [String: Any] {
        var body: [String: Any] = ["migrate": migrates(module)]
        if let retake = await typeProposals?.appliedTaken(module: module.hex), !retake.isEmpty { body["retake"] = retake }
        return body
    }

    /// `refreshTaken` for a dry run: which steps the publish would make, each
    /// asked of the owner over the ones before it, and nothing kept.
    /// `refresh` is the publish preview's `types_refresh` — held types given
    /// their own name back (`renamed`) or that cannot have it (`set_aside`),
    /// taken types the archive changed (`updated`, both texts), taken types it
    /// no longer holds (`returned`), own copies L5 would take (`adopted`) or
    /// keep as a proposal first (`diverged`, both texts).
    func rehearseTaken(_ module: SHA256Digest) async -> TypesRehearsal {
        var done = TypesRehearsal()
        func ask(_ steps: [TypesStep]) async throws -> Data {
            try await typesCall(module, "/v1/types/rehearse", body: try JSONSerialization.data(
                withJSONObject: ["first": steps.map(\.json)]))
        }
        var names: Set<String> = []
        if typeProposals != nil {
            do {
                let settled = try await settleProposals(module, dry: true)
                done.closed = settled.closed
                done.warnings += settled.warnings
                let agreed = await applicableTaken(module, settled)
                var steps: [TypesStep] = []
                let outcome = await restoreAgreed(agreed) { step in
                    _ = try await ask(steps + [step])
                    steps.append(step)
                }
                done.steps = steps
                done.restored = Set(outcome.restored.map(\.id))
                names = Set(outcome.restored.flatMap { Self.toRestore([$0]).texts.keys })
                done.warnings += outcome.refused.map { refusal in
                    PublishWarning(.typesRefresh, "the agreed proposal \(refusal.item.id) of "
                        + "\(refusal.item.names.sorted().joined(separator: ", ")) cannot be made the module's own again: \(refusal.why)")
                }
            } catch {
                done.warnings.append(PublishWarning(.typesRefresh, "the agreed proposals were not compared with the shared types: \(error)"))
            }
        }
        do {
            var body = await refreshBody(module)
            let refresh = try TypesStep("/v1/types/refresh", body)
            body["dry_run"] = true
            let data = try await ask(done.steps + [try TypesStep(refresh.call, body)])
            var answer = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            let diverged = (answer["diverged"] as? [[String: Any]] ?? []).filter { !names.contains($0["name"] as? String ?? "") }
            // One that only leaves something out is taken with nothing to keep.
            let filed = diverged.filter { type in
                guard let c = type["module_c"] as? String, let shared = type["shared_c"] as? String else { return true }
                return TypeText.filled(archive: shared, proposed: c, members: true).c != shared
            }
            answer["diverged"] = filed.isEmpty ? nil : filed
            let kept = Set(filed.compactMap { $0["name"] as? String })
            let bare = diverged.compactMap { $0["name"] as? String }.filter { !kept.contains($0) }
            if typeProposals != nil, !bare.isEmpty { answer["adopted"] = (answer["adopted"] as? [String] ?? []) + bare }
            var preview: [String: Any] = [:]
            for key in ["renamed", "set_aside", "updated", "not_taken", "returned", "returned_as", "adopted", "held", "diverged"] {
                if let value = answer[key] { preview[key] = value }
            }
            let along = (preview["updated"] as? [[String: Any]] ?? []).flatMap { $0["came_along"] as? [Any] ?? [] }
            if !along.isEmpty { preview["types_came_along"] = along }
            // Nothing for it to do, and no question pays for it.
            var real: [TypesStep] = []
            if body["retake"] != nil || !diverged.isEmpty || preview.values.contains(where: { !(($0 as? [Any])?.isEmpty ?? true) }) { real.append(refresh) }
            // Without a book nothing keeps the module's own version: not taken.
            if !diverged.isEmpty, typeProposals != nil {
                real.append(try TypesStep("/v1/types/adopt", ["names": diverged.compactMap { $0["name"] as? String }]))
            }
            if !migrates(module) { preview["migration"] = "none: an EC module keeps its own copies" }
            done.refresh = try JSONSerialization.data(withJSONObject: preview)
            // One that fails is a warning in the publish, which decides without
            // it and what comes after it.
            let (steps, failed) = await Self.stepsThatHold(real, after: done.steps) { _ = try await ask($0) }
            done.steps = steps
            if let failed {
                done.warnings.append(PublishWarning(.typesRefresh, "the types taken from the shared archive will not all be "
                    + "brought to its version: \(failed)"))
            }
        } catch {
            done.warnings.append(PublishWarning(.typesRefresh, "what the publish does to the types taken from the shared archive "
                + "could not be worked out: \(error)"))
        }
        return done
    }

    /// The module's own versions of `diverged`, kept as an L5 migration
    /// proposal; nil when a live one of the module keeps them all already.
    /// Without a proposal book nothing could keep them: refused, so the
    /// module goes on holding its own.
    private func fileMigration(_ module: SHA256Digest, _ diverged: [DivergedType]) async throws -> String? {
        guard let book = typeProposals else {
            throw GhidraHostError(.refused, "no type proposals to keep the module's own versions in", status: 409)
        }
        let state = try? project(module).state()
        // One that only leaves something out says nothing the archive does not.
        let diverged = diverged.filter { Self.filedText($0).c != $0.sharedC }
        guard !diverged.isEmpty else { return nil }
        var draft = TypeProposalBook.Draft(
            module: module.hex, name: state?.module.name, bits: moduleGroup(module) ?? "X64",
            names: diverged.map(\.name),
            moduleC: Dictionary(diverged.map { ($0.name, Self.filedText($0).c) }, uniquingKeysWith: { first, _ in first }),
            sharedC: Dictionary(diverged.map { ($0.name, $0.sharedC) }, uniquingKeysWith: { first, _ in first }),
            origins: Dictionary(diverged.map { ($0.name, $0.origin) }, uniquingKeysWith: { first, _ in first }))
        for type in diverged {
            let (c, kept) = Self.filedText(type), gone = TypeText.fieldsGone(archive: type.sharedC, proposed: c)
            if !kept.isEmpty { draft.kept[type.name] = kept }
            if !gone.isEmpty { draft.fieldsGone[type.name] = gone }
        }
        return try await book.fileMigration(draft, revision: state?.published?.rev)?.id
    }

    /// The module's version as its migration proposal has it: with the enum
    /// members and comments only the archive has.
    private static func filedText(_ type: DivergedType) -> (c: String, kept: [String]) {
        TypeText.filled(archive: type.sharedC, proposed: type.moduleC, members: true)
    }

    /// A remark on the module's ticket for each taken type whose layout moved.
    func noteLayoutsMoved(_ updated: [TakenRefreshed], module: SHA256Digest, revision: Int?) {
        let moved = updated.filter { $0.layoutChanged || !($0.renamedFields ?? []).isEmpty }
        guard let tickets, !moved.isEmpty else { return }
        let name = try? project(module).state().module.name
        Task.detached {
            let server = TicketBook.Caller(author: "byteripper-server", holder: "server")
            for each in moved {
                _ = try? await tickets.add(
                    TicketBook.NewRemark(severity: .misleading, text: Self.layoutRemark(each), revision: revision),
                    module: module.hex, name: name, reviewer: nil, by: server)
            }
        }
    }

    static func layoutRemark(_ type: TakenRefreshed) -> String {
        var text = ""
        if type.layoutChanged {
            text = "The shared type \(type.name) changed its layout in the shared archive, and this module took the new "
                + "version at its publish: was \(type.oldLayout ?? "?"), is \(type.newLayout ?? "?") (size, then each "
                + "field's offset+size). Read again what uses it"
            if let uses = type.uses, !uses.isEmpty { text += ": " + uses.joined(separator: "; ") }
            text += "."
        }
        if let renamed = type.renamedFields, !renamed.isEmpty {
            if !text.isEmpty { text += " " }
            text += "The new version of \(type.name) renames fields: " + renamed.joined(separator: ", ") + "."
            if let named = type.stillNamedIn, !named.isEmpty {
                text += " These functions still name an old field in a plate, a comment or a local; correct them: "
                    + named.joined(separator: ", ") + "."
            }
        }
        return text
    }
}

// MARK: - A shared type's library, named in the archive

extension GhidraHost {
    /// The libraries a shared type can belong to: `Owner.TYPE_LIBRARIES`,
    /// which the merge checks, word for word, `board:<board>` and
    /// `standard:<name>`.
    public static let typeLibraries = [
        "edk2", "amd", "intel", "toolchain",
        "insyde", "ami", "phoenix", "byosoft",
        "lenovo", "dell", "hp", "asus", "acer", "msi", "getac", "panasonic", "toshiba", "fujitsu", "samsung",
        "gigabyte", "microsoft",
        "compal", "quanta", "wistron", "inventec", "pegatron", "clevo", "foxconn",
        "ite", "nuvoton", "ene", "microchip", "realtek", "andes"]

    public static func isTypeLibrary(_ library: String) -> Bool {
        typeLibraries.contains(library)
            || library.range(of: #"^(board|standard):[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"#, options: .regularExpression) != nil
    }

    /// `ghidra_type_library`: the library of types the shared archive holds,
    /// named — or, with no names, the types it holds with none.
    public struct TypeLibraryRequest: Codable, Equatable, Sendable {
        public var bits: String
        public var names: [String]
        public var library: String?
        public var reason: String?

        public init(bits: String, names: [String] = [], library: String? = nil, reason: String? = nil) {
            self.bits = bits
            self.names = names
            self.library = library
            self.reason = reason
        }
    }

    /// Names the library of types the archive holds, as its next version
    /// (TOOL_CONTRACTS §16.1 L1): a type shared before the rule, or one whose
    /// library was wrong. No module is taken: it is the archive's, not a
    /// program's. With no names: the archive's types without a library.
    public func typeLibraryCall(_ request: TypeLibraryRequest, holder: String) async throws -> Data {
        let bits = request.bits
        guard ContentStore.typeArchiveBits.contains(bits) else {
            throw GhidraHostError(.refused, "`bits` is one of " + ContentStore.typeArchiveBits.joined(separator: ", "),
                                  status: 400)
        }
        let (folder, current) = try await archiveWorkingCopy(bits: bits)
        defer { try? FileManager.default.removeItem(at: folder) }
        let originURL = folder.appendingPathComponent(Self.archiveFileNames(bits: bits)["origin.json"]!)
        var origins = (try? JSONSerialization.jsonObject(with: Data(contentsOf: originURL)) as? [String: Any]) ?? [:]
        func library(_ name: String) -> String { (origins[name] as? [String: Any])?["library"] as? String ?? "" }
        guard !request.names.isEmpty else {
            let none = origins.keys.filter { library($0).isEmpty }.sorted()
            // Shared before writers were recorded: who wrote it is unknown,
            // and any module holding it as it is may name its library.
            let unrecorded = none.filter { (origins[$0] as? [String: Any])?["module"] == nil }
            return try JSONSerialization.data(withJSONObject: [
                "bits": bits, "version": current?.version ?? 0,
                "without_library": Self.untaggedNames(none), "count": Self.untaggedNames(none).count,
                "unrecorded": Self.untaggedNames(unrecorded)] as [String: Any],
                options: [.sortedKeys])
        }
        guard let named = request.library?.trimmingCharacters(in: .whitespaces), Self.isTypeLibrary(named) else {
            throw GhidraHostError(.refused, "`library` is one of " + Self.typeLibraries.joined(separator: ", ")
                                  + ", or board:<board> for what only one board's images share", status: 400)
        }
        // A structure and its typedef are one type: both are named.
        var names: [String] = []
        for name in request.names {
            for each in [name, name.hasPrefix("_") ? String(name.dropFirst()) : "_" + name]
            where origins[each] != nil && !names.contains(each) { names.append(each) }
        }
        let unknown = request.names.filter { name in
            let tag = "_" + name
            let bare = String(name.dropFirst())
            return !names.contains(name) && !names.contains(tag) && !names.contains(bare)
        }
        guard unknown.isEmpty else {
            throw GhidraHostError(.refused, "the shared \(bits) types record no " + unknown.joined(separator: ", ")
                                  + "; nothing was changed. `ghidra_type_library` with `bits` alone lists the "
                                  + "types that have no library", status: 404)
        }
        var was: [String] = []
        var changed: [String] = []
        for name in names {
            let before = library(name)
            if before == named { continue }
            if !before.isEmpty { was.append("\(name) was \(before)") }
            var entry = origins[name] as? [String: Any] ?? [:]
            entry["library"] = named
            origins[name] = entry
            changed.append(name)
        }
        var answer: [String: Any] = ["bits": bits, "library": named, "names": Self.untaggedNames(names)]
        guard !changed.isEmpty else {
            answer["unchanged"] = true
            return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
        }
        try JSONSerialization.data(withJSONObject: origins, options: [.sortedKeys]).write(to: originURL)
        var files: [String: SHA256Digest] = [:]
        for (stored, local) in Self.archiveFileNames(bits: bits) {
            let url = folder.appendingPathComponent(local)
            files[stored] = try await writer.writeObject(
                FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : Data("{}".utf8))
        }
        var reason = "library of \(Self.untaggedNames(changed).joined(separator: ", ")) named \(named)"
        if !was.isEmpty { reason += " (\(was.joined(separator: "; ")))" }
        if let why = request.reason { reason += ": \(why)" }
        let version = TypeArchiveVersion(version: (current?.version ?? 0) + 1, files: files, at: Self.now(),
                                         by: holderName(holder), module: nil, rev: nil, amended: changed,
                                         reason: reason)
        do {
            _ = try await writer.writeTypeArchive(bits: bits, version: version)
        } catch CodeAnalysisError.analysisMismatch(let why) {
            throw GhidraHostError(.refused, "a publish changed the shared types while this was worked out, and "
                                  + "they are as it left them (\(why)). Send the same call again", status: 503)
        }
        try await refreshArchiveCopy(bits: bits)
        answer["version"] = version.version
        do {
            let left = try await boardMembers(bits: bits, names: changed)
            if !left.isEmpty { answer["warnings"] = left.map { ["code": "board_member", "text": $0.text] } }
        } catch {
            answer["warnings"] = [["code": "board_member", "text": "whether one of these is now made of a board's type was not "
                                   + "checked: \(error)"]]
        }
        return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
    }

    /// Of the shared types as they are now: those `names` name, or that are
    /// made of one of them, which are another library's made of a board's.
    /// Only an owner reads an archive: a running one of the group, else one
    /// started for it.
    private func boardMembers(bits: String, names: [String]) async throws -> [BoardMember] {
        let group = GhidraProject.all(in: configuration.projectsRoot).filter { project in
            (try? project.state()).map { Self.typeGroup($0) == bits } == true
        }
        guard !group.isEmpty else { return [] }
        let (folder, _) = try await archiveWorkingCopy(bits: bits)
        defer { try? FileManager.default.removeItem(at: folder) }
        let body = try JSONSerialization.data(withJSONObject: ["archive": folder.path, "names": names, "holders": true] as [String: Any])
        // One that runs and has no call first, then the busy ones, then the rest;
        // three tries, so that a store of broken projects is not opened whole.
        func rank(_ project: GhidraProject) -> Int { livingOwner(project) == nil ? 2 : (inFlight[project.module] ?? 0) > 0 ? 1 : 0 }
        var failure: Error?
        for reader in group.sorted(by: { rank($0) < rank($1) }).prefix(3) {
            beginCall(reader.module)
            defer { endCall(reader.module) }
            do {
                let data = try await Self.call(try await owner(of: reader.module).port, "POST", "/v1/types/board-members", body: body).data
                return BoardMember.read(try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:])
            } catch { failure = error }
        }
        throw failure ?? GhidraHostError(.owner, "no owner could read the shared types")
    }
}

// MARK: - The writer's way (TOOL_CONTRACTS §16.1 L2)

extension GhidraHost {
    /// The writes that edit a type, whose `writer_edit` only the host may give.
    nonisolated static let writersWayPaths: Set<String> = ["/v1/type", "/v1/set/equate"]

    nonisolated static func withoutWriterEdit(_ body: Data) -> Data {
        guard var object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              object["writer_edit"] != nil else { return body }
        object["writer_edit"] = nil
        return (try? JSONSerialization.data(withJSONObject: object)) ?? body
    }

    nonisolated static func withWriterEdit(_ body: Data, names: [String]) -> Data {
        guard var object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return body }
        object["writer_edit"] = names
        return (try? JSONSerialization.data(withJSONObject: object)) ?? body
    }

    /// Returns when the module that asks wrote the archive's current version of
    /// the refused type and no other module of its width holds it; otherwise
    /// throws the refusal, saying why the way is closed. One look at the
    /// archive's record and one pass over the store's modules, per refusal.
    func openWritersWay(_ module: SHA256Digest, refusal: GhidraHostError, since began: Date) async throws {
        // Every held type the call edits, each checked: the way opens for all
        // of them or for none (§16.1 L2).
        let names = refusal.names
        guard !names.isEmpty else { throw refusal }
        let state: ProjectState
        do { state = try project(module).state() } catch { throw refusal }
        let bits = Self.typeGroup(state)
        let writers = (try? await archiveWriters(names, bits: bits)) ?? [:]
        func closed(_ why: String) -> GhidraHostError {
            GhidraHostError(.refused, refusal.message + ". Its writer cannot change it alone either: " + why,
                            status: refusal.status, code: refusal.code)
        }
        var notWritten: [String] = []
        for name in names {
            guard let writer = writers[name], SHA256Digest(hex: writer) == module else {
                if let other = writers[name] {
                    notWritten.append("\(name): the archive's version was written by module " + String(other.prefix(12)))
                } else {
                    notWritten.append("\(name): who wrote the archive's version is not recorded")
                }
                continue
            }
        }
        if !notWritten.isEmpty { throw closed(notWritten.joined(separator: "; ")) }
        let holders = try await writersWayBlocking(names, module: module, bits: bits, since: began)
        let held = holders.filter { !$0.value.isEmpty }
        if !held.isEmpty {
            throw closed("other \(bits) modules hold it: " + held.keys.sorted()
                .map { "\($0): " + held[$0]!.sorted().joined(separator: ", ") }.joined(separator: "; "))
        }
    }
}

extension GhidraHost {
    /// `ghidra_type_definition`'s answer: the owner's, with the writer of the
    /// archive's version named as the store knows the module, and with
    /// `holders` the other modules of the width that hold the type.
    func typeDefinitionAnswer(_ module: SHA256Digest, owner data: Data, holders: Bool, name: String) async -> Data {
        guard var answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              answer["shared"] is [String: Any] else { return data }
        if let writer = answer["shared_writer"] as? String, let digest = SHA256Digest(hex: writer) {
            let names = (try? await writer_names()) ?? [:]
            if let shown = names[digest] { answer["shared_writer_name"] = shown }
        }
        if holders, let state = try? project(module).state() {
            let resolved = (answer["resolved"] as? String) ?? name
            let bits = Self.typeGroup(state)
            // Decides nothing: the definition is answered without them (M14).
            do {
                let found = try await writersWayOtherHolders(
                    [resolved], archive: await archiveTexts([resolved], module: module, bits: bits), module: module, bits: bits)
                answer["holders"] = Set(found.values.flatMap { $0 }).sorted()
            } catch {
                answer["holders_unknown"] = (error as? GhidraHostError)?.message
                    ?? "a module's stored analysis or review could not be read, so who else holds the type is not known"
            }
        }
        return (try? JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])) ?? data
    }

    private func writer_names() async throws -> [SHA256Digest: String] {
        Dictionary(try await writer.newestAnalyses().map { ($0.module.sha256, $0.module.name) },
                   uniquingKeysWith: { first, _ in first })
    }
}
