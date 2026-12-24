import CodeAnalysis
import Foundation
import PlatformKit

/// A module's kept project as one file, for the store's private part: the
/// Ghidra project, `state.json` and the owner's write counts, without what
/// belongs to one owner's run — its record, its logs, Ghidra's locks and
/// temporary files. The EDK2 archive's path in `state.json` becomes its name:
/// a machine finds its own copy by tag (`GhidraHost.typeArchive(for:)`).
enum ProjectPack {
    /// What is never packed: a running owner's, Ghidra's locks, temporaries.
    static func isKept(_ name: String) -> Bool {
        if name == "owner.json" || name.hasSuffix(".log") { return false }
        if name.hasPrefix("\(GhidraProject.name).lock") { return false }
        if name.hasPrefix("tmp"), name.hasSuffix(".ps") { return false }
        // The writes since the last save and what was lost are this folder's, not
        // the module's (§8.1); `writes-lost` is an earlier build's.
        if ["write-record", "writes-losses", "writes-told", "writes-lost"].contains(name) || name.hasSuffix(".new") { return false }
        return true
    }

    /// The project folder's files copied into `scratch`: of one moment when
    /// nothing writes them meanwhile.
    static func stage(_ project: GhidraProject, scratch: URL) throws -> URL {
        let manager = FileManager.default
        let staging = scratch.appendingPathComponent("pack-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        let names = try manager.contentsOfDirectory(atPath: project.folder.path).filter(isKept)
        for name in names {
            // APFS clones a copy: the staging costs no space and no time.
            try manager.copyItem(at: project.folder.appendingPathComponent(name),
                                 to: staging.appendingPathComponent(name))
        }
        let stateURL = staging.appendingPathComponent("state.json")
        var state = try JSONDecoder().decode(ProjectState.self, from: Data(contentsOf: stateURL))
        state.archive = state.archive.map { URL(fileURLWithPath: $0).lastPathComponent }
        try GhidraProject.encoded(state).write(to: stateURL, options: .atomic)
        return staging
    }

    /// The copy as one file: the long part, for which nothing has to wait.
    static func pack(_ staging: URL, into zip: URL) throws {
        try? FileManager.default.removeItem(at: zip)
        try archiving { try Platform.zip(staging, into: zip) }
    }

    /// `zip` unpacked into a new folder `folder`, which must not exist.
    static func unpack(_ zip: URL, into folder: URL) throws {
        guard !FileManager.default.fileExists(atPath: folder.path) else {
            throw GhidraHostError(.project, "\(folder.path) exists: a kept project is never unpacked over another")
        }
        try archiving { try Platform.unzip(zip, into: folder) }
    }

    /// The archiver's refusal as the host's own.
    private static func archiving(_ work: () throws -> Void) throws {
        do { try work() } catch let error as PlatformError {
            throw GhidraHostError(.project, error.description)
        }
    }
}
