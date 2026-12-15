import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost
import PlatformKit

/// One system's Ghidra against another's: the same module gives the same
/// artifact, byte for byte, or the store would hold a revision nobody made.
///
/// `GHIDRA_SYSTEM_PARITY` is a folder with `modules/<name>.<ext>`, images to
/// make a project of, `projects/<sha256>/`, kept projects with the review type
/// archives beside them, or both. The projects need the EDK2 archives they were
/// typed with in this system's types cache (`UEFITypes.cacheRoot`). The first
/// system to run fills `expected/`, the next is compared with it, and what
/// differs is left in `differs/`.
/// Skipped otherwise. The folder's projects are copied, never opened.
final class SystemParityTests: XCTestCase {
    private struct Outcome: Sendable {
        let name: String
        let problem: String?
        let written: Bool
    }

    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_SYSTEM_PARITY"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_SYSTEM_PARITY names no folder")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private func entries(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func testAModuleMadeHereIsTheModuleMadeThere() async throws {
        let folder = try folder()
        try await compare(entries(folder.appendingPathComponent("modules")), in: folder, as: "modules") { image, host, _ in
            let blob = try Data(contentsOf: image)
            _ = try await host.create(module: blob, name: image.deletingPathExtension().lastPathComponent)
            return GhidraHost.moduleDigest(of: blob)
        }
    }

    func testAReviewedProjectReadsTheSameHere() async throws {
        let folder = try folder()
        let projects = folder.appendingPathComponent("projects")
        let kept = entries(projects).filter {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("state.json").path)
        }
        let archives = entries(projects).filter { $0.lastPathComponent.hasPrefix("review-types-") }
        try await compare(kept, in: folder, as: "projects") { project, _, root in
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for item in archives + [project] {
                try FileManager.default.copyItem(at: item, to: root.appendingPathComponent(item.lastPathComponent))
            }
            let copy = root.appendingPathComponent(project.lastPathComponent)
            try? FileManager.default.removeItem(at: copy.appendingPathComponent("owner.json"))
            return try XCTUnwrap(SHA256Digest(hex: project.lastPathComponent))
        }
    }

    private func compare(_ items: [URL], in folder: URL, as kind: String,
                         prepare: @escaping @Sendable (URL, GhidraHost, URL) async throws -> SHA256Digest) async throws {
        try XCTSkipIf(items.isEmpty, "\(folder.path)/\(kind) holds nothing")
        let expected = folder.appendingPathComponent("expected/\(kind)")
        let differs = folder.appendingPathComponent("differs/\(kind)")
        try FileManager.default.createDirectory(at: expected, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: differs, withIntermediateDirectories: true)
        // Four owners at a time: a module is one Ghidra, and a gigabyte.
        var outcomes: [Outcome] = []
        await withTaskGroup(of: Outcome.self) { group in
            var waiting = items[...]
            func next() {
                guard let item = waiting.popFirst() else { return }
                group.addTask { await Self.check(item, expected: expected, differs: differs, prepare: prepare) }
            }
            for _ in 0..<4 { next() }
            for await outcome in group {
                outcomes.append(outcome)
                print("PARITY \(kind) \(outcomes.count)/\(items.count) \(outcome.name): "
                      + (outcome.problem ?? (outcome.written ? "written" : "same")))
                next()
            }
        }
        let problems = outcomes.filter { $0.problem != nil }
        XCTAssertTrue(problems.isEmpty, "\(problems.count) of \(items.count): "
                      + problems.map { "\($0.name): \($0.problem!)" }.joined(separator: "\n"))
    }

    private static func check(_ item: URL, expected: URL, differs: URL,
                              prepare: @Sendable (URL, GhidraHost, URL) async throws -> SHA256Digest) async -> Outcome {
        let name = item.deletingPathExtension().lastPathComponent
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SystemParityTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let root = directory.appendingPathComponent("projects")
            let store = try ContentStore(root: directory.appendingPathComponent("store"))
            let host = GhidraHost(configuration: .init(
                projectsRoot: root, idle: 300, holder: "SystemParityTests",
                ticketsFile: directory.appendingPathComponent("private/tickets.json")), writer: store)
            let module = try await prepare(item, host, root)
            let artifact: Data
            do {
                try await host.take(module)
                artifact = try await host.write(module, "/v1/export", body: Data())
            } catch {
                await host.stop(module)
                throw error
            }
            await host.stop(module)
            let kept = expected.appendingPathComponent("\(name).json")
            guard FileManager.default.fileExists(atPath: kept.path) else {
                try artifact.write(to: kept, options: .atomic)
                return Outcome(name: name, problem: nil, written: true)
            }
            if try Data(contentsOf: kept) == artifact { return Outcome(name: name, problem: nil, written: false) }
            try artifact.write(to: differs.appendingPathComponent("\(name).json"), options: .atomic)
            return Outcome(name: name, problem: "another artifact", written: false)
        } catch {
            return Outcome(name: name, problem: "\(error)", written: false)
        }
    }
}
