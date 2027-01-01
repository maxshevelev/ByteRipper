import CodeAnalysis
import ECImage
import Foundation

/// The shared review-types archives in versions the store keeps. A publish
/// decides its types while it holds the store: its owner merges the review's
/// types into a copy of the current version, a type the archive holds
/// differently refuses the publish before anything is written, and a merge
/// that changed the copy is kept as the next version — a step of the journal.
/// The files beside the projects are a copy of the current version, for the
/// owners to read when they start.
extension GhidraHost {
    /// The names the files of a version have beside the projects and in the
    /// folder an owner merges into.
    static func archiveFileNames(bits: String) -> [String: String] {
        let archive = "review-types-\(bits).gdt"
        return ["archive.gdt": archive, "origin.json": archive + ".origin.json",
                "withdrawn.json": archive + ".withdrawn.json"]
    }

    /// The archive's group, from the program's language: `Nds32` for the
    /// NDS32 processor and `I8051` for the 8051 (EC modules), the pointer size
    /// for x86 — and for a manifest from before they named a language — and
    /// `none` for another processor, whose types are not shared. The owner
    /// names its file by the same rule (`typeGroup`).
    static func archiveBits(language: String) -> String {
        if language.uppercased().hasPrefix("NDS32:") { return "Nds32" }
        if language.hasPrefix("8051:") { return "I8051" }
        guard language.isEmpty || language.lowercased().hasPrefix("x86:") else { return "none" }
        return language.split(separator: ":").dropFirst(2).first == "64" ? "X64" : "Ia32"
    }

    /// Whether a type of this group that says anything else than the shared one
    /// stays its module's, and refuses nothing: an EC's types describe its board.
    static func boardTypes(bits: String) -> Bool { ["Nds32", "I8051"].contains(bits) }

    /// What a file kept for an archive with no type in it yet holds.
    static let noArchive = Data("{}".utf8)

    /// The archive of this size as the store keeps it; when the store keeps
    /// none yet and the projects folder holds one an earlier server merged
    /// into, that one becomes version 1. Nil when there is no archive at all.
    func currentTypeArchive(bits: String) async throws -> (version: TypeArchiveVersion, folder: URL)? {
        if let kept = try await writer.readTypeArchive(bits: bits) { return kept }
        let names = Self.archiveFileNames(bits: bits)
        let beside = configuration.projectsRoot
        guard FileManager.default.fileExists(atPath: beside.appendingPathComponent(names["archive.gdt"]!).path) else {
            return nil
        }
        var files: [String: SHA256Digest] = [:]
        for (stored, local) in names {
            let url = beside.appendingPathComponent(local)
            let data = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : Data("{}".utf8)
            files[stored] = try await writer.writeObject(data)
        }
        let first = TypeArchiveVersion(version: 1, files: files, at: Self.now(), by: nil, module: nil, rev: nil,
                                       reason: "the archive an earlier server kept beside its projects")
        _ = try await writer.writeTypeArchive(bits: bits, version: first)
        return try await writer.readTypeArchive(bits: bits)
    }

    /// A folder holding a copy of the current version under the names an
    /// owner reads, or an empty one when there is no archive yet.
    func archiveWorkingCopy(bits: String) async throws -> (folder: URL, current: TypeArchiveVersion?) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("review-types-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let current = try await currentTypeArchive(bits: bits)
        if let current {
            for (stored, local) in Self.archiveFileNames(bits: bits) {
                let file = current.folder.appendingPathComponent(stored)
                // A version a draft has just made is in no folder yet.
                let data = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file)
                    : try await writer.readObject(current.version.files[stored] ?? SHA256Digest(data: Data()))
                if stored == "archive.gdt", data == Self.noArchive { continue }
                try data.write(to: folder.appendingPathComponent(local))
            }
        }
        return (folder, current?.version)
    }

    /// The next version from what an owner left in `folder`, its files stored
    /// as objects; nil when the merge changed nothing.
    func nextTypeVersion(bits: String, folder: URL, after current: TypeArchiveVersion?, answer: TypesMerged,
                         by: String?, module: SHA256Digest, reason: String? = nil) async throws -> TypeArchiveVersion? {
        guard answer.changed else { return nil }
        let archive = folder.appendingPathComponent("review-types-\(bits).gdt")
        guard FileManager.default.fileExists(atPath: archive.path) else {
            throw GhidraHostError(.owner, "the owner merged the module's types into another archive than the \(bits) one; "
                                  + "nothing was written")
        }
        var files: [String: SHA256Digest] = [:]
        for (stored, local) in Self.archiveFileNames(bits: bits) {
            let url = folder.appendingPathComponent(local)
            let data = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : Data("{}".utf8)
            files[stored] = try await writer.writeObject(data)
        }
        if let current, current.files == files { return nil }
        return TypeArchiveVersion(version: (current?.version ?? 0) + 1, files: files, at: Self.now(), by: by,
                                  module: module, rev: nil, added: answer.added, amended: answer.amended,
                                  taken: answer.taken, withdrawn: answer.withdrawn, reason: reason)
    }

    /// The copy beside the projects made the current version again.
    func refreshArchiveCopy(bits: String) async throws {
        guard let current = try await writer.readTypeArchive(bits: bits) else { return }
        try FileManager.default.createDirectory(at: configuration.projectsRoot, withIntermediateDirectories: true)
        // The records first: a type seen before its record would be no board's.
        for (stored, local) in Self.archiveFileNames(bits: bits).sorted(by: { $0.key > $1.key }) {
            let source = current.folder.appendingPathComponent(stored)
            let target = configuration.projectsRoot.appendingPathComponent(local)
            let data = try Data(contentsOf: source)
            if (try? Data(contentsOf: target)) == data { continue }
            try data.write(to: target, options: .atomic)
        }
    }

    /// Every copy beside the projects brought to its current version: after a
    /// server stopped between keeping a version and copying it.
    func refreshArchiveCopies() async {
        for bits in ContentStore.typeArchiveBits { try? await refreshArchiveCopy(bits: bits) }
    }

    /// What an owner's `/v1/types/merge` answered.
    struct TypesMerged: Sendable {
        var changed: Bool
        var added: [String]
        var amended: [String]
        var taken: [String]
        var withdrawn: [String] = []
        var conflicts: [String]
        var origins: [String: String]
        /// Types new to the archive the review named no library for: not
        /// shared, and the publish is refused (TOOL_CONTRACTS §16.1 L1).
        var unlabelled: [String]
        /// New types with an EDK2 header's name and another layout, no
        /// revision said: not shared, and the publish is refused (§16.1 L1).
        var layout: [String]
        /// Types an agreed description no longer fits: none was written.
        var moved: [String]
        /// Types of another library this left made of a board's (§16.1 L7).
        var boardMembers: [BoardMember]

        init(_ data: Data) {
            let answer = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            changed = answer["changed"] as? Bool ?? false
            added = answer["added"] as? [String] ?? []
            amended = answer["amended"] as? [String] ?? []
            taken = answer["taken"] as? [String] ?? []
            conflicts = answer["conflicts"] as? [String] ?? []
            origins = answer["origins"] as? [String: String] ?? [:]
            unlabelled = answer["unlabelled"] as? [String] ?? []
            layout = answer["layout"] as? [String] ?? []
            moved = answer["moved"] as? [String] ?? []
            boardMembers = BoardMember.read(answer)
        }

        /// The conflicts that are a type the archive holds differently: a
        /// withdrawn name stays in its program, as it did before versions, and
        /// so does one kept out by another board's name (§16.1 L7).
        var replacements: [String] { conflicts.filter { !GhidraHost.staysInModule(origins[$0]) } }
    }

    /// Whether a type's `type_conflict_origins` says that it stays the module's
    /// whatever it says: `withdrawn <name>`, `other_board <board> <name>`.
    nonisolated static func staysInModule(_ origin: String?) -> Bool {
        ["withdrawn ", "other_board "].contains { origin?.hasPrefix($0) == true }
    }

    /// A type whose library is no board's, made of a type that is a board's.
    struct BoardMember: Decodable, Equatable, Sendable {
        var name, library, member: String
        var memberLibrary: String

        private enum CodingKeys: String, CodingKey { case name, library, member, memberLibrary = "member_library" }

        static func read(_ answer: [String: Any]) -> [BoardMember] {
            guard let rows = answer["board_members"], let data = try? JSONSerialization.data(withJSONObject: rows) else { return [] }
            return (try? JSONDecoder().decode([BoardMember].self, from: data)) ?? []
        }

        var text: String {
            "\(name) (\(library)) is made of \(member), which is \(memberLibrary)'s: a module of another board will not be able to "
                + "take it. Give it a type of the chip or a plain number in that place, or correct the library of one of the two "
                + "(`ghidra_type_library`)"
        }
    }

    /// Tells a running owner the boards its module is of, as the catalogue
    /// knows them now (§16.1 L7); nothing when it was told the same. A
    /// catalogue that cannot be read is not "no board", nor what it said last:
    /// the owner is told so and refuses what depends on it.
    func tellBoards(_ module: SHA256Digest, _ record: OwnerRecord) async {
        do {
            var boards: Set<String>?
            do { boards = try catalogBook().boards(of: module) } catch {
                configuration.log("the boards of \(module.hex.prefix(8)) cannot be read: \(error)")
            }
            if let boards, let told = boardsTold[module], told.owner == record, told.boards == boards { return }
            boardsTold[module] = nil
            _ = try await Self.call(record.port, "POST", "/v1/boards", body: try JSONSerialization.data(
                withJSONObject: ["boards": boards.map { $0.sorted() as Any } ?? NSNull()]))
            boardsTold[module] = boards.map { (record, $0) }
        } catch {
            configuration.log("the boards of \(module.hex.prefix(8)) were not told to its owner: \(error)")
        }
    }

    /// What a publish does to the shared types.
    struct TypesDecision: Sendable {
        var merged: TypesMerged
        var bits: String
        /// The next version; nil when the merge changed nothing, or is refused.
        var version: TypeArchiveVersion?
        var proposals: [String] = []
        var takenAsOrigin: [String] = []
        var refusal: String?
        /// Agreed proposals left out, and why.
        var warnings: [String] = []
        var boardMembers: [BoardMember] = []
    }

    /// The owner's merge of the review's types; in a dry run, over the program
    /// as the publish's steps before it would leave it (M6). Each merge makes
    /// them again, so a dry run with a large refresh is slow.
    func mergeCall(_ module: SHA256Digest, _ path: String, body: [String: Any]) async throws -> Data {
        var body = body
        if let first = Self.rehearsal?.steps, !first.isEmpty { body["first"] = first.map(\.json) }
        return try await typesCall(module, path, body: try JSONSerialization.data(withJSONObject: body))
    }

    /// The publish's types decided while it holds the store: merged into a
    /// copy of the current version, refused when one would replace a type the
    /// archive holds, and the next version when the copy changed.
    func decideTypes(_ module: SHA256Digest, language: String, by: String?, except: Set<String> = []) async throws -> TypesDecision {
        let bits = Self.archiveBits(language: language)
        guard ContentStore.typeArchiveBits.contains(bits) else {
            return TypesDecision(merged: TypesMerged(Data("{}".utf8)), bits: bits)
        }
        if Self.boardTypes(bits: bits) { return try await decideBoardTypes(module, bits: bits, by: by, except: except) }
        var (folder, current) = try await archiveWorkingCopy(bits: bits)
        defer { try? FileManager.default.removeItem(at: folder) }
        let moved = try await movedProposals(module, folder: folder, except: except)
        let left = except.union(moved.ids)
        var merged = TypesMerged(try await mergeCall(module, "/v1/types/merge", body: ["archive": folder.path]))
        if !merged.unlabelled.isEmpty {
            return TypesDecision(merged: merged, bits: bits, refusal: Self.libraryRefusal(merged.unlabelled, bits: bits))
        }
        if !merged.layout.isEmpty {
            return TypesDecision(merged: merged, bits: bits, refusal: Self.layoutRefusal(merged.layout, bits: bits))
        }
        var proposals: [String] = []
        var takenAsOrigin: [String] = []
        var blocking: [String: [String]] = [:]
        let replacements = merged.replacements
        if !replacements.isEmpty,
           let cover = try await agreedCoverage(module, replacements: replacements, except: left), !cover.proposals.isEmpty {
            // What no proposal lists may be the author's own types: taken
            // with the agreed ones, as they would be alone (issue df2e22df).
            var rest = cover.rest.isEmpty
            if !rest, moved.names.isDisjoint(with: cover.rest.map(Self.bareName)),
               Self.ownTypes(cover.rest, origins: merged.origins, module: module) {
                blocking = try await writersWayBlocking(cover.rest, module: module, bits: bits)
                rest = blocking.isEmpty
            }
            if rest {
                // What the agents agreed is taken, on a fresh copy of the
                // version the refused merge read.
                try? FileManager.default.removeItem(at: folder)
                (folder, current) = try await archiveWorkingCopy(bits: bits)
                merged = TypesMerged(try await mergeCall(module, "/v1/types/merge?take_type_conflicts=1",
                                                         body: ["archive": folder.path]))
                proposals = cover.proposals
                takenAsOrigin = cover.rest
            }
        }
        // The author corrects its own type: one this module wrote and no other
        // module of this size holds is taken without a vote. A vote is for a
        // change that could reach another module.
        if !merged.replacements.isEmpty, proposals.isEmpty,
           moved.names.isDisjoint(with: merged.replacements.map(Self.bareName)),
           Self.ownTypes(merged.replacements, origins: merged.origins, module: module) {
            let replacements = merged.replacements
            blocking = try await writersWayBlocking(replacements, module: module, bits: bits)
            if blocking.isEmpty {
                try? FileManager.default.removeItem(at: folder)
                (folder, current) = try await archiveWorkingCopy(bits: bits)
                merged = TypesMerged(try await mergeCall(module, "/v1/types/merge?take_type_conflicts=1",
                                                         body: ["archive": folder.path]))
                takenAsOrigin = replacements
            }
        }
        if !merged.replacements.isEmpty {
            let names = Dictionary((try? await writer.newestAnalyses())?.map { ($0.module.sha256.hex, $0.module.name) } ?? [],
                                   uniquingKeysWith: { first, _ in first })
            return TypesDecision(merged: merged, bits: bits, refusal: Self.typeRefusal(
                merged.replacements, origins: merged.origins, names: names, version: current?.version, bits: bits)
                + Self.holdersNote(blocking) + moved.warnings.map { "; " + $0 }.joined(), warnings: moved.warnings)
        }
        // An amendment — a comment, a member, a name — is no replacement: what
        // was agreed is applied when the copy holds it, however it got there.
        proposals = try await proposalsIn(module, folder: folder, covered: proposals, except: left, described: false).applied
        try await mergeDescriptions(module, folder: folder, merged: &merged, proposals: &proposals, except: left)
        let result = try await proposalsIn(module, folder: folder, covered: proposals, except: left)
        proposals = result.applied
        let version = try await nextTypeVersion(
            bits: bits, folder: folder, after: current, answer: merged, by: by, module: module,
            reason: takenAsOrigin.isEmpty ? nil
                : "taken from the module that wrote them, no other \(bits) module holding them: "
                    + takenAsOrigin.joined(separator: ", "))
        return TypesDecision(merged: merged, bits: bits, version: version, proposals: proposals, takenAsOrigin: takenAsOrigin,
                             warnings: moved.warnings + result.waiting, boardMembers: merged.boardMembers)
    }

    /// An EC module's types decided: nothing refuses, what differs stays the
    /// module's. Taken are, each for itself, a type this module wrote and no
    /// other module of the group holds, and one an agreed proposal names.
    private func decideBoardTypes(_ module: SHA256Digest, bits: String, by: String?, except: Set<String>) async throws -> TypesDecision {
        var (folder, current) = try await archiveWorkingCopy(bits: bits)
        defer { try? FileManager.default.removeItem(at: folder) }
        let moved = try await movedProposals(module, folder: folder, except: except)
        let left = except.union(moved.ids)
        var merged = TypesMerged(try await mergeCall(module, "/v1/types/merge", body: ["archive": folder.path]))
        if !merged.unlabelled.isEmpty {
            return TypesDecision(merged: merged, bits: bits, refusal: Self.libraryRefusal(merged.unlabelled, bits: bits))
        }
        if !merged.layout.isEmpty {
            return TypesDecision(merged: merged, bits: bits, refusal: Self.layoutRefusal(merged.layout, bits: bits))
        }
        let differing = merged.replacements
        let own = differing.filter { !moved.names.contains(Self.bareName($0)) && Self.ownTypes([$0], origins: merged.origins, module: module) }
        let held = own.isEmpty ? [:] : try await writersWayBlocking(own, module: module, bits: bits)
        let heldNames = Set(held.keys.map(Self.bareName))
        var take = Set(own.filter { !heldNames.contains(Self.bareName($0)) })
        var warnings = moved.warnings
        var proposals: [String] = []
        var agreedTypes: Set<String> = []
        if let cover = try await agreedCoverage(module, replacements: differing, except: left), !cover.proposals.isEmpty {
            proposals = cover.proposals
            agreedTypes = Set(differing).subtracting(cover.rest)
            take.formUnion(agreedTypes)
        }
        while !take.isEmpty {
            try? FileManager.default.removeItem(at: folder)
            (folder, current) = try await archiveWorkingCopy(bits: bits)
            merged = TypesMerged(try await mergeCall(module, "/v1/types/merge", body: [
                "archive": folder.path, "take": take.sorted(), "keep": agreedTypes.intersection(take).sorted()]))
            // A type made of one that stays the module's own is not taken: its
            // proposal then goes out whole (§16.1 L2), which may hold back
            // another, so the rest is merged again on a fresh copy.
            let agreed = await typeProposals?.agreed(module: module.hex).filter { proposals.contains($0.id) } ?? []
            let out = Self.heldBack(agreed, replacements: merged.replacements)
            if out.isEmpty { break }
            for (proposal, names) in out {
                proposals.removeAll { $0 == proposal.id }
                let gone = Set(Self.changedNames(proposal).map(Self.bareName))
                take = take.filter { !gone.contains(Self.bareName($0)) }
                warnings.append("proposal \(proposal.id) was not applied: \(names.joined(separator: ", ")) is made of a type "
                    + "this module holds otherwise than the shared types, and a proposal is applied whole; take that type "
                    + "with `ghidra_type` and `take_shared`, or propose it too")
            }
            if take.isEmpty {
                try? FileManager.default.removeItem(at: folder)
                (folder, current) = try await archiveWorkingCopy(bits: bits)
                merged = TypesMerged(try await mergeCall(module, "/v1/types/merge", body: ["archive": folder.path]))
            }
        }
        let origin = merged.taken.filter { own.contains($0) }
        // An amendment — a comment, a member, a name — is no replacement: what
        // was agreed is applied when the copy holds it, however it got there.
        proposals = try await proposalsIn(module, folder: folder, covered: proposals, except: left, described: false).applied
        try await mergeDescriptions(module, folder: folder, merged: &merged, proposals: &proposals, except: left)
        let result = try await proposalsIn(module, folder: folder, covered: proposals, except: left)
        proposals = result.applied
        let version = try await nextTypeVersion(
            bits: bits, folder: folder, after: current, answer: merged, by: by, module: module,
            reason: origin.isEmpty ? nil
                : "taken from the module that wrote them, no other \(bits) module holding them: "
                    + origin.joined(separator: ", "))
        return TypesDecision(merged: merged, bits: bits, version: version, proposals: proposals, takenAsOrigin: origin,
                             warnings: warnings + result.waiting.filter { Self.isNew($0, after: warnings) }, boardMembers: merged.boardMembers)
    }

    /// Whether none of `told` is about the proposal `warning` begins with.
    nonisolated static func isNew(_ warning: String, after told: [String]) -> Bool {
        let words = warning.split(separator: " ", maxSplits: 2)
        guard words.count > 1, words[0] == "proposal" else { return true }
        return !told.contains { $0.contains(words[1]) }
    }

    /// Whether every replaced type was written into the shared archive by
    /// `module` itself. A structure's tag (`_PROBE`) is its typedef's type:
    /// the archive records the writer of one of the two.
    static func ownTypes(_ names: [String], origins: [String: String], module: SHA256Digest) -> Bool {
        func origin(_ name: String) -> SHA256Digest? {
            let twin = name.hasPrefix("_") ? String(name.dropFirst()) : "_" + name
            return SHA256Digest(hex: origins[name] ?? origins[twin] ?? "")
        }
        return !names.isEmpty && names.allSatisfy { origin($0) == module }
    }


    /// What keeps the writer's way closed for `names` (§16.1 L2): the other
    /// holders, each type compared with the archive's text the module's owner
    /// reads now.
    func writersWayBlocking(_ names: [String], module: SHA256Digest, bits: String,
                            since began: Date = Date()) async throws -> [String: [String]] {
        try await writersWayOtherHolders(names, archive: await archiveTexts(names, module: module, bits: bits),
                                         module: module, bits: bits, since: began)
    }

    /// Every text each of `names` has had in the archive of width `bits`: the
    /// current version's, as `module`'s owner reads it, and each earlier
    /// version's that added, amended or replaced it, or the first one, which
    /// came whole from before versions (§16.1 L2: a copy the same as any
    /// version of the archive's holds the type). A structure and its typedef
    /// are one type with two texts: a name has both. Read through `module`'s
    /// owner, one call per version that touched a name.
    func archiveTexts(_ asked: [String], module: SHA256Digest, bits: String) async -> [String: [String]] {
        func twin(_ name: String) -> String { name.hasPrefix("_") ? String(name.dropFirst()) : "_" + name }
        let texts = await archiveTextsByName(Set(asked).union(asked.map(twin)).sorted(), module: module, bits: bits)
        return Self.withTwins(texts, of: asked)
    }

    /// Each name's texts with those of its tag or typedef.
    nonisolated static func withTwins(_ texts: [String: [String]], of names: [String]) -> [String: [String]] {
        var both: [String: [String]] = [:]
        for name in names {
            let twin = name.hasPrefix("_") ? String(name.dropFirst()) : "_" + name
            var held = texts[name] ?? []
            for text in texts[twin] ?? [] where !held.contains(text) { held.append(text) }
            if !held.isEmpty { both[name] = held }
        }
        return both
    }

    private func archiveTextsByName(_ names: [String], module: SHA256Digest, bits: String) async -> [String: [String]] {
        func twin(_ name: String) -> String { name.hasPrefix("_") ? String(name.dropFirst()) : "_" + name }
        var texts: [String: [String]] = [:]
        for name in names {
            if let current = (try? await typeDefinition(module, name: name))?.shared, !current.isEmpty {
                texts[name, default: []].append(current)
            }
        }
        guard let index = try? store.typeArchive(bits: bits), index.versions.count > 1,
              let record = try? await owner(of: module) else { return texts }
        // Counted from here with no step between: each version is a call of its own.
        beginCall(module)
        defer { endCall(module) }
        let wanted = Set(names).union(names.map(twin))
        // A version from no module's publish — the first, or one the host made —
        // is read for the names it touched and those no earlier version gave a text yet.
        var seen: Set<String> = []
        for version in index.versions.dropLast() {
            let touched = Set(version.added + version.amended + version.taken).intersection(wanted)
            let asked = names.filter { touched.contains($0) || touched.contains(twin($0))
                || (version.module == nil && !seen.contains($0)) }
            guard !asked.isEmpty, let gdt = version.files["archive.gdt"] else { continue }
            // Versions never change: a text read once is kept, by the archive's SHA-256.
            var known: [String: String] = [:]
            var missing: [String] = []
            for name in asked {
                if let memo = Self.versionTexts.get(gdt, name) { if let text = memo { known[name] = text } } else { missing.append(name) }
            }
            if missing.isEmpty {
                for (name, text) in known where !(texts[name]?.contains(text) ?? false) { texts[name, default: []].append(text) }
                seen.formUnion(known.keys)
                continue
            }
            guard let data = try? await writer.readObject(gdt), data != Self.noArchive else { continue }
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("review-types-texts-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
                  (try? data.write(to: folder.appendingPathComponent("review-types-\(bits).gdt"))) != nil else { continue }
            let query = "/v1/types/texts?" + FormQuery.encode(["archive": folder.path, "names": missing.joined(separator: ",")])
            guard let answer = try? await Self.call(record.port, "GET", query, timeout: 120).data,
                  let object = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any],
                  let found = object["texts"] as? [String: String] else { continue }
            for name in missing { Self.versionTexts.put(gdt, name, found[name]) }
            known.merge(found) { first, _ in first }
            for (name, text) in known where !(texts[name]?.contains(text) ?? false) { texts[name, default: []].append(text) }
            seen.formUnion(known.keys)
        }
        return texts
    }

    /// The texts earlier archive versions gave, by the version's archive and
    /// name; nil inside for a name that version lacks.
    static let versionTexts = VersionTexts()

    final class VersionTexts: @unchecked Sendable {
        private let lock = NSLock()
        private var texts: [String: String?] = [:]
        func get(_ archive: SHA256Digest, _ name: String) -> String?? {
            lock.lock(); defer { lock.unlock() }
            return texts[archive.hex + " " + name]
        }
        func put(_ archive: SHA256Digest, _ name: String, _ text: String?) {
            lock.lock(); defer { lock.unlock() }
            if texts.count > 20_000 { texts.removeAll() }
            texts[archive.hex + " " + name] = .some(text)
        }
    }

    /// The other modules of width `bits` that hold each of `names` for the
    /// writer's way (§16.1 L2): published ones by `writersWayHolders`, a
    /// running owner whose program holds it as the archive's or keeps the
    /// archive's text, and a project not running with writes the store has not
    /// got — what it holds cannot be seen without opening it, and erring that
    /// way keeps the way closed, never opens it wrongly.
    func writersWayOtherHolders(_ names: [String], archive: [String: [String]], module: SHA256Digest,
                                bits: String, since began: Date = Date()) async throws -> [String: [String]] {
        var holders: [String: Set<String>] = [:]
        let manifests = try await analysesThatDecide(besides: module)
        let width = Dictionary(manifests.map { ($0.module.sha256, Self.archiveBits(language: $0.module.language ?? "")) },
                               uniquingKeysWith: { first, _ in first })
        let label = Dictionary(manifests.map { ($0.module.sha256, $0.module.name) }, uniquingKeysWith: { first, _ in first })
        let others = manifests.filter { width[$0.module.sha256] == bits }
        for (name, modules) in try await writersWayHolders(names, archive: archive, in: others,
                                                           until: Self.extractDeadline(since: began)) {
            holders[name, default: []].formUnion(modules)
        }
        func squeezed(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        for project in GhidraProject.all(in: configuration.projectsRoot) where project.module != module {
            guard let state = try? project.state(), Self.typeGroup(state) == bits else { continue }
            let shown = label[project.module] ?? state.module.name
            beginCall(project.module)
            defer { endCall(project.module, used: false) }
            if let record = await runningOwner(project) {
                for (index, name) in names.enumerated() {
                    let query = "/v1/type?name=" + (name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name)
                    // One that gives no answer may hold it and the rest: it is asked no more.
                    guard let data = try? await Self.call(record.port, "GET", query, timeout: 30).data,
                          let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                        for name in names[index...] { holders[name, default: []].insert(shown + " (could not be asked)") }
                        break
                    }
                    guard let program = answer["program"] as? [String: Any] else { continue }
                    let own = program["c"] as? String ?? ""
                    if answer["held"] as? Bool == true || (archive[name] ?? []).contains(where: { squeezed($0) == squeezed(own) }) {
                        holders[name, default: []].insert(shown)
                    }
                }
            } else if await holdsUnpublishedWrites(project.module) {
                for name in names { holders[name, default: []].insert(shown + " (unpublished writes)") }
            }
        }
        return holders.mapValues { $0.sorted() }
    }

    /// TOOL_CONTRACTS §16.1 L2: the modules of `manifests` that hold each of
    /// `names` for the writer's way — the review lists it as held, the
    /// analysis carries it as the archive's, or the review keeps an own copy
    /// whose C is one the archive has held (`archive`, every version's texts
    /// by name). An own type that differs from all of them — an EC board's —
    /// is no holder.
    nonisolated func writersWayHolders(_ names: [String], archive: [String: [String]], in manifests: [AnalysisManifest],
                                       until: Date? = nil) async throws -> [String: Set<String>] {
        func bare(_ name: String) -> String { name.hasPrefix("_") ? String(name.dropFirst()) : name }
        let texts = archive.mapValues { Set($0.map(AnalysisExtract.textDigest)) }
        var wanted: [String: String] = [:]  // bare name -> the name asked
        for name in names { wanted[bare(name)] = name }
        var holders: [String: Set<String>] = [:]
        for manifest in manifests {
            let module = try await moduleExtracts(manifest, until: until)
            var found = Set((module.review?.held ?? []).compactMap { wanted[bare($0)] })
            for type in module.review?.types ?? [] {
                guard let asked = wanted[bare(type.name)], let text = type.text else { continue }
                if (texts[asked] ?? texts[type.name])?.contains(text) == true { found.insert(asked) }
            }
            found.formUnion(module.analysis.types.filter(\.shared).compactMap { wanted[bare($0.name)] })
            for name in found { holders[name, default: []].insert(manifest.module.name) }
        }
        return holders
    }

    /// What a refusal adds when the module wrote the types itself: who else
    /// holds them, and so why a vote is needed.
    static func holdersNote(_ holders: [String: [String]]) -> String {
        guard !holders.isEmpty else { return "" }
        let listed = holders.keys.sorted().map { "\($0): \(holders[$0]!.joined(separator: ", "))" }
        return " This module wrote them, but other modules hold them, so a change needs a vote — "
            + listed.joined(separator: "; ") + "."
    }

    static func typeRefusal(_ names: [String], origins: [String: String], names modules: [String: String],
                            version: Int?, bits: String) -> String {
        let listed = names.map { name -> String in
            let origin = origins[name] ?? ""
            guard let digest = SHA256Digest(hex: origin) else { return name }
            // The name and the start of the digest: two modules of one name —
            // the same driver from two boards — are told apart.
            let writer = modules[digest.hex].map { "\($0) \(digest.hex.prefix(8))" } ?? origin
            return "\(name) (written by \(writer))"
        }
        return "the shared \(bits) types" + (version.map { " (version \($0))" } ?? "")
            + " hold these differently, and this publish would replace them: " + listed.joined(separator: ", ")
            + ". Nothing was written. Make the module's type the shared one (`ghidra_type_definition` shows both), "
            + "or, when the shared one is wrong, propose this module's definitions with the evidence "
            + "(`ghidra_type_propose`): two other agents agreeing and none objecting, this module's next publish "
            + "replaces them. The person may also decide it in the server's console."
    }

    /// A publish whose new types have no library (TOOL_CONTRACTS §16.1 L1).
    static func libraryRefusal(_ names: [String], bits: String) -> String {
        "type_library: these types would enter the shared \(bits) types with no library: "
            + untaggedNames(names).joined(separator: ", ")
            + ". Nothing was written. Name each one's library with `ghidra_type` — `name` and `library`, or `library` "
            + "beside the `c` that defines it: the specification or reference code (edk2, amd, intel), the firmware "
            + "vendor (insyde, ami, phoenix), the laptop maker, the ODM, the chip vendor, or board:<board> for what only "
            + "one board's images share. Name only what you know; then publish again."
    }

    /// `type_layout` (§16.1 L1): EDK2's names with another layout, never shared as EDK2's.
    static func layoutRefusal(_ names: [String], bits: String) -> String {
        "type_layout: these types have the name of an EDK2 header's structure and another layout, so they would "
            + "enter the shared \(bits) types as EDK2's when they are not: "
            + untaggedNames(names).joined(separator: ", ")
            + ". Nothing was written. Compare each with `ghidra_type_definition` (`edk2`). An older EDK2 revision's "
            + "layout is defined with `library` and `revision` — the first edk2-stable tag whose source has it; a "
            + "structure of this module's own gets a name of its own. Then publish again."
    }

    /// A type taken out of the shared archive, as a version of its own.
    func withdrawSharedType(_ module: SHA256Digest, body: Data, holder: String) async throws -> Data {
        let state = try project(module).state()
        let language = try await ownerLanguage(module) ?? (state.module.kind == "EC"
            ? (Self.ecFamily(state)?.language ?? ECChipFamily.iteNDS32.language)
            : Self.typedIa32(state) ? "x86:LE:32:default" : "x86:LE:64:default")
        let bits = Self.archiveBits(language: language)
        let (folder, current) = try await archiveWorkingCopy(bits: bits)
        defer { try? FileManager.default.removeItem(at: folder) }
        var request = (try JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        request["archive"] = folder.path
        let answer = try await typesCall(module, "/v1/type", body: try JSONSerialization.data(withJSONObject: request),
                                         holder: holder)
        lossAnswered(module)
        let said = (try? JSONSerialization.jsonObject(with: answer) as? [String: Any]) ?? [:]
        var merged = TypesMerged(Data("{}".utf8))
        merged.changed = true
        merged.withdrawn = said["withdrawn"] as? [String] ?? []
        if let version = try await nextTypeVersion(bits: bits, folder: folder, after: current, answer: merged,
                                                   by: callerHolder, module: module,
                                                   reason: said["reason"] as? String) {
            do {
                _ = try await writer.writeTypeArchive(bits: bits, version: version)
            } catch CodeAnalysisError.analysisMismatch(let why) {
                throw GhidraHostError(.refused, "a publish changed the shared types while this was worked out, and "
                                      + "they are as it left them (\(why)). Send the same call again", status: 503)
            }
            try await refreshArchiveCopy(bits: bits)
        }
        return answer
    }

    /// The program's language as its owner says.
    func ownerLanguage(_ module: SHA256Digest) async throws -> String? {
        beginCall(module)
        defer { endCall(module) }
        let record = try await owner(of: module)
        return try? await Self.ask(record.port, OwnerCalls.hello, timeout: 10).language
    }
}
