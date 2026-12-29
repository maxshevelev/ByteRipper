import CodeAnalysis
import Foundation
import UEFIImage

/// A dump's composition for the catalogue (`Design/CATALOG.md`
/// "Composition", C3): every PE32 or TE image of its tree, named by the
/// identity `ghidra_create` gives a module made of those bytes
/// (`UEFICodeCandidates.module(of:)`). An EC image in a BIOS flash is not the
/// BIOS's (C5) and is not in its composition. A dump that is an EC image
/// alone is an `ec` dump, its composition that image; one with no image of
/// either kind is `other`. Two dumps of one board with equal compositions at
/// one walk version are one firmware.
///
/// The caller opens the tree first (`UEFIContentSearch.openEverything`), as
/// `code_modules` does, and gives the bytes of each node through its space.
public enum UEFICatalogWalk {
    /// Raised when what the walk finds changes: compositions are compared
    /// only at one walk version (CATALOG "Composition").
    /// 2: an ENE image is found (TOOL_CONTRACTS §18 W13).
    public static let version = 2

    public struct Result: Equatable, Sendable {
        public var composition: CatalogComposition
        /// Every module found, the EC images of a BIOS flash included, which
        /// the composition leaves out (CATALOG C4, C5).
        public var finds: CatalogFinds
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
            // An EC image in a BIOS flash is not the BIOS's (C5), but it is
            // in the dump.
            return Result(composition: CatalogComposition(dump: dump, profile: .uefi, walk: version, entries: images),
                          finds: CatalogFinds(dump: dump, profile: .uefi, walk: version,
                                              entries: images + ecs.map(\.entry)))
        }
        if !ecs.isEmpty {
            return Result(composition: CatalogComposition(dump: dump, profile: .ec, walk: version,
                                                          entries: ecs.map(\.entry)),
                          finds: CatalogFinds(dump: dump, profile: .ec, walk: version, entries: ecs.map(\.entry)))
        }
        return Result(composition: CatalogComposition(dump: dump, profile: .other, walk: version, entries: []),
                      finds: CatalogFinds(dump: dump, profile: .other, walk: version, entries: []))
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
