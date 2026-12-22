import CodeAnalysis
import Foundation
import UEFIImage

/// A dump's composition for the catalogue (`Design/CATALOG.md` C1, C2, C2a):
/// every PE32 or TE image of its tree, named by the identity `ghidra_create`
/// gives a module made of those bytes (`UEFICodeCandidates.module(of:)`), and
/// the EC images the tree shows, which are not the BIOS's: each is proposed
/// as a cut, a firmware of its own. A dump that is an EC image alone is an
/// `ec` dump; one with no image of either kind is `other`.
///
/// The caller opens the tree first (`UEFIContentSearch.openEverything`), as
/// `code_modules` does, and gives the bytes of each node through its space.
public enum UEFICatalogWalk {
    /// Raised when what the walk finds changes: a stored composition of an
    /// earlier walk is computed again (C5).
    public static let version = 1

    public struct Result: Equatable, Sendable {
        public var composition: CatalogComposition
        /// EC images in a `uefi` dump, each to be confirmed as a firmware of
        /// its own (C2a).
        public var cuts: [CatalogCut]
    }

    public static func walk(dump: SHA256Digest, image: UEFIImage,
                            bytesOf: (UEFINode) -> Data?) -> Result {
        var images: [CatalogEntry] = []
        var ecs: [(node: UEFINode, entry: CatalogEntry)] = []
        for node in image.allNodes where UEFICodeCandidates.isCandidate(node) {
            guard let data = bytesOf(node), data.count == node.body.count,
                  let module = UEFICodeCandidates.module(of: data) else { continue }
            if let firmware = module.ec {
                ecs.append((node, CatalogEntry(module: module.digest, name: firmware.moduleName, kind: "EC",
                                               offset: Int(node.body.lowerBound), extent: firmware.extent)))
                continue
            }
            let file = UEFITreeMarks.moduleFile(of: node.id, in: image).flatMap(image.node)
            images.append(CatalogEntry(module: module.digest, name: file.map(\.name), kind: file?.fileTypeName ?? "Image",
                                       path: names(of: node.id, in: image), occurrence: occurrence(of: node.id, in: image),
                                       guid: file?.guid?.description))
        }
        if !images.isEmpty {
            // An EC image in a BIOS flash is cut, never listed (C2a); one in a
            // decompressed space has no place in the dump to cut from.
            let cuts = ecs.filter { $0.node.space == .file }.map {
                CatalogCut(from: dump, offset: Int($0.node.body.lowerBound), size: $0.node.body.count)
            }
            return Result(composition: CatalogComposition(dump: dump, profile: .uefi, walk: version, entries: images),
                          cuts: cuts)
        }
        if !ecs.isEmpty {
            return Result(composition: CatalogComposition(dump: dump, profile: .ec, walk: version,
                                                          entries: ecs.map(\.entry)), cuts: [])
        }
        return Result(composition: CatalogComposition(dump: dump, profile: .other, walk: version, entries: []), cuts: [])
    }

    /// At each level from the top down to the node: which of the siblings of
    /// that name it is, from 0.
    static func occurrence(of id: NodeID, in image: UEFIImage) -> [Int] {
        (1...max(id.path.count, 1)).map { depth in
            let parent = Array(id.path.prefix(depth - 1))
            let siblings = parent.isEmpty ? image.roots : image.node(NodeID(parent))?.children ?? []
            let index = id.path[depth - 1]
            guard index < siblings.count else { return 0 }
            let name = siblings[index].name
            return siblings[..<index].filter { $0.name == name }.count
        }
    }

    /// The names from the top of the tree down to the node.
    static func names(of id: NodeID, in image: UEFIImage) -> [String] {
        (1...max(id.path.count, 1)).compactMap { image.node(NodeID(Array(id.path.prefix($0))))?.name }
    }
}
