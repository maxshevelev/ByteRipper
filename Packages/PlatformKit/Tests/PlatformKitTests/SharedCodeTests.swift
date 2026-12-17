import Foundation
import XCTest

/// The code the analysis server is built from holds no platform and none of
/// what is the app's alone (`CLAUDE.md`, "Packages"). Followed from the
/// server's program import by import, so a package it starts to use is looked
/// at with no edit here, and a Mac finds what would stop the Linux build.
final class SharedCodeTests: XCTestCase {
    /// The modules of a system, each with the targets that answer for it.
    private let platformTargets: Set<String> = ["PlatformApple", "PlatformLinux", "HTTPTransportNetwork", "HTTPTransportNIO"]
    /// What every system's toolchain has, and the C libraries of the repository's
    /// that stand for a system's own.
    private let portable: Set<String> = ["Foundation", "FoundationNetworking", "Dispatch", "zlib", "CBZip2", "CSQLite"]
    private let appOnly: Set<String> = ["Localization", "HelpBook", "HelpUI", "ToolModuleKit", "AppPalette", "Analytics"]

    func testTheServersCodeNamesNoPlatform() throws {
        let sources = try targets()
        XCTAssertNotNil(sources["byteripper-server"], "the server's program is where the walk starts")
        var seen: Set<String> = [], queue = [(target: "byteripper-server", from: "")]
        var problems: [String] = []
        while let next = queue.popLast() {
            guard seen.insert(next.target).inserted else { continue }
            if appOnly.contains(next.target) { problems.append("\(next.from) uses \(next.target), which is the app's") }
            if platformTargets.contains(next.target) { continue }
            for file in try swiftFiles(in: try XCTUnwrap(sources[next.target])) {
                let place = "\(next.target)/\(file.lastPathComponent)"
                for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                    if let module = Self.imported(String(line)) {
                        if sources[module] != nil {
                            queue.append((module, place))
                        } else if !portable.contains(module) {
                            problems.append("\(place) imports \(module): a system's own goes behind Platform or a transport")
                        }
                    } else if line.contains(Self.systemCondition) {
                        problems.append("\(place): \(line.trimmingCharacters(in: .whitespaces)): ask Platform")
                    }
                }
            }
        }
        XCTAssertGreaterThan(seen.count, 20, "\(seen.sorted())")
        XCTAssertEqual(problems.sorted(), [])
    }

    func testAnImportIsRead() {
        XCTAssertEqual(Self.imported("import AppKit"), "AppKit")
        XCTAssertEqual(Self.imported("@_exported import HelpIDs"), "HelpIDs")
        XCTAssertEqual(Self.imported("    @testable public import struct Foundation.URL"), "Foundation")
        XCTAssertNil(Self.imported("// import AppKit"))
        XCTAssertNil(Self.imported("let important = 1"))
    }

    // MARK: -

    private static let systemCondition = try! Regex(#"^\s*#(if|elseif)\b.*\bos\("#)

    static func imported(_ line: String) -> String? {
        let pattern = #/^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+(?:(?:struct|class|enum|protocol|typealias|func|let|var|actor)\s+)?(\w+)/#
        return line.firstMatch(of: pattern).map { String($0.output.1) }
    }

    /// Every target of the repository's packages, by name: the folders under
    /// `Sources`, which is where each of them lives.
    private func targets() throws -> [String: URL] {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        var found: [String: URL] = [:]
        for group in ["Packages", "Modules"] {
            let packages = root.appendingPathComponent(group)
            for package in try FileManager.default.contentsOfDirectory(at: packages, includingPropertiesForKeys: nil) {
                let sources = package.appendingPathComponent("Sources")
                for target in (try? FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)) ?? []
                where !(try swiftFiles(in: target)).isEmpty {
                    found[target.lastPathComponent] = target
                }
            }
        }
        // The vendored C of `FirmwareCompression` has no Swift to read.
        for name in ["CLZMA", "CLZMAEncoder", "CTiano", "CTianoEncoder"] {
            found[name] = root.appendingPathComponent("Packages/FirmwareCompression/Sources/\(name)")
        }
        return found
    }

    private func swiftFiles(in folder: URL) throws -> [URL] {
        (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "swift" }
    }
}
