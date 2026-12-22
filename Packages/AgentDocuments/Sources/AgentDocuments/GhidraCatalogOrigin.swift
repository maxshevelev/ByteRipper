import CodeAnalysis
import Foundation
import GhidraHost
import ToolModuleCore
import UEFIImage
import UEFITool

/// Where a module made by `ghidra_create` came from, for the catalogue
/// (TOOL_CONTRACTS §20.2): the SHA-256 of the whole document as read, its
/// file's name as a note, whether the image is an EC image cut from a BIOS
/// dump (CATALOG C5), and the dump's composition by the shared walk
/// (`UEFICatalogWalk`). One code for both hosts: the server reads its own
/// documents with it, the app the documents open in it.
@MainActor
public enum GhidraCatalogOrigin {
    /// The largest document hashed whole: a firmware dump is far smaller.
    static let largest: UInt64 = 512 << 20

    private struct Reading {
        var version: AnyHashable
        var dump: SHA256Digest
        var composition: CatalogComposition
        var finds: CatalogFinds
    }

    /// One reading per document host while its content stays the same.
    private static var readings: [ObjectIdentifier: Reading] = [:]

    /// The origin of an image read from `document`; nil when the document
    /// cannot be read whole, and the create then records no source.
    static func origin(of document: any AgentDocument, image: Data) async -> CatalogOrigin? {
        let host = document.readHost()
        guard let reading = await reading(host) else { return nil }
        let cut = GhidraHost.ecModuleName(image) != nil && reading.composition.profile == .uefi
        let file = document.label.isEmpty ? host.fileName : document.label
        // The backend sends the composition once per server (`GhidraRemote`).
        return CatalogOrigin(dump: reading.dump, file: file.isEmpty ? nil : file, cut: cut,
                             composition: reading.composition)
    }

    /// The server's walk of a dump it holds (CATALOG C4): its SHA-256, its
    /// composition and every module found in it; nil when it cannot be read
    /// whole.
    public static func walk(_ document: any AgentDocument)
        async -> (dump: SHA256Digest, composition: CatalogComposition, finds: CatalogFinds)? {
        guard let reading = await reading(document.readHost()) else { return nil }
        return (reading.dump, reading.composition, reading.finds)
    }

    private static func reading(_ host: any ToolReadHost) async -> Reading? {
        let id = ObjectIdentifier(host)
        let version = host.contentVersion
        if let version, let kept = readings[id], kept.version == version { return kept }
        guard let snapshot = try? host.snapshot(), snapshot.size <= largest else { return nil }
        let bytes: Data? = await Task.detached(priority: .userInitiated) {
            (try? snapshot.read(at: 0, length: Int(snapshot.size))).map { Data($0) }
        }.value
        guard let bytes else { return nil }
        let dump = await Task.detached(priority: .userInitiated) { SHA256Digest(data: bytes) }.value
        guard let tree = try? await UEFIAgentQueries.readyTree(host) else { return nil }
        await UEFIContentSearch.openEverything(under: nil, in: tree)
        let image = tree.image()
        let readers = tree.spaceReaders
        let result = await Task.detached(priority: .userInitiated) {
            UEFICatalogWalk.walk(dump: dump, image: image) { node in
                guard let reader = readers.reader(for: node.space), let bytes = reader.bytes(node.body)
                else { return nil }
                return Data(bytes)
            }
        }.value
        let reading = Reading(version: version ?? AnyHashable(UUID()), dump: dump, composition: result.composition,
                              finds: result.finds)
        if version != nil { readings[id] = reading }
        return reading
    }
}
