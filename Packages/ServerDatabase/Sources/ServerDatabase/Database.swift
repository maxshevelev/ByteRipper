import CSQLite
import Foundation

/// One SQLite file, readable by its owner only. Every call takes the same
/// lock, so it may be used from any thread; another process — a command run
/// beside the server — is waited for `busyWait`.
///
/// SQLite's rollback journal, not its WAL: the writes are few, and a WAL needs
/// shared memory, which a folder Docker mounts from a Mac does not give.
public final class Database: @unchecked Sendable {
    public enum Value: Equatable, Sendable {
        case null
        case int(Int64)
        case real(Double)
        case text(String)
        case blob(Data)
    }

    public struct Failure: Error, Equatable, CustomStringConvertible {
        public let description: String
        /// A UNIQUE, a foreign key or another constraint refused the write.
        public let isConstraint: Bool

        public init(_ description: String, isConstraint: Bool = false) {
            self.description = description
            self.isConstraint = isConstraint
        }
    }

    /// One row of an answer, read by column name.
    public struct Row: Sendable {
        let values: [String: Value]

        public subscript(_ column: String) -> Value { values[column] ?? .null }
        public func text(_ column: String) -> String? {
            if case .text(let value) = self[column] { return value }
            return nil
        }
        public func int(_ column: String) -> Int64? {
            if case .int(let value) = self[column] { return value }
            return nil
        }
        public func blob(_ column: String) -> Data? {
            if case .blob(let value) = self[column] { return value }
            return nil
        }
        public func date(_ column: String) -> Date? {
            switch self[column] {
            case .real(let value): return Date(timeIntervalSince1970: value)
            case .int(let value): return Date(timeIntervalSince1970: Double(value))
            default: return nil
            }
        }
    }

    public static let busyWait: TimeInterval = 5

    public let url: URL
    private let lock = NSRecursiveLock()
    private var handle: OpaquePointer?
    private var depth = 0

    /// Opens the file, or makes it, and brings its schema to the last of
    /// `steps`. Steps are only ever added: the file says how many it has had.
    /// A file that has had more was written by a newer build and is refused.
    public init(url: URL, steps: [String]) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Made here, so it is 0600 from its first byte; the journal takes the
        // file's own mode.
        let descriptor = open(url.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw Failure("cannot open \(url.path)") }
        close(descriptor)
        let mode = (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?
            .intValue ?? 0o777
        guard mode & 0o077 == 0 else { throw Failure("\(url.path) may be read by others; chmod 600 it") }
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let why = message
            sqlite3_close_v2(handle)
            handle = nil
            throw Failure("cannot open \(url.path): \(why)")
        }
        sqlite3_busy_timeout(handle, Int32(Self.busyWait * 1000))
        do {
            try run("PRAGMA foreign_keys = ON")
            try migrate(steps)
        } catch {
            // `deinit` does not run for an initializer that throws here.
            sqlite3_close_v2(handle)
            handle = nil
            throw error
        }
    }

    deinit { sqlite3_close_v2(handle) }

    // MARK: - Statements

    /// One statement that answers nothing; how many rows it changed.
    @discardableResult
    public func run(_ sql: String, _ values: [Value] = []) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        _ = try rows(sql, values)
        return Int(sqlite3_changes(handle))
    }

    public func rows(_ sql: String, _ values: [Value] = []) throws -> [Row] {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(statement) }
        guard Int(sqlite3_bind_parameter_count(statement)) == values.count else {
            throw Failure("a statement was given \(values.count) values for \(sqlite3_bind_parameter_count(statement))")
        }
        for (index, value) in values.enumerated() { try bind(value, at: Int32(index + 1), in: statement) }
        var rows: [Row] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(Self.row(of: statement))
            case SQLITE_DONE: return rows
            default: throw failure()
            }
        }
    }

    /// What `body` does happens whole or not at all. One inside another is
    /// part of it.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        if depth > 0 { return try body() }
        // IMMEDIATE: what is read in it is still so when it writes.
        try run("BEGIN IMMEDIATE")
        depth = 1
        defer { depth = 0 }
        do {
            let result = try body()
            try run("COMMIT")
            return result
        } catch {
            if sqlite3_get_autocommit(handle) == 0 { _ = try? run("ROLLBACK") }
            throw error
        }
    }

    /// A whole copy, taken while the database is in use.
    public func backup(to copy: URL) throws {
        guard !FileManager.default.fileExists(atPath: copy.path) else {
            throw Failure("\(copy.path) is already there")
        }
        let descriptor = open(copy.path, O_CREAT | O_EXCL | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw Failure("cannot write \(copy.path)") }
        close(descriptor)
        lock.lock()
        defer { lock.unlock() }
        var target: OpaquePointer?
        defer { sqlite3_close_v2(target) }
        guard sqlite3_open_v2(copy.path, &target, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let job = sqlite3_backup_init(target, "main", handle, "main") else {
            throw Failure("cannot write \(copy.path)")
        }
        sqlite3_busy_timeout(target, Int32(Self.busyWait * 1000))
        let step = sqlite3_backup_step(job, -1)
        guard sqlite3_backup_finish(job) == SQLITE_OK, step == SQLITE_DONE else {
            throw Failure("the copy \(copy.path) is not whole")
        }
    }

    /// The copy at `copy` made anew. The one there stands until the new one is
    /// whole.
    public func renewBackup(at copy: URL) throws {
        let half = copy.appendingPathExtension("half")
        // What a copy cut off by the server's end left.
        if FileManager.default.fileExists(atPath: half.path) { try FileManager.default.removeItem(at: half) }
        try backup(to: half)
        guard rename(half.path, copy.path) == 0 else { throw Failure("cannot write \(copy.path)") }
    }

    // MARK: - Inside

    private func migrate(_ steps: [String]) throws {
        try transaction {
            let had = Int(try rows("PRAGMA user_version").first?.int("user_version") ?? 0)
            guard had <= steps.count else {
                throw Failure("\(url.path) was written by a newer byteripper-server")
            }
            guard had < steps.count else { return }
            for step in steps[had...] {
                guard sqlite3_exec(handle, step, nil, nil, nil) == SQLITE_OK else { throw failure() }
            }
            try run("PRAGMA user_version = \(steps.count)")
        }
    }

    private var message: String { handle.map { String(cString: sqlite3_errmsg($0)) } ?? "no memory" }

    private func failure() -> Failure {
        Failure("the database: \(message)", isConstraint: sqlite3_errcode(handle) & 0xFF == SQLITE_CONSTRAINT)
    }

    /// Tells SQLite to copy what it is given before the call returns.
    private static let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func bind(_ value: Value, at index: Int32, in statement: OpaquePointer?) throws {
        let code: Int32
        switch value {
        case .null: code = sqlite3_bind_null(statement, index)
        case .int(let value): code = sqlite3_bind_int64(statement, index, value)
        case .real(let value): code = sqlite3_bind_double(statement, index, value)
        case .text(let value):
            // By its length: a text may hold a zero byte.
            code = Array(value.utf8).withUnsafeBufferPointer { bytes in
                bytes.count == 0 ? sqlite3_bind_text(statement, index, "", 0, Self.copied)
                    : bytes.withMemoryRebound(to: CChar.self) {
                        sqlite3_bind_text(statement, index, $0.baseAddress, Int32($0.count), Self.copied)
                    }
            }
        case .blob(let value):
            code = value.isEmpty ? sqlite3_bind_zeroblob(statement, index, 0)
                : value.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), Self.copied) }
        }
        guard code == SQLITE_OK else { throw failure() }
    }

    private static func row(of statement: OpaquePointer?) -> Row {
        var values: [String: Value] = [:]
        for column in 0..<sqlite3_column_count(statement) {
            let value: Value
            switch sqlite3_column_type(statement, column) {
            case SQLITE_INTEGER: value = .int(sqlite3_column_int64(statement, column))
            case SQLITE_FLOAT: value = .real(sqlite3_column_double(statement, column))
            case SQLITE_TEXT:
                let start = sqlite3_column_text(statement, column)
                let count = Int(sqlite3_column_bytes(statement, column))
                value = .text(String(decoding: UnsafeBufferPointer(start: start, count: count), as: UTF8.self))
            case SQLITE_BLOB:
                let start = sqlite3_column_blob(statement, column)
                let count = Int(sqlite3_column_bytes(statement, column))
                value = .blob(start.map { Data(bytes: $0, count: count) } ?? Data())
            default: value = .null
            }
            values[String(cString: sqlite3_column_name(statement, column))] = value
        }
        return Row(values: values)
    }
}
