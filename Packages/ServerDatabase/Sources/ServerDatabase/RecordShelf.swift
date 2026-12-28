import Foundation

/// One book of records in the server's database: each record is a row, written
/// by itself, its body the record's JSON. The body is not split into columns:
/// a few hundred records are read whole at the start and searched in memory,
/// and a field added to a record needs no step of the schema.
public struct RecordShelf<Record: Codable & Sendable>: Sendable {
    public let database: Database
    /// The book's name in the table, never changed once shipped.
    public let book: String

    public init(database: Database, book: String) {
        self.database = database
        self.book = book
    }

    /// Every record, in the order they were first put.
    public func all() throws -> [Record] {
        try database.rows("SELECT id, body FROM record WHERE book = ? ORDER BY seq", [.text(book)]).map { row in
            do {
                return try Self.decoder.decode(Record.self, from: Data((row.text("body") ?? "").utf8))
            } catch {
                throw Database.Failure("\(book) \(row.text("id") ?? "?") in \(database.url.path) does not read: \(error)")
            }
        }
    }

    public func record(_ id: String) throws -> Record? {
        try database.rows("SELECT body FROM record WHERE book = ? AND id = ?", [.text(book), .text(id)]).first?.text("body")
            .map { try Self.decoder.decode(Record.self, from: Data($0.utf8)) }
    }

    public func put(_ record: Record, id: String) throws {
        let body = String(decoding: try Self.encoder.encode(record), as: UTF8.self)
        try database.run("""
            INSERT INTO record (book, id, body) VALUES (?, ?, ?)
            ON CONFLICT (book, id) DO UPDATE SET body = excluded.body
            """, [.text(book), .text(id), .text(body)])
    }

    public func remove(_ id: String) throws {
        try database.run("DELETE FROM record WHERE book = ? AND id = ?", [.text(book), .text(id)])
    }

    /// Takes in, once, the JSON file an earlier build kept this book in, and
    /// deletes it. One that does not read is an error, not an empty book, and
    /// stays.
    public func takeOver(_ file: URL, id: (Record) -> String) throws {
        try database.once("\(book) from its file", from: [file]) {
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            let records: [Record]
            do {
                records = try Self.decoder.decode([Record].self, from: try Data(contentsOf: file))
            } catch {
                throw Database.Failure("\(file.path) does not read: \(error)")
            }
            for record in records { try put(record, id: id(record)) }
        }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

extension Database {
    /// The schema step of the books, the event log and what was done once.
    public static let booksStep = """
        CREATE TABLE record (
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            book TEXT NOT NULL,
            id TEXT NOT NULL,
            body TEXT NOT NULL,
            UNIQUE (book, id)
        );
        CREATE TABLE event (
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            at TEXT NOT NULL,
            kind TEXT NOT NULL,
            body TEXT NOT NULL
        );
        CREATE TABLE done (
            what TEXT PRIMARY KEY,
            at REAL NOT NULL
        );
        """

    /// Does `body` and notes it, unless `what` was noted before. `files` are
    /// what it takes in: deleted once the database holds it, so nothing is left
    /// that nobody reads. One a stopped server left goes at the next start; one
    /// written after that was written by an older build started on this folder,
    /// is in no database, and stays.
    public func once(_ what: String, from files: [URL], _ body: () throws -> Void) throws {
        try transaction {
            guard try rows("SELECT what FROM done WHERE what = ?", [.text(what)]).isEmpty else { return }
            try body()
            try run("INSERT INTO done (what, at) VALUES (?, ?)", [.text(what), .real(Date().timeIntervalSince1970)])
        }
        let taken = try rows("SELECT at FROM done WHERE what = ?", [.text(what)]).first?["at"]
        guard case .real(let at)? = taken else { return }
        for file in files {
            guard let written = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
            else { continue }
            if written.timeIntervalSince1970 <= at {
                try? FileManager.default.removeItem(at: file)
            } else {
                FileHandle.standardError.write(Data("\(file.path) was written by an older build after its records were taken in: it is not read, and is kept\n".utf8))
            }
        }
    }
}
