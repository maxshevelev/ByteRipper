import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// Where a test takes a copy of a kept project from. `GHIDRA_COPY_KEPT` names
/// a folder of kept projects, a server's; any other value, or none, is the
/// app's own. `GHIDRA_COPY_STORE` names a store's folder with
/// `store.json` and the `library`, `guids` and `objects` its functions are
/// linked to: without it a project with library links has nothing to publish
/// them against.
enum KeptProjectCopy {
    static var source: URL {
        guard let kept = ProcessInfo.processInfo.environment["GHIDRA_COPY_KEPT"] else { return GhidraHost.defaultProjectsRoot }
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: kept, isDirectory: &isFolder) && isFolder.boolValue
            ? URL(fileURLWithPath: kept, isDirectory: true) : GhidraHost.defaultProjectsRoot
    }

    static func project(named name: String) throws -> GhidraProject {
        guard let found = GhidraProject.all(in: source).first(where: { (try? $0.state().module.name) == name }) else {
            throw XCTSkip("no kept \(name) project to copy")
        }
        return found
    }

    /// Copies the project into `projects`, with the shared types of the folder it came from.
    /// A link is followed, never copied as one: the test would write through it.
    static func copy(_ original: GhidraProject, into projects: URL) throws {
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let copy = projects.appendingPathComponent(original.module.hex)
        try FileManager.default.copyItem(at: original.folder.resolvingSymlinksInPath(), to: copy)
        try? FileManager.default.removeItem(at: copy.appendingPathComponent("owner.json"))
        for file in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        where file.lastPathComponent.hasPrefix("review-types-") && file.pathExtension != "lock" {
            try FileManager.default.copyItem(at: file.resolvingSymlinksInPath(), to: projects.appendingPathComponent(file.lastPathComponent))
        }
    }

    /// An empty store of the test's own at `root`, with the registries beside the projects.
    static func store(at root: URL) throws -> ContentStore {
        if let given = ProcessInfo.processInfo.environment["GHIDRA_COPY_STORE"] {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for part in ["store.json", "library", "guids", "objects"] {
                let from = URL(fileURLWithPath: given, isDirectory: true).appendingPathComponent(part)
                guard FileManager.default.fileExists(atPath: from.path) else { continue }
                try FileManager.default.copyItem(at: from.resolvingSymlinksInPath(), to: root.appendingPathComponent(part))
            }
        }
        return try ContentStore(root: root)
    }
}
