import Foundation
@testable import ServerAuth
import ServerDatabase
import XCTest

/// `Design/SERVER_PLAN.md`, "Resources from the console": what an
/// administrator set goes before the configuration and outlives a restart.
final class ResourceBookTests: XCTestCase {
    private var folder: URL!
    private var database: Database!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ResourceBook-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try ServerSchema.open(in: folder)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testWhatIsSetGoesBeforeTheConfigurationAndIsKept() throws {
        let book = ResourceBook(database: database, configured: [.processes: 3])
        XCTAssertEqual([book[.processes], book[.idle]], [3, 1800])
        try book.set([.processes: 6, .idle: 600])
        let again = ResourceBook(database: database, configured: [.processes: 2])
        XCTAssertEqual([again[.processes], again[.idle], again.standard(.processes)], [6, 600, 2])
        XCTAssertNil(again.own(.reserve))
        try again.set([.processes: nil])
        XCTAssertEqual([again[.processes], again[.idle]], [2, 600])
        try again.set([.idle: nil])
        XCTAssertEqual(try database.rows("SELECT id FROM record WHERE book = 'resources'", []).count, 0)
    }

    func testAllOfAChangeOrNone() {
        let book = ResourceBook(database: database)
        XCTAssertThrowsError(try book.set([.processes: 6, .reserve: -1]))
        XCTAssertEqual(book[.processes], 4)
    }

    /// Another build's value, or one written by hand: said, and the server starts.
    func testAKeptValueOutsideTheBoundsIsLeftOut() throws {
        try database.run("INSERT INTO record (book, id, body) VALUES ('resources', 'server', ?)",
                         [.text(#"{"values":{"processes":900,"idle":600,"warp":1}}"#)])
        var said: [String] = []
        let book = ResourceBook(database: database) { said.append($0) }
        XCTAssertEqual([book[.processes], book[.idle]], [4, 600])
        XCTAssertEqual(said.count, 2)
        try database.run("UPDATE record SET body = 'no' WHERE book = 'resources'", [])
        XCTAssertEqual(ResourceBook(database: database)[.idle], 1800)
    }
}
