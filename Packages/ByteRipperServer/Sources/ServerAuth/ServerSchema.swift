import Foundation
import ServerDatabase

/// What `server.db` holds (`Design/SERVER_ACCOUNTS.md` §1). A step that has
/// shipped is never edited: a change is a step after it.
public enum ServerSchema {
    public static let fileName = "server.db"

    public static let steps = [
        """
        CREATE TABLE account (
            id TEXT PRIMARY KEY,
            login TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL,
            role TEXT NOT NULL,
            review INTEGER NOT NULL DEFAULT 0,
            disabled INTEGER NOT NULL DEFAULT 0,
            password TEXT NOT NULL,
            temporary INTEGER NOT NULL DEFAULT 0,
            created REAL NOT NULL,
            signed_in REAL
        );
        CREATE TABLE token (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            hash TEXT NOT NULL UNIQUE,
            rights TEXT NOT NULL,
            created REAL NOT NULL,
            last_used REAL,
            revoked INTEGER NOT NULL DEFAULT 0,
            account TEXT REFERENCES account (id)
        );
        CREATE UNIQUE INDEX token_live_name ON token (name) WHERE revoked = 0;
        CREATE INDEX token_account ON token (account);
        CREATE TABLE session (
            id TEXT PRIMARY KEY,
            account TEXT NOT NULL REFERENCES account (id),
            csrf TEXT NOT NULL,
            started REAL NOT NULL,
            seen REAL NOT NULL
        );
        CREATE INDEX session_account ON session (account);
        """,
        Database.booksStep
    ]

    public static func open(in folder: URL) throws -> Database {
        try Database(url: folder.appendingPathComponent(fileName, isDirectory: false), steps: steps)
    }
}
