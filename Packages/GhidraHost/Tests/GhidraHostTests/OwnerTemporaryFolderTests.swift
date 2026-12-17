@testable import GhidraHost
import Foundation
import XCTest

final class OwnerTemporaryFolderTests: XCTestCase {
    /// A killed owner's folder goes when the project's next owner serves;
    /// another project's, and what is not an owner's, stay.
    func testAnEarlierOwnersFolderGoesAndNobodyElses() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("OwnerTemporaryFolderTests-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let one = URL(fileURLWithPath: "/projects/one"), two = URL(fileURLWithPath: "/projects/two")
        let killed = try OwnerTemporaryFolder(project: one, in: root)
        try Data("left".utf8).write(to: killed.url.appendingPathComponent("buffer"))
        let others = try OwnerTemporaryFolder(project: two, in: root)
        let shared = root.appendingPathComponent("user-ghidra")
        try files.createDirectory(at: shared, withIntermediateDirectories: true)
        let next = try OwnerTemporaryFolder(project: one, in: root)
        XCTAssertNotEqual(next.url, killed.url)
        XCTAssertEqual(try files.attributesOfItem(atPath: next.url.path)[.posixPermissions] as? Int, 0o700)
        next.deleteEarlier()
        XCTAssertEqual(Set(try files.contentsOfDirectory(atPath: root.path)),
                       Set([next.url, others.url, shared].map(\.lastPathComponent)))
        next.delete()
        XCTAssertFalse(files.fileExists(atPath: next.url.path))
    }
}
