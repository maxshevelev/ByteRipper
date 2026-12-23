import Foundation
import XCTest
@testable import CodeAnalysis

/// The store's change notification: a manifest written by any process is an
/// event, and so is a store created after the watch began.
final class CodeStoreWatcherTests: XCTestCase {
    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodeStoreWatcherTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testAnAnalysisWrittenIntoANewStoreIsSeen() throws {
        let root = try temporaryRoot()
        let seen = expectation(description: "the store changed")
        seen.assertForOverFulfill = false
        let watcher = CodeStoreWatcher(root: root, latency: 0.05) { seen.fulfill() }
        defer { watcher.stop() }

        let store = try ContentStore(root: root)
        let module = Data([0x56, 0x5A, 1, 2])
        try store.putAnalysis(
            module: ModuleIdentity(sha256: SHA256Digest(data: module), size: module.count,
                                   name: "M", kind: "TE"),
            recipe: AnalysisRecipe(id: "code-v3-ghidra-12.1.2", exporter: 3,
                                   ghidra: "12.1.2", script: "ExportCode.java"),
            artifact: Data(#"{"script_version":3}"#.utf8))
        wait(for: [seen], timeout: 10)
    }

    func testACatalogueBookWrittenIntoTheStoreIsSeen() throws {
        let root = try temporaryRoot()
        let store = try ContentStore(root: root)
        // The store's own folders exist before the watch, and so does the
        // catalogue's: the one event after the watch began is the book's write.
        try FileManager.default.createDirectory(at: store.catalogURL, withIntermediateDirectories: true)
        let seen = expectation(description: "the catalogue changed")
        seen.assertForOverFulfill = false
        let watcher = CodeStoreWatcher(root: root, folder: "catalog", latency: 0.05) { seen.fulfill() }
        defer { watcher.stop() }

        try store.changeCatalog { book in
            book.made(SHA256Digest(data: Data("module".utf8)), isEC: false,
                      from: SHA256Digest(data: Data("dump".utf8)), cut: false)
        }
        wait(for: [seen], timeout: 10)
    }
}

/// The one loader the app and the agent share.
final class ContentStoreArtifactTests: XCTestCase {
    func testTheArtifactAManifestNamesIsTyped() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContentStoreArtifactTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = try ContentStore(root: root)
        let module = Data([0x56, 0x5A, 1, 2])
        let identity = ModuleIdentity(sha256: SHA256Digest(data: module), size: module.count, name: "M")
        let good = try store.putAnalysis(
            module: identity,
            recipe: AnalysisRecipe(id: "code-v3-ghidra-12.1.2", exporter: 3,
                                   ghidra: "12.1.2", script: "ExportCode.java"),
            artifact: Data(#"{"script_version":3,"functions":[]}"#.utf8))
        XCTAssertEqual(try store.artifact(for: good).scriptVersion, 3)

        let unknown = try store.putAnalysis(
            module: identity,
            recipe: AnalysisRecipe(id: "code-v10-ghidra-12.1.2", exporter: 10,
                                   ghidra: "12.1.2", script: "ExportCode.java"),
            artifact: Data(#"{"script_version":15}"#.utf8))
        XCTAssertThrowsError(try store.artifact(for: unknown)) { error in
            XCTAssertEqual(error as? CodeArtifactError, .unsupportedVersion(15))
        }
    }
}
