import Foundation
import ServerDatabase

/// What the server may use, as an administrator set it at the console
/// (`Design/SERVER_PLAN.md`, "Resources from the console"). One record of the
/// `record` table and no table of its own: an earlier build must open this
/// database.
public final class ResourceBook: @unchecked Sendable {
    /// Memory and sizes are bytes, times seconds.
    public enum Value: String, CaseIterable, Sendable {
        /// Ghidra processes at once.
        case processes
        /// The heap of a module's process, at most.
        case processMemory = "process_memory"
        /// The heap of an analysis, at most.
        case analysisMemory = "analysis_memory"
        /// How long a process waits for a call.
        case idle
        /// Memory no process is started into.
        case reserve
        /// Open documents.
        case documents
        case openBytes = "open_bytes"
        case uploadBytes = "upload_bytes"

        public var bounds: ClosedRange<Int> {
            switch self {
            case .processes: return 1...16
            case .processMemory, .analysisMemory: return 1 << 30 ... 16 << 30
            case .idle: return 60...86_400
            case .reserve: return 0 ... 64 << 30
            case .documents: return 1...64
            case .openBytes: return 64 << 20 ... 8 << 30
            case .uploadBytes: return 1 << 20 ... 1 << 30
            }
        }

        /// Where the configuration has no value.
        var builtIn: Int {
            switch self {
            case .processes: return 4
            case .processMemory: return 4 << 30
            case .analysisMemory: return 2 << 30
            case .idle: return 1800
            case .reserve: return 1 << 30
            case .documents: return 8
            case .openBytes: return 512 << 20
            case .uploadBytes: return 256 << 20
            }
        }
    }

    public struct Failure: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    private struct Kept: Codable, Sendable { var values: [String: Int] }

    private static let id = "server"
    private let shelf: RecordShelf<Kept>
    private let configured: [Value: Int]
    private let lock = NSLock()
    /// One write at a time; taken before `lock`, never inside it.
    private let writing = NSLock()
    private var given: [Value: Int] = [:]

    /// `configured` is what the server's configuration says. What does not
    /// read, or is outside this build's bounds, is left out and said.
    public init(database: Database, configured: [Value: Int] = [:], log: (String) -> Void = { _ in }) {
        shelf = RecordShelf(database: database, book: "resources")
        self.configured = configured
        do {
            for (name, number) in try shelf.record(Self.id)?.values ?? [:] {
                guard let value = Value(rawValue: name), value.bounds.contains(number) else {
                    log("resources: \(name) = \(number) is not one this build takes, and is left out")
                    continue
                }
                given[value] = number
            }
        } catch {
            log("resources: what the console set does not read, the configuration's values are in force: \(error)")
        }
    }

    /// The value where nobody set one at the console.
    public func standard(_ value: Value) -> Int { configured[value] ?? value.builtIn }

    /// What was set at the console; nil where nobody did.
    public func own(_ value: Value) -> Int? { lock.withLock { given[value] } }

    /// The value in force.
    public subscript(_ value: Value) -> Int { own(value) ?? standard(value) }

    /// Sets values, or gives the standard back where nil: all of them or none.
    /// What the database does not take is not in force either.
    public func set(_ changes: [Value: Int?]) throws {
        for (value, number) in changes {
            if let number, !value.bounds.contains(number) {
                throw Failure(description: "\(value.rawValue) is from \(value.bounds.lowerBound) to \(value.bounds.upperBound)")
            }
        }
        try writing.withLock {
            var next = lock.withLock { given }
            for (value, number) in changes { next[value] = number }
            if next.isEmpty {
                try shelf.remove(Self.id)
            } else {
                try shelf.put(Kept(values: Dictionary(uniqueKeysWithValues: next.map { ($0.key.rawValue, $0.value) })), id: Self.id)
            }
            lock.withLock { given = next }
        }
    }
}
