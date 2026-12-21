import CodeAnalysis
import ECImage
import Foundation

/// EFIAPI is `__cdecl` on IA32, and the EDK2 archives before revision 3 gave
/// their function types no convention, which a 32-bit program of the windows
/// spec reads as `__stdcall`: every indirect call through a PEI service or a
/// PPI member then took its arguments off the stack, and the caller's stack
/// locals moved after it (issue 4a9a4484). Revision 3's archives carry the
/// convention. A 32-bit project made with an earlier one goes on with the
/// current archive, and the shared 32-bit review types get it in a version of
/// their own, so the program, the shared types and EDK2 agree.
extension GhidraHost {
    /// The revision a recipe's `types` names: `edk2-stable202608-r2` is 2, the
    /// tag alone is 1; nil for another tag.
    static func typesRevision(_ types: String) -> Int? {
        if types == UEFITypes.edk2Tag { return 1 }
        let prefix = UEFITypes.edk2Tag + "-r"
        guard types.hasPrefix(prefix) else { return nil }
        return Int(types.dropFirst(prefix.count))
    }

    /// Whether the project's program is 32-bit, as the archive it was typed
    /// with says, or the image's machine, or — a project that recorded
    /// neither — its phase. The phase alone is a guess: an X64 PEIM exists.
    static func typedIa32(_ state: ProjectState) -> Bool {
        if state.module.kind == "EC" { return false }
        if let archive = state.archive {
            let name = URL(fileURLWithPath: archive).lastPathComponent
            if name.hasPrefix("uefi_Ia32-") { return true }
            if name.hasPrefix("uefi_X64-") { return false }
        }
        if let bits = state.module.bits { return bits == 32 }
        return state.module.kind == "TE" || state.module.phase == "pei"
    }

    /// The group a project's types and registry entries belong to: `Nds32`
    /// for an NDS32 EC module and `I8051` for an 8051 one, which never mix
    /// with each other or with an x86 one, else `Ia32` or `X64` as
    /// `typedIa32` says. The shared archive of a group is
    /// `review-types-<group>.gdt`.
    static func typeGroup(_ state: ProjectState) -> String {
        if state.module.kind == "EC" { return ecFamily(state)?.architecture == .i8051 ? "I8051" : "Nds32" }
        return typedIa32(state) ? "Ia32" : "X64"
    }

    /// Every type archive modules are opened with, and whether it is here:
    /// EDK2's two, and the shared one of each group, of which `store` names
    /// those the store keeps.
    public static func typeArchives(store: [String]) -> [(name: String, present: Bool, absence: String)] {
        UEFITypes.present().map { ("EDK2 " + $0.name, $0.present, "missing, built when a module is opened") }
            + ContentStore.typeArchiveBits.map {
                ("Shared \($0)", store.contains($0), "no review has shared a type yet")
            }
    }

    /// The EDK2 archive an owner opens the project with, and the state it
    /// opens with; the shared archive's copy is brought to the store's version
    /// on the way. A program the UEFI pass typed is never opened without one:
    /// its globals' types, the links to library functions and a signature's
    /// EDK2 names are all read from it, and their absence would pass for a
    /// fact about the module (links taken off on a server moved without its
    /// cache, 2026-12-16). One that is not here is built; when it cannot be,
    /// the open fails and says why.
    ///
    /// A project typed with an earlier revision goes on with the current
    /// archive in place of its own: the owner gives the program's function
    /// types the convention (revision 3, 32-bit) and its EDK2 enums their
    /// members' values (revision 4, issue 33a286ab) at open. Nil for a
    /// program no EDK2 types were given to.
    func openingArchive(_ project: GhidraProject, _ state: ProjectState) async throws -> (state: ProjectState, archive: URL?) {
        // The shared types of its group, where the store has any: their copy
        // beside the projects is the second archive the facts are read from.
        try await refreshArchiveCopy(bits: Self.typeGroup(state))
        guard let types = state.madeWith.types else { return (state, nil) }
        let earlier = (Self.typesRevision(types) ?? .max) < UEFITypes.typesRevision
        if !earlier, let here = Self.typeArchive(for: state) { return (state, here) }
        guard earlier || types == UEFITypes.types else {
            throw GhidraHostError(.install, "the module was typed with the EDK2 archive \(types), which is not here, and "
                                  + "this build makes \(UEFITypes.types): it is not opened without its types")
        }
        let archive = try await UEFITypes.ensure(install: try ghidra(), sources: configuration.sources)
            .archive(bits32: Self.typedIa32(state))
        var current = state
        current.madeWith.types = UEFITypes.types
        current.archive = archive.path
        try project.write(current)
        return (current, archive)
    }

    /// The shared review types of the module's size given the values EDK2's
    /// archive gives its enums' members (issue 33a286ab — an alias numbered
    /// as the member before it plus one) and its `BOOLEAN` and `INT8`
    /// (revision 5), once in this process, through the module's
    /// owner: a version of their own when anything changed.
    /// Under the publishes' hold. A failure is left for the next owner.
    func migrateSharedEDK2Enums(_ module: SHA256Digest) async {
        // EDK2's enums are an x86 module's: an EC module's group has none.
        guard writer.keepsTypeArchives, let language = try? await ownerLanguage(module) else { return }
        let bits = Self.archiveBits(language: language)
        guard ["Ia32", "X64"].contains(bits), !sharedEDK2EnumsDone.contains(bits) else { return }
        do {
            let (folder, current) = try await archiveWorkingCopy(bits: bits)
            defer { try? FileManager.default.removeItem(at: folder) }
            guard current != nil else {
                sharedEDK2EnumsDone.insert(bits)
                return
            }
            let answer = try JSONSerialization.jsonObject(with: try await typesCall(
                module, "/v1/types/edk2enums", body: try JSONSerialization.data(withJSONObject: ["archive": folder.path])))
                as? [String: Any] ?? [:]
            let changed = answer["changed"] as? Int ?? 0
            let scalars = answer["scalars"] as? Int ?? 0
            if changed > 0 {
                var reasons: [String] = []
                if changed > scalars {
                    reasons.append("EDK2 enum members initialised with another member's name take its value: "
                        + "\(changed - scalars) members (issue 33a286ab)")
                }
                if scalars > 0 {
                    reasons.append("BOOLEAN is the enum FALSE/TRUE and INT8 a signed byte, "
                        + "as EDK2 types revision 5 has them: \(scalars) types")
                }
                let merged = TypesMerged(Data(#"{"changed": true}"#.utf8))
                if let version = try await nextTypeVersion(
                    bits: bits, folder: folder, after: current, answer: merged, by: "server", module: module,
                    reason: reasons.joined(separator: "; ")) {
                    _ = try await writer.writeTypeArchive(bits: bits, version: version)
                    try? await refreshArchiveCopy(bits: bits)
                }
            }
            sharedEDK2EnumsDone.insert(bits)
        } catch {
            // The next owner of this size tries again.
        }
    }

    /// The types an EC module's publishes once put into this x86 archive — the
    /// owner named one file for every program that is not 64-bit — taken out,
    /// once in this process: a version of their own. The module's next publish
    /// puts them into its own processor's archive. Beside another write of the
    /// archive, its version check orders the two, and the next owner tries again.
    func migrateForeignTypes(_ module: SHA256Digest) async {
        guard writer.keepsTypeArchives, let language = try? await ownerLanguage(module) else { return }
        let bits = Self.archiveBits(language: language)
        guard ["Ia32", "X64"].contains(bits), !foreignTypesDone.contains(bits) else { return }
        do {
            let (folder, current) = try await archiveWorkingCopy(bits: bits)
            defer { try? FileManager.default.removeItem(at: folder) }
            let sidecar = folder.appendingPathComponent("review-types-\(bits).gdt.origin.json")
            let origins = (try? JSONSerialization.jsonObject(with: Data(contentsOf: sidecar))) as? [String: Any] ?? [:]
            let writers = Set(origins.values.compactMap { ($0 as? [String: Any])?["module"] as? String })
            // Published on another machine, a module may have no project here.
            let boards = Set(GhidraProject.all(in: configuration.projectsRoot)
                .filter { (try? $0.state().module.kind) == "EC" }.map(\.module.hex))
                .union(try await writer.newestAnalyses().filter { $0.module.kind == "EC" }.map(\.module.sha256.hex))
            let foreign = writers.intersection(boards).sorted()
            if current != nil, !foreign.isEmpty {
                let names = Set(origins.filter { foreign.contains(($0.value as? [String: Any])?["module"] as? String ?? "") }.keys)
                let held = try await typeHolders(names, bits: bits)
                let answer = try JSONSerialization.jsonObject(with: try await typesCall(
                    module, "/v1/types/drop", body: try JSONSerialization.data(
                        withJSONObject: ["archive": folder.path, "modules": foreign, "held": held] as [String: Any]))) as? [String: Any] ?? [:]
                let dropped = answer["dropped"] as? [String] ?? [], kept = answer["kept"] as? [String] ?? []
                if !dropped.isEmpty || !kept.isEmpty, let version = try await nextTypeVersion(
                    bits: bits, folder: folder, after: current, answer: TypesMerged(Data(#"{"changed": true}"#.utf8)),
                    by: "server", module: module,
                    reason: "types of EC modules, which belong to their processor's archive, taken out: "
                        + dropped.joined(separator: ", ")
                        + (kept.isEmpty ? "" : "; kept for the \(bits) modules and types that use them, or as base types: " + kept.joined(separator: ", "))) {
                    _ = try await writer.writeTypeArchive(bits: bits, version: version)
                    try? await refreshArchiveCopy(bits: bits)
                }
            }
            foreignTypesDone.insert(bits)
        } catch {
            // The next owner of this size tries again.
        }
    }

    /// A module of this group whose published review holds the type, for each of
    /// `names` one does: by the name the review has it under. A review that cannot
    /// be read names none: one lost object must not keep the move from ending.
    private func typeHolders(_ names: Set<String>, bits: String) async throws -> [String: String] {
        func bare(_ name: String) -> String { name.hasPrefix("_") ? String(name.dropFirst()) : name }
        let wanted = Set(names.map(bare))
        var holders: [String: String] = [:]
        for manifest in try await writer.newestAnalyses().sorted(by: { $0.module.sha256.hex < $1.module.sha256.hex })
        where Self.archiveBits(language: manifest.module.language ?? "") == bits {
            var found: [String] = []
            if let review = manifest.reading?.review, let data = try? await writer.readObject(review),
               let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                found = (document["types"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
                    + (document["held"] as? [String] ?? [])
            }
            // A held library type is no type of the review's own: the code
            // names it (§16.1), as `typeHolders(_:in:read:)` counts it.
            if let data = try? await writer.readObject(manifest.artifact.sha256),
               let artifact = try? JSONDecoder().decode(CodeArtifact.self, from: data) {
                let names = Set(names.flatMap { [$0, "_" + bare($0), bare($0)] })
                found += artifact.typesNamed(of: names)
            }
            for name in found where wanted.contains(bare(name)) && holders[name] == nil {
                holders[name] = manifest.module.sha256.hex
            }
        }
        return holders
    }

    /// The shared 32-bit review types given the convention, once in this
    /// process, through the owner of a 32-bit module: a version of their own
    /// when any function type had none. Under the publishes' hold, so no
    /// publish decides on the archive in between. A failure is left for the
    /// next 32-bit owner this process starts.
    func migrateSharedEFIAPI(_ module: SHA256Digest) async {
        guard !sharedEFIAPIDone, writer.keepsTypeArchives, let state = try? project(module).state(),
              Self.typedIa32(state), let language = try? await ownerLanguage(module),
              Self.archiveBits(language: language) == "Ia32" else { return }
        do {
            let bits = "Ia32"
            let (folder, current) = try await archiveWorkingCopy(bits: bits)
            defer { try? FileManager.default.removeItem(at: folder) }
            guard current != nil else {
                sharedEFIAPIDone = true
                return
            }
            let answer = try JSONSerialization.jsonObject(with: try await typesCall(
                module, "/v1/types/efiapi", body: try JSONSerialization.data(withJSONObject: ["archive": folder.path])))
                as? [String: Any] ?? [:]
            let changed = answer["changed"] as? Int ?? 0
            if changed > 0 {
                let merged = TypesMerged(Data(#"{"changed": true}"#.utf8))
                if let version = try await nextTypeVersion(
                    bits: bits, folder: folder, after: current, answer: merged, by: "server", module: module,
                    reason: "EFIAPI is __cdecl on IA32: \(changed) function types had no convention (issue 4a9a4484)") {
                    _ = try await writer.writeTypeArchive(bits: bits, version: version)
                    try? await refreshArchiveCopy(bits: bits)
                }
            }
            sharedEFIAPIDone = true
        } catch {
            // The next 32-bit owner tries again.
        }
    }
}
