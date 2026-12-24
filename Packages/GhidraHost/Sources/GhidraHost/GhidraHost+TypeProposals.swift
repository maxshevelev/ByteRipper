import CodeAnalysis
import Foundation

/// Agents agreeing a replacement of shared definitions (`TypeProposalBook`) —
/// shared types and library registry entries: the host finds what the
/// module's publish would replace, keeps both texts in the proposal, and
/// applies an agreed proposal at the module's next publish.
extension GhidraHost {
    public func typeProposalCall(_ request: TypeProposalBook.Request, holder: String) async throws -> Data {
        guard let book = typeProposals else {
            throw GhidraHostError(.install, "this host keeps no type proposals: there is no analysis server to keep them")
        }
        let caller = TicketBook.Caller(author: request.agent ?? "", holder: holderName(holder))
        func id() throws -> String {
            guard let id = request.id?.trimmingCharacters(in: .whitespaces), !id.isEmpty else {
                throw GhidraHostError(.refused, "name the proposal's `id`, as `ghidra_type_proposals` lists it", status: 400)
            }
            return id
        }
        func encoded(_ proposal: TypeProposalBook.Proposal) throws -> Data {
            switch request.view {
            case nil: return try TicketBook.encoder.encode(TypeProposalBook.Listed(proposal))
            case .summary: return try TicketBook.encoder.encode(TypeProposalBook.Summary(proposal))
            case .proposal: return try TicketBook.encoder.encode(TypeProposalBook.Summary(proposal, withTypes: true))
            }
        }
        switch request.action {
        case .list:
            let rows = await book.list(state: request.state, module: request.module)
            if request.view == nil { return try TicketBook.encoder.encode(rows.map(TypeProposalBook.Listed.init)) }
            return try TicketBook.encoder.encode(rows.map { TypeProposalBook.Summary($0) })
        case .read:
            guard let proposal = await book.proposal(try id()) else {
                throw GhidraHostError(.refused, "no type proposal \(try id())", status: 404)
            }
            if let wanted = request.entry?.trimmingCharacters(in: .whitespaces), !wanted.isEmpty {
                guard let entry = proposal.entries?[wanted] else {
                    let held = (proposal.entries ?? [:]).keys.sorted().joined(separator: ", ")
                    throw GhidraHostError(.refused, "proposal \(proposal.id) has no entry \(wanted)"
                                          + (held.isEmpty ? "" : "; it has \(held)"), status: 404)
                }
                struct One: Encodable {
                    let proposal: String
                    let id: String
                    let entry: TypeProposalBook.Entry
                }
                return try TicketBook.encoder.encode(One(proposal: proposal.id, id: wanted, entry: entry))
            }
            return try encoded(proposal)
        case .propose:
            guard let text = request.module, let module = SHA256Digest(hex: text.trimmingCharacters(in: .whitespaces).lowercased()) else {
                throw GhidraHostError(.refused, "name the `module`, by the SHA-256 of its bytes", status: 400)
            }
            let draft: TypeProposalBook.Draft
            if let change = request.change {
                draft = try await changeDraft(change, module: module)
            } else if let c = request.c?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
                draft = try await takenDraft(module, c: c, description: request.description, holder: holder)
            } else {
                draft = try await proposalDraft(module, holder: holder)
            }
            return try encoded(try await book.propose(draft, reason: request.reason ?? "", by: caller))
        case .vote:
            guard let choice = request.choice else {
                throw GhidraHostError(.refused, "give `choice`: agree or object", status: 400)
            }
            let voted = try await book.vote(try id(), choice: choice, text: request.text, by: caller)
            return try encoded(await applyIfAgreedChange(voted))
        case .withdraw:
            return try encoded(try await book.withdraw(try id(), note: request.text, by: caller))
        }
    }

    /// An administrator's decision from the console: agreed or rejected,
    /// whatever the votes; an agreed change of the registry is applied now.
    public func decideProposal(_ id: String, agree: Bool, note: String?, by: String) async throws -> TypeProposalBook.Proposal {
        guard let book = typeProposals else {
            throw GhidraHostError(.install, "this host keeps no type proposals: there is no analysis server to keep them")
        }
        return await applyIfAgreedChange(try await book.force(id, agree: agree, note: note, by: by))
    }

    /// A change of the registry, as a proposal carries it: what the registry
    /// would do is asked first, and a change it would refuse is not proposed.
    func changeDraft(_ change: LibraryChange, module: SHA256Digest) async throws -> TypeProposalBook.Draft {
        guard change.action != .cite else {
            throw GhidraHostError(.refused, "a citation only adds: give it with `ghidra_library_cite`", status: 400)
        }
        var asked = change
        asked.reason = asked.reason ?? "proposed"
        _ = try await writer.changeLibrary(asked, by: "agent", module: module, dryRun: true)
        return TypeProposalBook.Draft(module: module.hex, name: try? project(module).state().module.name, bits: "",
                                      names: [], moduleC: [:], sharedC: [:], origins: [:], change: change)
    }

    /// An agreed change of the registry applied: its history keeps the
    /// proposal's reason and who agreed. One the registry no longer takes is
    /// closed, saying why.
    func applyIfAgreedChange(_ proposal: TypeProposalBook.Proposal) async -> TypeProposalBook.Proposal {
        guard proposal.state == .agreed, var change = proposal.change, let book = typeProposals,
              let module = SHA256Digest(hex: proposal.module) else { return proposal }
        change.reason = Self.takenReason(proposal)
        do {
            _ = try await writer.changeLibrary(change, by: "agent", module: module, dryRun: false)
            try await book.markApplied([proposal.id], revision: nil, version: nil)
        } catch {
            _ = try? await book.notApplied(proposal.id, note: "\(error)")
        }
        return await book.proposal(proposal.id) ?? proposal
    }

    /// What the module's publish would replace, read from the module in work:
    /// each replaced type as the module defines it and as the shared types
    /// hold it. Only the module's holder proposes: it is the one whose
    /// publish will apply it.
    func proposalDraft(_ module: SHA256Digest, holder: String) async throws -> TypeProposalBook.Draft {
        guard let held = workLease(module), held.holder == holderName(holder) else {
            throw GhidraHostError(.refused, "take the module into work first (`ghidra_take`): only its holder proposes what "
                + "its publish would replace", status: 409)
        }
        // One dry export answers both: the type conflicts in its headers, the
        // registry's offer in the artifact.
        beginCall(module)
        defer { endCall(module) }
        let record = try await owner(of: module)
        let (raw, headers) = try await Self.call(record.port, "POST", "/v1/publish?dry_run=1", timeout: 3600)
        let origins = Self.typeOrigins(headers["x-owner-type-origins"])
        let names = (headers["x-owner-type-conflicts"] ?? "").split(separator: ",").map(String.init)
            .filter { !(origins[$0] ?? "").hasPrefix("withdrawn ") }
        var moduleC: [String: String] = [:]
        var sharedC: [String: String] = [:]
        for name in names {
            let definition = try await typeDefinition(module, name: name)
            moduleC[name] = definition.program
            sharedC[name] = definition.shared
        }
        let language = try await ownerLanguage(module) ?? ""
        let offer = try Self.libraryOffer(try await Self.call(record.port, "GET", "/v1/library").data, artifact: raw,
                                         guids: try? await writer.readGuidRegistry())
        let entries = try await libraryReplacements(module, raw: raw, offer: offer.proposals,
                                                    reviewed: headers["x-owner-reviewed"] == "true")
        return TypeProposalBook.Draft(module: module.hex, name: try? project(module).state().module.name,
                                      bits: Self.archiveBits(language: language), names: names, moduleC: moduleC,
                                      sharedC: sharedC, origins: origins.filter { names.contains($0.key) },
                                      entries: entries)
    }

    /// TOOL_CONTRACTS §16.1 L2: why an EC module may not propose its own
    /// `name` over the archive's, or nil when it may. The archive's type must
    /// have a library; a board's (`board:<board>`) only when the module is that
    /// board's image — its name, which the person gave it, names the board, or,
    /// when the name names none, it wrote or holds (`held`) a type of that board; any other library only
    /// when the text names no board the archive knows.
    nonisolated static func ecProposalRefusal(name: String, origins: [String: Any], module: String,
                                              moduleName: String = "", held: [String] = [],
                                              text: String) -> String? {
        func entry(_ key: String) -> [String: Any]? { origins[key] as? [String: Any] }
        let twin = name.hasPrefix("_") ? String(name.dropFirst()) : "_" + name
        let library = (entry(name)?["library"] as? String) ?? (entry(twin)?["library"] as? String) ?? ""
        guard !library.isEmpty else {
            return "the archive's \(name) has no library yet: give it one first (`ghidra_type` with `name` and `library`), "
                + "then propose (TOOL_CONTRACTS §16.1 L1)"
        }
        // A mention is the board's name as a word of its own, `-` or `_` between its parts.
        func names(_ board: String, in text: String) -> Bool {
            let parts = board.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { NSRegularExpression.escapedPattern(for: String($0)) }
            let pattern = "(?<![A-Za-z0-9])" + parts.joined(separator: "[-_]") + "(?![A-Za-z0-9])"
            return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        let heldNames = Set(held.flatMap { [$0, $0.hasPrefix("_") ? String($0.dropFirst()) : "_" + $0] })
        var boards: Set<String> = []
        var ownBoards: Set<String> = []
        for (key, value) in origins {
            guard let record = value as? [String: Any], let other = record["library"] as? String,
                  other.hasPrefix("board:") else { continue }
            let board = String(other.dropFirst("board:".count))
            boards.insert(board)
            if (record["module"] as? String)?.lowercased() == module.lowercased() || heldNames.contains(key) {
                ownBoards.insert(board)
            }
        }
        // The name the person gave decides when it names a board: a type of
        // another board taken by mistake does not make the module its image.
        let byName = boards.filter { names($0, in: moduleName) }
        if !byName.isEmpty { ownBoards = byName }
        if library.hasPrefix("board:") {
            let board = String(library.dropFirst("board:".count))
            if ownBoards.contains(board) { return nil }
            return "\(name) is \(board)'s type (\(library)) and nothing says this module is that board's image — its name "
                + "does not name the board and it neither wrote nor holds a type of it: a type that differs "
                + "because the boards differ is no proposal but this board's own, under its suffix and `board:<board>` "
                + "(ghidra-ec rule 2a)"
        }
        let named = boards.sorted().filter { names($0, in: text) }
        guard named.isEmpty else {
            return "\(name) is \(library)'s and the proposed text names a board (\(named.joined(separator: ", "))): a "
                + "chip's, a standard's or a vendor's type names no board (ghidra-ec rule 2a)"
        }
        return nil
    }

    /// TOOL_CONTRACTS §16.1 L2: a change of types the module took from the
    /// archive, as C. The owner defines the C in a transaction it rolls
    /// back, so the text is checked as a definition and kept as the owner
    /// prints it; each type it defines must be one the archive holds, and
    /// differ from it.
    func takenDraft(_ module: SHA256Digest, c: String, description: String? = nil,
                    holder: String) async throws -> TypeProposalBook.Draft {
        guard let held = workLease(module), held.holder == holderName(holder) else {
            throw GhidraHostError(.refused, "take the module into work first (`ghidra_take`): only its holder proposes a "
                + "change of the types it took", status: 409)
        }
        let data = try await typesCall(module, "/v1/type/check", body: try JSONSerialization.data(withJSONObject: ["c": c]))
        struct Checked: Decodable { var texts: [String: String] }
        let texts = try JSONDecoder().decode(Checked.self, from: data).texts
        guard !texts.isEmpty else {
            throw GhidraHostError(.refused, "the C defines no type: give the taken types as they should be", status: 400)
        }
        var moduleC: [String: String] = [:]
        var sharedC: [String: String] = [:]
        for (name, text) in texts.sorted(by: { $0.key < $1.key }) {
            // A type held at a library's older revision (§16.1 L6) is proposed
            // with that revision; until a publish can apply one to the
            // revision rather than over the current version, it is refused.
            if let revision = try await heldRevision(module, name: name) {
                throw GhidraHostError(.refused, "this module holds \(name) at the revision \(revision): a proposal of a type "
                    + "held at a revision is compared with that revision, which a proposal cannot do yet — say it in a "
                    + "ticket remark or `ghidra_report_issue`; nothing was proposed", status: 409)
            }
            let shared = try await typeDefinition(module, name: name).shared
            guard !shared.isEmpty else {
                throw GhidraHostError(.refused, "the shared types hold no \(name): a type of this module's own is defined "
                    + "with `ghidra_type`, not proposed", status: 409)
            }
            guard shared != text else { continue }
            moduleC[name] = text
            sharedC[name] = shared
        }
        // A description is one type's: the typedef the C names, or its only
        // type; a change of it alone is a change too (§16.1 L2).
        var described: (name: String, words: String)?
        if let words = description?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty {
            let named = texts.keys.filter { !$0.hasPrefix("_") }
            guard let one = named.count == 1 ? named.first : (texts.count == 1 ? texts.keys.first : nil) else {
                throw GhidraHostError(.refused, "`description` is one type's: propose the types it describes one at a time",
                                      status: 400)
            }
            described = (one, words)
            if moduleC[one] == nil {
                moduleC[one] = texts[one]
                sharedC[one] = try await typeDefinition(module, name: one).shared
            }
        }
        guard !moduleC.isEmpty else {
            throw GhidraHostError(.refused, "the C says what the shared types already hold: there is nothing to propose",
                                  status: 409)
        }
        // An EC module's own type over the archive's: no other board's (§16.1 L2).
        if let state = try? project(module).state(), state.module.kind == "EC" {
            let (folder, _) = try await archiveWorkingCopy(bits: Self.typeGroup(state))
            defer { try? FileManager.default.removeItem(at: folder) }
            let sidecar = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
                .first { $0.lastPathComponent.hasSuffix(".gdt.origin.json") }
            let origins = sidecar.flatMap { try? JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as? [String: Any] } ?? [:]
            // What the module's last published review holds.
            var held: [String] = []
            if let review = (try? await writer.newestAnalyses())?.first(where: { $0.module.sha256 == module })?.reading?.review,
               let data = try? await writer.readObject(review),
               let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                held = object["held"] as? [String] ?? []
            }
            for name in moduleC.keys.sorted() {
                if let why = Self.ecProposalRefusal(name: name, origins: origins, module: module.hex, moduleName: state.module.name,
                                                    held: held, text: moduleC[name] ?? "") {
                    throw GhidraHostError(.refused, why, status: 409)
                }
            }
        }
        let language = try await ownerLanguage(module) ?? ""
        let bits = Self.archiveBits(language: language)
        var draft = TypeProposalBook.Draft(module: module.hex, name: try? project(module).state().module.name,
                                           bits: bits, names: moduleC.keys.sorted(), moduleC: moduleC, sharedC: sharedC,
                                           origins: try await archiveWriters(moduleC.keys.sorted(), bits: bits))
        draft.taken = true
        if let described { draft.descriptions = [described.name: described.words] }
        return draft
    }

    /// The modules that wrote the archive's copies of `names`, as the
    /// archive records them — a structure's writer is its typedef's — for a
    /// proposal made without a dry publish (issue 070f6c79). A type shared
    /// before writers were recorded has none.
    func archiveWriters(_ names: [String], bits: String) async throws -> [String: String] {
        guard ContentStore.typeArchiveBits.contains(bits) else { return [:] }
        let (folder, _) = try await archiveWorkingCopy(bits: bits)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(Self.archiveFileNames(bits: bits)["origin.json"]!)
        let origins = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]) ?? [:]
        var writers: [String: String] = [:]
        for name in names {
            for each in [name, Self.typeTwin(name)] {
                if let writer = (origins[each] as? [String: Any])?["module"] as? String, !writer.isEmpty {
                    writers[name] = writer
                    break
                }
            }
        }
        return writers
    }

    /// Whether `tag` is the structure, union or enum the typedef's C is
    /// written over (`typedef struct _NAME { … } NAME;`): then the tag's
    /// members are in that text, and what was agreed of the typedef is
    /// agreed of the tag. A pointer, function or scalar typedef, or a
    /// typedef of another tag, says nothing of `tag`.
    nonisolated static func isTagOfTypedef(_ tag: String, typedefC: String?) -> Bool {
        guard tag.hasPrefix("_"), let text = typedefC else { return false }
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init)
        guard words.count >= 4, words[0] == "typedef", ["struct", "union", "enum"].contains(words[1]) else { return false }
        let named = words[2].hasSuffix("{") ? String(words[2].dropLast()) : words[2]
        return named == tag && (words[2].hasSuffix("{") || words[3].hasPrefix("{"))
    }

    /// A structure's tag and its typedef: `_NAME` and `NAME`, one type.
    nonisolated static func typeTwin(_ name: String) -> String {
        name.hasPrefix("_") ? String(name.dropFirst()) : "_" + name
    }

    /// The registry entries the module's publish would replace, each with
    /// every field its review changes, as the entry holds it and as the module
    /// offers it: those the registry refuses as a replacement, and those a
    /// link would have to record over a differing review. Read from an export
    /// of the module as it is now; nothing is written.
    func libraryReplacements(_ module: SHA256Digest, raw: Data, offer: [LibraryProposal],
                             reviewed: Bool) async throws -> [String: TypeProposalBook.Entry] {
        var offered = try await keepingSharedBodies(try await ownWidth(try await Self.withoutLinked(offer, module: module, writer: writer), module: module), module: module)
        guard !offered.isEmpty || !offer.isEmpty else { return [:] }
        let first = try await Self.completions(raw, module: module, offer: offer, offered: offered, reviewed: reviewed, take: .none,
                                               writer: writer)
        let linkIDs = first.refused.compactMap(\.entry)
        // Those links taken, to see what the registry says of the rest.
        let probe = LibraryTake.these(Dictionary(linkIDs.map { ($0, "probe") }, uniquingKeysWith: { a, _ in a }))
        let completion = linkIDs.isEmpty ? first
            : try await Self.completions(raw, module: module, offer: offer, offered: offered, reviewed: reviewed, take: probe,
                                         writer: writer)
        offered += completion.proposals
        let rev = (try await writer.latestRevision(module: module))?.rev ?? 0
        let would = offered.isEmpty ? nil : try await writer.previewLibraryEntries(
            module: module, rev: rev, by: nil, proposals: offered, take: probe)
        let index = try await writer.readLibraryIndex()
        var found: [String: TypeProposalBook.Entry] = [:]
        if let would, !would.conflicts.isEmpty {
            let fields = try await Self.conflictFields(would.conflicts, offered: offered, writer: writer)
            for conflict in would.conflicts {
                found[conflict.id] = .init(name: conflict.name, proposedName: conflict.proposedName,
                                           heldBy: conflict.heldBy.module.hex, version: conflict.version,
                                           fields: Self.entryFields(fields[conflict.id]))
            }
        }
        for id in linkIDs where found[id] == nil {
            guard let held = index.entries[id],
                  let own = completion.proposals.first(where: { $0.basedOn == id }) else { continue }
            let object = try await writer.readObject(held.entry)
            func fields(_ data: Data) -> [String: Any] {
                ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
            }
            let (before, after) = (fields(object), fields(own.entry))
            let changed = LibraryProposal.changedFields(from: object, to: own.entry)
            found[id] = .init(name: held.name, proposedName: own.name, heldBy: held.source.module.hex,
                              version: held.version,
                              fields: changed.map { .init(field: $0, held: Self.fieldText($0, before[$0]),
                                                           offered: Self.fieldText($0, after[$0])) })
        }
        return found
    }

    static func entryFields(_ rows: [[String: String]]?) -> [TypeProposalBook.Entry.Field] {
        (rows ?? []).map { .init(field: $0["field"] ?? "", held: $0["held"] ?? "", offered: $0["offered"] ?? "") }
    }

    /// The decision an agreed proposal makes for the registry: every entry the
    /// publish would replace is in one of the module's agreed proposals, with
    /// the same fields as the voters read. Nil when there is nothing to
    /// replace, or when any is not covered: then the publish is refused as
    /// before.
    func agreedLibraryTake(_ module: SHA256Digest, raw: Data, offer: [LibraryProposal],
                           reviewed: Bool) async throws -> (reasons: [String: String], proposals: [String])? {
        guard let book = typeProposals else { return nil }
        let agreed = await book.agreed(module: module.hex).filter { !($0.entries ?? [:]).isEmpty }
        guard !agreed.isEmpty else { return nil }
        let now = try await libraryReplacements(module, raw: raw, offer: offer, reviewed: reviewed)
        guard !now.isEmpty else { return nil }
        var reasons: [String: String] = [:]
        var ids: Set<String> = []
        for (id, entry) in now {
            guard let proposal = agreed.first(where: { $0.entries?[id] != nil }),
                  proposal.entries?[id]?.fields == entry.fields else { return nil }
            reasons[id] = Self.takenReason(proposal)
            ids.insert(proposal.id)
        }
        return (reasons, ids.sorted())
    }

    /// The decision the author's own correction makes for the registry: every
    /// entry the publish would replace has this module as its source, and no
    /// other module of its size holds it. Nil when there is nothing to
    /// replace or another module wrote one of them; `blocking` names the other
    /// holders when they are what stops it.
    func originLibraryTake(_ module: SHA256Digest, raw: Data, offer: [LibraryProposal], reviewed: Bool)
        async throws -> (reasons: [String: String], names: [String], blocking: [String: [String]])? {
        let now = try await libraryReplacements(module, raw: raw, offer: offer, reviewed: reviewed)
        guard !now.isEmpty, now.values.allSatisfy({ $0.heldBy == module.hex }) else { return nil }
        let bits = moduleGroup(module) ?? "X64"
        let blocking = try await otherEntryHolders(Array(now.keys), module: module, bits: bits)
        guard blocking.isEmpty else { return ([:], [], blocking) }
        let names = now.values.map(\.name).sorted()
        let reason = "taken from the module that wrote it, no other \(bits) module holding it"
        return (Dictionary(uniqueKeysWithValues: now.keys.map { ($0, reason) }), names, [:])
    }

    /// The other modules of this size that hold any of the entries `ids`, by
    /// the entry's name: a published review with a link to it, a module one of
    /// its bodies came from, and — since what it holds cannot be seen without
    /// opening it — a project with writes the store has not got. Erring that
    /// way makes a proposal, never an unwarned replacement.
    func otherEntryHolders(_ ids: [String], module: SHA256Digest, bits: String) async throws -> [String: [String]] {
        let index = try await writer.readLibraryIndex()
        let holders = try await entryHolders(ids, in: index, module: module, bits: bits)
        return Dictionary(holders.map { (index.entries[$0.key]?.name ?? $0.key, $0.value) },
                          uniquingKeysWith: { Set($0 + $1).sorted() })
    }

    /// The same by the entry's id, for all of `ids` in one pass; none for one
    /// that no other module holds.
    func entryHolders(_ ids: [String], in index: LibraryIndex, module: SHA256Digest,
                      bits: String) async throws -> [String: [String]] {
        guard !ids.isEmpty else { return [:] }
        let wanted = Set(ids), until = Self.extractDeadline()
        var holders: [String: Set<String>] = [:]
        let manifests = try await analysesThatDecide(besides: module)
        let width = Dictionary(manifests.map { ($0.module.sha256, Self.archiveBits(language: $0.module.language ?? "")) },
                               uniquingKeysWith: { first, _ in first })
        let label = Dictionary(manifests.map { ($0.module.sha256, $0.module.name) }, uniquingKeysWith: { first, _ in first })
        // A body's module of unknown size is counted: it may be this size.
        for id in ids {
            for variant in index.entries[id]?.variants ?? [] where variant.module != module
                && (width[variant.module] ?? bits) == bits {
                holders[id, default: []].insert(label[variant.module] ?? variant.module.hex)
            }
        }
        for manifest in manifests where width[manifest.module.sha256] == bits {
            for id in try await moduleExtracts(manifest, until: until).analysis.entries.intersection(wanted) {
                holders[id, default: []].insert(manifest.module.name)
            }
        }
        for project in GhidraProject.all(in: configuration.projectsRoot) where project.module != module {
            guard let state = try? project.state(), Self.typeGroup(state) == bits,
                  await holdsUnpublishedWrites(project.module) else { continue }
            let shown = (label[project.module] ?? state.module.name) + " (unpublished writes)"
            for id in ids { holders[id, default: []].insert(shown) }
        }
        return holders.mapValues { $0.sorted() }
    }

    /// The reason an entry's history keeps for a replacement agents agreed.
    static func takenReason(_ proposal: TypeProposalBook.Proposal) -> String {
        let agreed = proposal.decided?.forced == true
            ? "decided by \(proposal.decided?.by ?? "an administrator")"
            : "agreed by " + proposal.agrees.joined(separator: " and ")
        return "\(proposal.reason) (proposal \(proposal.id) by \(proposal.author), \(agreed))"
    }

    /// A type as the module's program and the shared archive's copy beside
    /// the projects hold it, as C; empty where one holds none.
    /// `<library> <revision>` of the program's `name` when it is held at a
    /// library's older revision (§16.1 L6); nil for the current one.
    func heldRevision(_ module: SHA256Digest, name: String) async throws -> String? {
        beginCall(module)
        defer { endCall(module) }
        let record = try await owner(of: module)
        let data = try await Self.call(record.port, "GET", "/v1/type?" + FormQuery.encode(["name": name])).data
        let answer = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return (answer["program"] as? [String: Any])?["revision"] as? String
    }

    func typeDefinition(_ module: SHA256Digest, name: String) async throws -> (program: String, shared: String) {
        beginCall(module)
        defer { endCall(module) }
        let record = try await owner(of: module)
        let data = try await Self.call(record.port, "GET", "/v1/type?" + FormQuery.encode(["name": name])).data
        let answer = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return ((answer["program"] as? [String: Any])?["c"] as? String ?? "",
                (answer["shared"] as? [String: Any])?["c"] as? String ?? "")
    }

    /// The agreed proposals that cover every replacement this publish would
    /// make: each name in one of them, the module still defining it as
    /// proposed and the shared copy still the one the voters read. Nil when
    /// any is not covered; then the publish is refused as before.
    func agreedReplacement(_ module: SHA256Digest, replacements: [String]) async throws -> [String]? {
        guard let cover = try await agreedCoverage(module, replacements: replacements), cover.rest.isEmpty,
              !cover.proposals.isEmpty else { return nil }
        return cover.proposals
    }

    /// The agreed proposals that cover some of the replacements, and the
    /// names none of them lists (`rest`): those are decided otherwise — the
    /// author's own types, taken without a vote (issue df2e22df). Nil when a
    /// name a proposal lists is no longer as the voters read it. A comment
    /// is not what they voted on: comments are the last publish's (the
    /// 2026-11-06 rule), so one written since does not undo the agreement
    /// (issue 0e3e55f8).
    func agreedCoverage(_ module: SHA256Digest, replacements: [String]) async throws
        -> (proposals: [String], rest: [String])? {
        guard let book = typeProposals, !replacements.isEmpty else { return nil }
        let agreed = await book.agreed(module: module.hex)
        var ids: Set<String> = []
        var rest: [String] = []
        for name in replacements {
            // A structure's tag goes with its typedef: a proposal that lists
            // the typedef covers the tag its C is written over, and the
            // typedef is what is compared (issue 070f6c79).
            let twin = Self.typeTwin(name)
            let listed = agreed.first(where: { $0.names.contains(name) })
            let byTypedef = agreed.first(where: { $0.names.contains(twin)
                && Self.isTagOfTypedef(name, typedefC: $0.moduleC[twin]) })
            guard let proposal = listed ?? byTypedef else {
                rest.append(name)
                continue
            }
            ids.insert(proposal.id)
            if listed == nil, replacements.contains(twin) { continue }
            let compared = listed == nil ? twin : name
            let now = try await typeDefinition(module, name: compared)
            guard Self.sameLayout(now.program, proposal.moduleC[compared]),
                  Self.sameLayout(now.shared, proposal.sharedC[compared]) else { return nil }
        }
        return (ids.sorted(), rest)
    }

    /// What a module that uses a replaced definition reads on its ticket.
    static func appliedRemark(_ proposal: TypeProposalBook.Proposal, names: [String], version: Int?) -> String {
        let author = proposal.name ?? proposal.module
        let agreed = proposal.decided?.forced == true
            ? "decided by \(proposal.decided?.by ?? "an administrator")"
            : "agreed by " + proposal.agrees.joined(separator: " and ")
        var what: [String] = []
        if !names.isEmpty {
            what.append("the shared type \(names.joined(separator: ", ")), as the shared types' version "
                + (version.map(String.init) ?? "?"))
        }
        let entries = (proposal.entries ?? [:]).sorted { $0.key < $1.key }
        if !entries.isEmpty {
            what.append("the library registry entry " + entries.map { "\($0.value.name) (\($0.key))" }
                .joined(separator: ", "))
        }
        var text = "Replaced by \(author)'s definition: " + what.joined(separator: "; and ")
            + " (proposal \(proposal.id), \(agreed))."
        if !names.isEmpty {
            text += " This module's program still holds its own old copy, and its stored C was exported with it. "
                + "Before this module's next publish, take the new definition into the program: "
                + "`ghidra_type` with `name` and `take_shared: true`, for each of "
                + names.joined(separator: ", ") + ". Without it the publish reads the old copy as a replacement "
                + "of the shared type and is refused. Then republish (`ghidra_publish`) so the stored C reads the "
                + "new layout."
        }
        return text + " Read this module's uses again (`ghidra_type_definition`, `ghidra_type_uses`, "
            + "`library_registry`): a field, a name or a parameter may have changed."
    }

    /// The modules whose last published review document lists one of `names`
    /// (or its `_` tag) among the types the review added: what the program
    /// holds, printed or not. A module whose store holds no such document is
    /// not among them.
    /// With `named`, those whose analysis names one anywhere as well. A module
    /// that cannot be read is passed over and logged: this only tells people.
    func reviewTypeHolders(_ names: [String], named: Bool = false) async -> [(module: SHA256Digest, name: String, revision: Int?)] {
        let wanted = Set(names).union(names.map(Self.typeTwin))
        guard !wanted.isEmpty else { return [] }
        let stored = await writer.newestAnalysesAndUnreadable()
        for lost in stored.unreadable { configuration.log("\(lost.module.hex) is not told of a replaced type: \(lost.why)") }
        var holders: [(module: SHA256Digest, name: String, revision: Int?)] = []
        for manifest in stored.analyses.sorted(by: { $0.module.name < $1.module.name }) {
            // Each asked for itself: one that cannot be read does not hide what the other says.
            func said(_ object: SHA256Digest?, _ kind: AnalysisExtract.Kind, _ holds: (AnalysisExtract) -> Bool) async -> Bool {
                guard let object else { return false }
                do {
                    return holds(try await extract(object, kind, of: manifest, until: nil))
                } catch {
                    configuration.log("a module may not be told of a replaced type: \(error)")
                    return false
                }
            }
            var holds = await said(manifest.reading?.review, .review) { $0.types.contains { wanted.contains($0.name) } }
            if !holds, named { holds = await said(manifest.artifact.sha256, .analysis) { wanted.contains(where: $0.names) } }
            if holds { holders.append((manifest.module.sha256, manifest.module.name, manifest.reading?.rev)) }
        }
        return holders
    }

    /// The proposals a finished publish applied marked so, and told on its
    /// ticket every other module that wrote a replaced definition, whose last
    /// published analysis names a replaced type, whose last review holds one
    /// in its program, or whose links the registry moved to a replaced entry's
    /// new version.
    func noteProposalsApplied(_ ids: [String], module: SHA256Digest, revision: Int?, version: Int?,
                              relinked: [ContentStore.Relinked] = []) async {
        guard let book = typeProposals, !ids.isEmpty else { return }
        try? await book.markApplied(ids, revision: revision, version: version)
        var proposals: [TypeProposalBook.Proposal] = []
        for id in ids { if let proposal = await book.proposal(id) { proposals.append(proposal) } }
        guard let tickets else { return }
        Task.detached { [self] in
            let server = TicketBook.Caller(author: "byteripper-server", holder: "server")
            for proposal in proposals {
                let names = Self.untaggedNames(proposal.names)
                let text = Self.appliedRemark(proposal, names: names, version: version)
                for told in await appliedRecipients(proposal, module: module, relinked: relinked) {
                    var revision = told.revision, name = told.name
                    if revision == nil || name == nil, let state = try? await project(told.module).state() {
                        revision = revision ?? state.published?.rev
                        name = name ?? state.module.name
                    }
                    _ = try? await tickets.add(
                        TicketBook.NewRemark(severity: .misleading, text: text, revision: revision),
                        module: told.module.hex, name: name, reviewer: nil, by: server)
                }
            }
        }
    }

    /// A proposal's names without a tag whose typedef is listed beside it.
    static func untaggedNames(_ names: [String]) -> [String] {
        names.filter { !($0.hasPrefix("_") && names.contains(String($0.dropFirst()))) }
    }

    /// The modules an applied proposal is told to, each once, the publishing
    /// module never: the writers of the shared copies it replaced, the modules
    /// relinked to its entries, and every module that holds or names a
    /// replaced type. Only modules of the proposal's size: an Ia32 module's
    /// type of the same name is the Ia32 archive's, and the replacement left
    /// it as it was. A module whose size is not known here is told.
    func appliedRecipients(_ proposal: TypeProposalBook.Proposal, module: SHA256Digest,
                           relinked: [ContentStore.Relinked] = []) async -> [(module: SHA256Digest, revision: Int?, name: String?)] {
        let manifests = await writer.newestAnalysesAndUnreadable().analyses
        var width = Dictionary(manifests.map { ($0.module.sha256, Self.archiveBits(language: $0.module.language ?? "")) },
                               uniquingKeysWith: { first, _ in first })
        var told: Set<SHA256Digest> = [module]
        var recipients: [(module: SHA256Digest, revision: Int?, name: String?)] = []
        func tell(_ other: SHA256Digest, revision: Int?, name: String?) {
            if width[other] == nil, let state = try? project(other).state() {
                width[other] = Self.typeGroup(state)
            }
            guard (width[other] ?? proposal.bits) == proposal.bits, told.insert(other).inserted else { return }
            recipients.append((other, revision, name))
        }
        let names = Self.untaggedNames(proposal.names)
        // The modules that wrote the shared copies, whether or not
        // their code uses them: their definitions are the ones replaced.
        let writers = Set(proposal.origins.values).union((proposal.entries ?? [:]).values.compactMap(\.heldBy))
        for origin in writers.sorted() {
            if let other = SHA256Digest(hex: origin.lowercased()) { tell(other, revision: nil, name: nil) }
        }
        if !(proposal.entries ?? [:]).isEmpty {
            for row in relinked { tell(row.module, revision: nil, name: nil) }
        }
        // The modules whose program holds a replaced type, whether or
        // not their C prints it: their next publish reads the old copy
        // as a replacement. Only the review document lists a type the
        // C never names; the analysis lists those it prints.
        for holder in await reviewTypeHolders(names, named: true) {
            tell(holder.module, revision: holder.revision, name: holder.name)
        }
        return recipients
    }
}

extension GhidraHost {
    /// Two definitions in C as the owner prints them, the same but for their
    /// `//` comments: a field's comment after it, or a line of its own.
    nonisolated static func sameLayout(_ a: String?, _ b: String?) -> Bool {
        func bare(_ text: String?) -> [String]? {
            text?.components(separatedBy: "\n").compactMap { line -> String? in
                let code = line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line
                let trimmed = code.trimmingCharacters(in: .whitespaces)
                return trimmed.isEmpty ? nil : trimmed
            }
        }
        return bare(a) == bare(b)
    }
}
