import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// A pairs file goes into the server's SiblingPairs folder by a plain name,
/// never over another, and the folder holds a bounded number of them.
final class GhidraHostPairsFileTests: XCTestCase {
    private var directory: URL?

    override func tearDown() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        super.tearDown()
    }

    func testAPairsFileIsNewNamedPlainlyAndTheFolderIsBounded() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostPairsFileTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: "GhidraHostPairsFileTests"), writer: store)
        func status(_ name: String) async -> Int? {
            do { _ = try await host.newPairsFile(name); return nil } catch { return (error as? GhidraHostError)?.status }
        }
        for name in ["../a.json", "a.txt", ".a.json", "a.result.json", "a b.json"] {
            let refused = await status(name)
            XCTAssertEqual(refused, 400, name)
        }
        let folder = host.pairsFolder
        let fresh = await status("first.json")
        XCTAssertNil(fresh)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("first.json"))
        let taken = await status("first.json")
        XCTAssertEqual(taken, 409)
        for index in 1..<GhidraHost.pairsFilesLimit {
            try Data("{}".utf8).write(to: folder.appendingPathComponent("f\(index).json"))
        }
        let full = await status("one-more.json")
        XCTAssertEqual(full, 507)
    }
}
