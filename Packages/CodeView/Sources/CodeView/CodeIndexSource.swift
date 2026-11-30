import CodeAnalysis
import Foundation

/// Where a pane reads its reading's code index (`ContentStore+CodeIndex`):
/// the store that holds the analysis made it, and the pane builds nothing of
/// it. Each call may take a while — a mirror asks its server — and none is
/// made on the main actor.
public struct CodeIndexSource: Sendable {
    /// The index's record for an artifact of the reading's module.
    public var record: @Sendable (SHA256Digest) async throws -> CodeIndexRecord
    /// The nodes and their usages a record names.
    public var nodes: @Sendable (CodeIndexRecord) async throws -> CodeIndexNodes
    /// Functions' usages by the objects' names, all of them asked at once.
    public var parts: @Sendable ([SHA256Digest]) async throws -> [SHA256Digest: CodeUsages.Part]

    public init(record: @escaping @Sendable (SHA256Digest) async throws -> CodeIndexRecord,
                nodes: @escaping @Sendable (CodeIndexRecord) async throws -> CodeIndexNodes,
                parts: @escaping @Sendable ([SHA256Digest]) async throws -> [SHA256Digest: CodeUsages.Part]) {
        self.record = record
        self.nodes = nodes
        self.parts = parts
    }

    /// The index read from a store on disk, or a mirror of a server's: the
    /// same calls `code_query` makes.
    public static func store(_ root: URL, module: SHA256Digest) -> CodeIndexSource {
        CodeIndexSource(
            record: { artifact in
                try await Task.detached(priority: .userInitiated) {
                    try ContentStore(root: root, create: false).codeIndex(of: artifact, module: module)
                }.value
            },
            nodes: { record in
                try await Task.detached(priority: .userInitiated) {
                    try ContentStore(root: root, create: false).codeIndexNodes(record)
                }.value
            },
            parts: { names in
                try await Task.detached(priority: .userInitiated) {
                    try ContentStore(root: root, create: false).functionUsageParts(names)
                }.value
            })
    }
}
