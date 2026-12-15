import Foundation
import PlatformKit
import ToolModuleCore
import UEFIContentSource
import UEFIImage

/// One open document: its snapshot, the tree read from it, and what an agent
/// knows it by (`Design/SERVER_HEADLESS_PLAN.md` §6).
///
/// A read host and nothing else — no session, no panel, no edits. The tree
/// lives with the document and is built the first time a tool asks for it.
@MainActor
public final class DocumentHost: ToolReadHost, UEFITreeProviding {
    public let id: String
    /// What the console and an agent call it: the uploaded file's name, or
    /// the one the operator gave it.
    public internal(set) var name: String
    public let bytes: SnapshotReader
    /// The SHA-256 of the snapshot, in hex.
    public let sha256: String
    /// Raised by a restore that found other bytes under the id: an agent's
    /// node ids from before are not silently read against new ones.
    public let version: Int
    private var tree: LazyUEFITree?
    private var openRows: Set<NodeID> = []

    init(id: String, name: String, data: Data, version: Int) {
        self.id = id
        self.name = name
        self.bytes = SnapshotReader(data)
        self.sha256 = Self.hash(data)
        self.version = version
    }

    nonisolated static func hash(_ data: Data) -> String {
        Platform.sha256Hex(of: data)
    }

    // MARK: - ToolReadHost

    public var fileName: String { name }
    public var contentSize: UInt64 { bytes.size }

    public func read(_ range: Range<UInt64>) throws -> [UInt8] {
        try bytes.read(range)
    }

    public func snapshot() throws -> any ToolContentReader { bytes }

    public var contentVersion: AnyHashable? { version }

    // MARK: - UEFITreeProviding

    public func uefiTree() -> LazyUEFITree? {
        if let tree { return tree }
        guard bytes.size > 0 else { return nil }
        let built = LazyUEFITree(ToolContentByteSource(reader: bytes))
        tree = built
        return built
    }

    public func openUEFIRows() -> Set<NodeID> { openRows }
    public func setOpenUEFIRows(_ rows: Set<NodeID>) { openRows = rows }
}
