import XCTest
@testable import ServerDatabase

final class DatabaseTests: XCTestCase {
    private var folder: URL!
    private var url: URL { folder.appendingPathComponent("server.db") }
    private let steps = ["CREATE TABLE person (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, data BLOB)"]

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ServerDatabase-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func names(_ database: Database) throws -> [String] {
        try database.rows("SELECT name FROM person ORDER BY name").compactMap { $0.text("name") }
    }

    func testWhatIsWrittenIsReadAgainAfterReopening() throws {
        let odd = "O'Brien\u{0}; DROP TABLE person; — Ё"
        do {
            let database = try Database(url: url, steps: steps)
            try database.run("INSERT INTO person (name, data) VALUES (?, ?)", [.text(odd), .blob(Data([0, 1, 255]))])
            try database.run("INSERT INTO person (name, data) VALUES (?, ?)", [.text(""), .blob(Data())])
        }
        let database = try Database(url: url, steps: steps)
        XCTAssertEqual(try names(database), ["", odd])
        XCTAssertEqual(try database.rows("SELECT data FROM person WHERE name = ?", [.text(odd)]).first?.blob("data"),
                       Data([0, 1, 255]))
    }

    func testTheFileIsItsOwnersOnly() throws {
        _ = try Database(url: url, steps: steps)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertThrowsError(try Database(url: url, steps: steps))
    }

    func testALaterBuildAddsItsSteps() throws {
        do {
            let database = try Database(url: url, steps: steps)
            try database.run("INSERT INTO person (name) VALUES (?)", [.text("ada")])
        }
        let more = steps + ["ALTER TABLE person ADD COLUMN role TEXT NOT NULL DEFAULT 'user'"]
        do {
            let database = try Database(url: url, steps: more)
            XCTAssertEqual(try database.rows("SELECT role FROM person").first?.text("role"), "user")
        }
        // The earlier build does not touch what the later one wrote.
        XCTAssertThrowsError(try Database(url: url, steps: steps))
    }

    func testAStepThatFailsLeavesTheFileAsItWas() throws {
        do { _ = try Database(url: url, steps: steps) }
        XCTAssertThrowsError(try Database(url: url, steps: steps + ["CREATE TABLE other (id INTEGER); NOT SQL"]))
        let database = try Database(url: url, steps: steps)
        XCTAssertTrue(try database.rows("SELECT name FROM sqlite_master WHERE name = 'other'").isEmpty)
    }

    func testATransactionIsWholeOrNothing() throws {
        let database = try Database(url: url, steps: steps)
        struct Stop: Error {}
        XCTAssertThrowsError(try database.transaction {
            try database.run("INSERT INTO person (name) VALUES ('ada')")
            try database.transaction { _ = try database.run("INSERT INTO person (name) VALUES ('bob')") }
            throw Stop()
        }) { XCTAssertTrue($0 is Stop) }
        XCTAssertEqual(try names(database), [])
        try database.transaction { _ = try database.run("INSERT INTO person (name) VALUES ('ada')") }
        XCTAssertEqual(try names(database), ["ada"])
    }

    func testANameTakenIsToldFromOtherFailures() throws {
        let database = try Database(url: url, steps: steps)
        try database.run("INSERT INTO person (name) VALUES ('ada')")
        XCTAssertThrowsError(try database.run("INSERT INTO person (name) VALUES ('ada')")) {
            XCTAssertEqual(($0 as? Database.Failure)?.isConstraint, true)
        }
        XCTAssertThrowsError(try database.run("INSERT INTO nowhere VALUES (1)")) {
            XCTAssertEqual(($0 as? Database.Failure)?.isConstraint, false)
        }
        XCTAssertThrowsError(try database.run("INSERT INTO person (name) VALUES (?)"))
    }

    func testTwoConnectionsWriteWithoutLosingAnything() throws {
        let one = try Database(url: url, steps: steps)
        let two = try Database(url: url, steps: steps)
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            _ = try? (index % 2 == 0 ? one : two).run("INSERT INTO person (name) VALUES (?)", [.text("p\(index)")])
        }
        XCTAssertEqual(try names(one).count, 40)
    }

    func testABackupIsAWholeCopy() throws {
        let database = try Database(url: url, steps: steps)
        try database.run("INSERT INTO person (name) VALUES ('ada')")
        let copy = folder.appendingPathComponent("copy.db")
        try database.backup(to: copy)
        XCTAssertEqual(try names(try Database(url: copy, steps: steps)), ["ada"])
        XCTAssertThrowsError(try database.backup(to: copy))
        // Renewed, over what a copy cut off half way left.
        try Data("half".utf8).write(to: copy.appendingPathExtension("half"))
        try database.run("INSERT INTO person (name) VALUES ('max')")
        try database.renewBackup(at: copy)
        XCTAssertEqual(try names(try Database(url: copy, steps: steps)), ["ada", "max"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.appendingPathExtension("half").path))
    }
}
