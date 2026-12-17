import Foundation
import ServerDatabase
@testable import GhidraHost

/// The server's database as a test's folder keeps it: opened again by a test
/// that starts its server anew.
func testDatabase(in folder: URL) throws -> Database {
    try Database(url: folder.appendingPathComponent("server.db"), steps: [Database.booksStep])
}

extension ReviewBooks {
    init(in folder: URL) throws { try self.init(database: testDatabase(in: folder)) }
}
