import Foundation

/// The server's event log as the Activity page reads it: publishes, leases
/// and the server's own starts and stops (`ActivityLog`). A closure, so the
/// console does not link the store.
public struct ConsoleEvents: Sendable {
    /// `{"events": [...], "last": N}`: the events numbered after `seq`, at
    /// most `limit`, the newest when there are more, and the log's last
    /// number — lower than a reader's means the log began again.
    public let after: @Sendable (_ seq: Int, _ limit: Int) -> Data

    /// A document uploaded or deleted: who did it is kept with the log.
    public let document: @Sendable (_ change: DocumentChange) -> Void

    public struct DocumentChange: Sendable {
        public let deleted: Bool
        public let name: String
        /// The token's name.
        public let by: String
        /// The document's id, its file's name, size and SHA-256.
        public let detail: String
    }

    public init(after: @escaping @Sendable (_ seq: Int, _ limit: Int) -> Data,
                document: @escaping @Sendable (_ change: DocumentChange) -> Void = { _ in }) {
        self.after = after
        self.document = document
    }
}
