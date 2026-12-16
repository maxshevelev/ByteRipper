import XCTest
@testable import ByteRipperCore

/// A process's temporary files go when it does.
final class TemporarySessionTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sessions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func testAFolderInUseIsKeptAndOneLeftBehindIsRemoved() throws {
        let used = TemporarySession(in: root)
        var left: TemporarySession? = TemporarySession(in: root)
        let abandoned = try XCTUnwrap(left?.folder)
        try Data([1]).write(to: abandoned.appendingPathComponent("edits"))
        // The lock goes with its holder, as it does with a process that ends.
        left = nil

        TemporarySession.removeAbandoned(in: root)
        XCTAssertFalse(exists(abandoned))
        withExtendedLifetime(used) { XCTAssertTrue(exists(used.folder)) }
    }

    func testAFolderWithNoLockIsNotTouched() throws {
        let unknown = root.appendingPathComponent("ByteRipper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: unknown, withIntermediateDirectories: true)
        TemporarySession.removeAbandoned(in: root)
        XCTAssertTrue(exists(unknown))
    }

    func testAStoreKeepsItsFilesInThisProcesssFolder() throws {
        let url = try TemporaryFileStore().createTempURL()
        XCTAssertTrue(url.path.hasPrefix(TemporarySession.shared.folder.path + "/"))
    }

    /// The copy a save makes lies in the process's folder, so a crash in the
    /// middle of it leaves nothing for good; and a folder the system cleared
    /// under a running app does not fail the save.
    func testASavesCopyLiesInTheFolderEvenWhenItWasCleared() throws {
        let session = TemporarySession(in: root)
        try FileManager.default.removeItem(at: session.folder)
        let staging = session.stagingURL("save")
        XCTAssertEqual(staging.deletingLastPathComponent().path, session.folder.path)
        XCTAssertTrue(FileManager.default.createFile(atPath: staging.path, contents: nil))
    }
}
