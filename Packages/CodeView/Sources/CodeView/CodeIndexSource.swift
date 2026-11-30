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
    /// same calls `code_query` makes. A store of this machine's own that
    /// lacks the module's bytes is given `moduleBytes` first — a module
    /// made before the store kept them — so its tables are read with their
    /// values; a mirror's index is the server's, made with the bytes it has.
    public static func store(_ root: URL, module: SHA256Digest, moduleBytes: Data? = nil) -> CodeIndexSource {
        CodeIndexSource(
            record: { artifact in
                try await Task.detached(priority: .userInitiated) {
                    let store = try ContentStore(root: root, create: false)
                    if let moduleBytes, store.partSource == nil, store.objectSource == nil,
                       !store.hasModuleBytes(module) {
                        // Bytes that are not the module's are refused by their digest.
                        _ = try? store.putModuleBytes(moduleBytes, module: module)
                    }
                    return try store.codeIndex(of: artifact, module: module)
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
