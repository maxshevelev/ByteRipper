import CodeAnalysis
import Foundation

/// The kept project at its revision: a publish keeps it in the store's private
/// part, and a host that has no folder for a module the store keeps one of
/// opens that one, so the project the review goes on is the one the revision
/// was published from.
extension GhidraHost {
    /// The processor a module's program is of, from the passes it was made
    /// with: an EC module is NDS32 (ApplyItEc) or 8051 (ApplyIte8051), every
    /// other x86.
    static func processor(passes: [String]) -> String {
        passes.contains(ecPass) ? "NDS32" : passes.contains(ec8051Pass) ? "8051" : "x86"
    }

    /// What this install and the project make: the environment a record keeps.
    func environment(of state: ProjectState, recipe: String) throws -> ProjectEnvironment {
        let install = try ghidra()
        return ProjectEnvironment(ghidra: install.version,
                                  languagePatch: install.languagePatch(for: Self.processor(passes: state.madeWith.passes)),
                                  types: state.madeWith.types, passes: state.madeWith.passes, recipe: recipe,
                                  ownerBuild: try? OwnerBuild.build(for: install, sources: configuration.sources))
    }

    /// The project packed and kept for the revision just stored: saved and
    /// copied with the module's writes held, so the files are of one moment;
    /// writes made since the revision may be in them, and the count and the
    /// list packed with them say so (§8.1).
    func keepProject(_ module: SHA256Digest, state: ProjectState, rev: Int, artifact: SHA256Digest,
                     review: SHA256Digest?, recipe: String) async throws -> ProjectRecord {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghidra-project-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let zip = scratch.appendingPathComponent("project.zip")
        let project = self.project(module)
        let staging = try await holdingWrites(module) {
            if livingOwner(project) != nil { _ = try await typesCall(module, "/v1/save", body: Data("{}".utf8)) }
            return try ProjectPack.stage(project, scratch: scratch)
        }
        try ProjectPack.pack(staging, into: zip)
        return try await writer.writeProject(module: module, file: zip, rev: rev, artifact: artifact, review: review,
                                             environment: try environment(of: state, recipe: recipe))
    }

    /// The store's kept project of a module with no folder here unpacked into
    /// its place. Nothing when the store keeps none. Refused when this install
    /// cannot open it as it was made, or when it is of an older revision than
    /// the module's newest: the review would go on from a program the store
    /// has moved past.
    func restoreProject(_ module: SHA256Digest) async throws {
        guard let kept = try await writer.readProject(module: module) else { return }
        let install = try ghidra()
        // Both sides read for the module's processor: a record made before
        // the marker named processors holds the x86 patch for an EC module too.
        let processor = Self.processor(passes: kept.record.environment.passes)
        var made = kept.record.environment
        made.languagePatch = LanguagePatches.for(processor, in: made.languagePatch)
        let differences = made.differences(ghidra: install.version,
                                           languagePatch: install.languagePatch(for: processor))
        guard differences.isEmpty else {
            throw GhidraHostError(.refused, "the store keeps \(module.hex)'s project, and this install cannot open it "
                                  + "as it was made: " + differences.joined(separator: "; "), status: 409)
        }
        let newest = try await writer.newestAnalyses().filter { $0.module.sha256 == module }
            .compactMap(\.reading?.rev).max()
        if let newest, newest > kept.record.rev {
            throw GhidraHostError(.refused, "the store keeps \(module.hex)'s project of revision \(kept.record.rev), "
                                  + "and the module is at revision \(newest): a review on it would go on from "
                                  + "a program the store has moved past", status: 409)
        }
        let folder = project(module).folder
        let staging = folder.deletingLastPathComponent()
            .appendingPathComponent("unpack-\(module.hex)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: configuration.projectsRoot, withIntermediateDirectories: true)
        try ProjectPack.unpack(kept.file, into: staging)
        do {
            try FileManager.default.moveItem(at: staging, to: folder)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw GhidraHostError(.project, "\(folder.path): \(error)")
        }
    }

    /// One module folder in `packProjects`'s answer.
    public struct ProjectPacking: Encodable, Sendable {
        public var module: String
        public var name: String
        /// The store's last revision of the module, when it has one.
        public var rev: Int?
        /// `packed`, `would pack`, `kept already`, or why the folder is not packed.
        public var status: String
        public var size: Int?
    }

    public struct ProjectsPacked: Encodable, Sendable {
        public var modules: [ProjectPacking]
        public var packed: Int
        /// Folders left as they are, for the reason their row gives.
        public var notPacked: Int
        public var applied: Bool

        private enum CodingKeys: String, CodingKey {
            case modules, packed, applied
            case notPacked = "not_packed"
        }
    }

    /// Every project folder here whose last publish is the store's last revision
    /// of its module packed into the store's private part, for that revision.
    /// The folders are read, never changed. A folder is left out, and its row
    /// says why, when it published nothing the store has as its last revision —
    /// a project made afresh after the revision, or one of another revision —
    /// when an owner holds it, or when it holds writes the store has not got.
    public func packProjects(apply: Bool) async throws -> ProjectsPacked {
        var rows: [ProjectPacking] = []
        for project in GhidraProject.all(in: configuration.projectsRoot) {
            let module = project.module
            let state = try project.state()
            var row = ProjectPacking(module: module.hex, name: state.module.name, rev: nil, status: "", size: nil)
            defer { rows.append(row) }
            guard let last = try await writer.latestRevision(module: module), let artifact = last.artifact else {
                row.status = "the store has no revision of it"
                continue
            }
            row.rev = last.rev
            guard let published = state.published else {
                row.status = "this folder has published nothing: it is not the project of revision \(last.rev)"
                continue
            }
            guard published.artifact == artifact.hex, published.rev == last.rev else {
                row.status = "this folder last published revision \(published.rev.map(String.init) ?? "none") "
                    + "with other code: it is not the project of revision \(last.rev)"
                continue
            }
            if livingOwner(project) != nil {
                row.status = "an owner holds it: stop it first"
                continue
            }
            if await holdsUnpublishedWrites(module) {
                row.status = "it holds writes the store has not got: publish or drop them first"
                continue
            }
            if let kept = try await writer.readProject(module: module)?.record,
               kept.rev == last.rev, kept.artifact == artifact {
                row.status = "kept already"
                row.size = kept.size
                continue
            }
            guard apply else {
                row.status = "would pack"
                continue
            }
            let record = try await keepProject(module, state: state, rev: last.rev, artifact: artifact,
                                               review: last.review, recipe: published.recipe)
            row.status = "packed"
            row.size = record.size
        }
        let packed = rows.filter { ["packed", "would pack", "kept already"].contains($0.status) }.count
        return ProjectsPacked(modules: rows, packed: packed, notPacked: rows.count - packed, applied: apply)
    }
}

extension GhidraHost {
    /// A module's name set again by an administrator: the name its project
    /// keeps and every later publish carries — the code panel's title and
    /// `ghidra_modules`' row. What is stored already keeps the old one until
    /// the next publish. Refused while the module is in work, since the
    /// holder's publish would carry the name it opened with in mind. Answers
    /// the name it had.
    public func renameModule(_ module: SHA256Digest, to name: String) async throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 64,
              name.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0)
                                                              || "._-".unicodeScalars.contains($0)) }) else {
            throw GhidraHostError(.refused, "a module's name is 1 to 64 letters, digits, `.`, `_` or `-`, "
                                  + "as a file of the firmware names it", status: 400)
        }
        try await untilMade(module)
        if let held = workLease(module) {
            throw GhidraHostError(.refused, "\(module.hex) is in work by \(held.holder): rename it once it is given back",
                                  status: 409)
        }
        let project = project(module)
        guard project.exists else { throw GhidraHostError(.refused, "no project of \(module.hex)", status: 404) }
        var state = try project.state()
        let was = state.module.name
        state.module.name = name
        try project.write(state)
        return was
    }
}
