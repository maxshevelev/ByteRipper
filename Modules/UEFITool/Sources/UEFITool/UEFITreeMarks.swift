import CodeAnalysis
import Foundation
import HexText
import LocalizedText
import ToolModuleCore
import UEFIImage

/// What a row of the UEFI tree wears besides its name (`Design/ROW_MARKS.md`
/// §5.1), decided here so it is tested without a window.
///
/// The rail for every node inside a compressed section and for the section
/// itself while its row is open, the compressed badge on a compressed section,
/// and the problem icon for a wrong checksum or a section that did not
/// decompress. Once the tree's protected ranges have been read, the Boot Guard
/// background, the partly-protected badge, the badge on what holds a list of
/// ranges, and a protected range whose hash does not match
/// (`UEFI/BOOT_GUARD_PROTECTED_RANGES.md` §9.3).
public enum UEFITreeMarks {
    /// Every mark this tree draws — what its legend lists.
    public static let legendMarks: [ToolRowMark] = [
        .protectedIBB, .protectedFirmware, .decompressed, .error, .caution,
        .codeAnalysis, .compressed, .compressedUndecoded, .holdsChecks,
        .partlyProtected, .encoded, .decoded
    ]

    /// - Parameters:
    ///   - badChecksums: the node's checksum fields the last pass found wrong.
    ///   - isOpen: the node's row is open in the outline — state of the view,
    ///     not of the tree, which keeps a branch it has read after the row shuts.
    ///   - reader: the bytes of the node's space, for the marks read off them —
    ///     whether a LENV block is stored encoded. Without it those are left off.
    ///   - code: how far the review of this image node's stored code
    ///     analysis has got; nil when none is stored (`Design/CODE_PANEL_PLAN.md`).
    ///   - codeModule: the row is the FFS file of analysed modules — the
    ///     least reviewed of them (`codeModule(_:analyzed:in:)`), open or shut.
    ///   - origin: whose code the module is (`origin(of:origins:analyzed:in:)`);
    ///     drawn only on a module's file.
    public static func marks(
        for node: UEFINode,
        in image: UEFIImage,
        badChecksums: Set<UEFIChecksumField> = [],
        isOpen: Bool = false,
        reader: ImageReader? = nil,
        code: ToolRowMarks.CodeReadiness? = nil,
        codeModule: ToolRowMarks.CodeReadiness? = nil,
        origin: ModuleOrigin? = nil,
        moduleInfo: Bool = false,
        in language: AppLanguage
    ) -> ToolRowMarks {
        var errors: [String] = []
        var cautions: [String] = []
        if !badChecksums.isEmpty {
            errors.append(checksumText(badChecksums, in: language))
        }

        var roles: [ToolRowMarks.Role] = []
        var opens = false
        if let compression = node.compression {
            // Opened, or still closed and openable. A section that decodes and
            // is neither did not decompress — unless it had no body to try.
            let open = node.isExpandable || node.children.contains { $0.space != node.space }
            let failed = compression.decodes && !open && !node.body.isEmpty
            roles.append(.compressed(algorithm: compression.algorithm,
                                     decoded: compression.decodes && !failed))
            // The rail starts here while the row is open on what came out of
            // the section, so the reader sees the section and its subtree as one
            // bracket. Shut, or with nothing decompressed under it, there is
            // nothing to tie it to.
            opens = isOpen && node.children.contains { $0.space != node.space }
            if failed {
                cautions.append(decompressionFailure(of: node, in: image)
                    ?? L("%1$@ data did not decompress", in: language, compression.algorithm))
            }
        }

        if let holds = holdsChecks(node, in: language) {
            roles.append(.holdsChecks(holds))
        }
        if let reader, let encoded = UEFILenovoDMIDetail.encodingRole(of: node, reader: reader, in: language) {
            roles.append(encoded)
        }
        var protection: ToolRowMarks.Protection?
        if let ranges = image.protectedRanges {
            switch ranges.protection(of: node, in: image) {
            case .ibb: protection = .ibb
            case .protected: protection = .firmware
            // Tinting a region for bytes it mostly is not would say the wrong
            // thing; the badge says "some of this" (ROW_MARKS.md §2).
            case .partial: roles.append(.partlyProtected)
            case nil: break
            }
            let hashes = hashProblems(of: node, in: image, ranges: ranges, in: language)
            errors += hashes.errors
            cautions += hashes.cautions
        }

        // The badge the reader can act on leads. An image node normally wears
        // no other role badge, so this only matters if a future mark joins one.
        if let code {
            roles.insert(.codeAnalysis(code), at: 0)
        } else if let codeModule {
            // Only a module's own rows wear a circle — its file and its
            // image's section; a row that holds modules further in, a volume
            // or a compressed section, wears none, shut or open.
            roles.insert(.codeAnalysisModule(codeModule), at: 0)
        }

        return ToolRowMarks(
            protection: protection,
            decompressedFrom: decompressedFrom(node, in: image, in: language),
            opensDecompressed: opens,
            problem: .worst(errors: errors, cautions: cautions),
            roles: roles,
            origin: codeModule != nil ? origin : nil,
            // An EC image's row is its module's own row: its (i) says what
            // the image is, read from its bytes, analysed or not.
            moduleInfo: codeModule != nil && moduleInfo || UEFICodeCandidates.isECImage(node)
        )
    }

    /// The row that stands for an analysed image's module: its FFS file,
    /// the nearest file above the image. Nil for an image no file holds.
    public static func moduleFile(of image: NodeID, in tree: UEFIImage) -> NodeID? {
        var path = image.path
        while !path.isEmpty {
            path.removeLast()
            let id = NodeID(path)
            if tree.node(id)?.kind == .file { return id }
        }
        return nil
    }

    /// The badge a module's own file wears — the nearest file above an
    /// analysed image — open or shut: the file is the module, and opening it
    /// to read its sections does not make it less so. The least reviewed of
    /// its modules, should it hold more than one image.
    public static func codeModule(_ node: UEFINode, analyzed: [NodeID: ToolRowMarks.CodeReadiness],
                                  in tree: UEFIImage) -> ToolRowMarks.CodeReadiness? {
        guard node.kind == .file else { return nil }
        let path = node.id.path
        return analyzed.filter { $0.key.path.count > path.count && $0.key.path.starts(with: path)
            && moduleFile(of: $0.key, in: tree) == node.id }.values.min()
    }

    /// The origin a row shows: only the module's own file shows it, open or
    /// shut — the one every analysed image whose module the file is shares.
    /// The image's row, and the rows that hold several modules, show none.
    /// The image whose summary a module's file shows behind its (i): the
    /// file's own analysed image whose description has one, the first by its
    /// place should the file hold more. Nil on any other row.
    public static func summaryImage(of node: UEFINode, described: Set<NodeID>, in tree: UEFIImage) -> NodeID? {
        guard node.kind == .file else { return nil }
        return described.filter { moduleFile(of: $0, in: tree) == node.id }
            .min { $0.path.lexicographicallyPrecedes($1.path) }
    }

    /// What a module's file shows of its analysed images, for every such
    /// file at once: `codeModule`, `origin` and `summaryImage` give the same
    /// answers one row at a time, each by going through every analysed image.
    public struct ModuleFileMarks: Equatable {
        public var codeModule: ToolRowMarks.CodeReadiness?
        public var origin: ModuleOrigin?
        public var summaryImage: NodeID?
    }

    /// `ModuleFileMarks` for every file that is an analysed image's module,
    /// worked out once for the tree rather than for each row it draws.
    public static func moduleFileMarks(analyzed: [NodeID: ToolRowMarks.CodeReadiness],
                                       origins: [NodeID: ModuleOrigin], described: Set<NodeID>,
                                       in tree: UEFIImage) -> [NodeID: ModuleFileMarks] {
        var analyzedOf: [NodeID: [NodeID]] = [:]
        for image in analyzed.keys {
            if let file = moduleFile(of: image, in: tree) { analyzedOf[file, default: []].append(image) }
        }
        var describedOf: [NodeID: [NodeID]] = [:]
        for image in described {
            if let file = moduleFile(of: image, in: tree) { describedOf[file, default: []].append(image) }
        }
        var marks: [NodeID: ModuleFileMarks] = [:]
        for file in Set(analyzedOf.keys).union(describedOf.keys) {
            let own = analyzedOf[file] ?? []
            let found = Set(own.map { origins[$0] })
            marks[file] = ModuleFileMarks(
                codeModule: own.compactMap { analyzed[$0] }.min(),
                origin: found.count == 1 ? found.first ?? nil : nil,
                summaryImage: describedOf[file]?.min { $0.path.lexicographicallyPrecedes($1.path) })
        }
        return marks
    }

    public static func origin(of node: UEFINode, origins: [NodeID: ModuleOrigin],
                              analyzed: Set<NodeID>, in tree: UEFIImage) -> ModuleOrigin? {
        guard node.kind == .file else { return nil }
        let own = analyzed.filter { moduleFile(of: $0, in: tree) == node.id }
        let found = Set(own.map { origins[$0] })
        guard found.count == 1, let only = found.first else { return nil }
        return only
    }

    /// Which of a node's checksums is wrong, since "invalid" alone leaves the
    /// reader to open the detail to find out.
    public static func checksumText(_ fields: Set<UEFIChecksumField>, in language: AppLanguage) -> String {
        let names = fields.map { $0.label.text(in: language) }.sorted()
        return names.count == 1
            ? L("Invalid %1$@ checksum", in: language, names[0])
            : L("Invalid checksums: %1$@", in: language, names.joined(separator: ", "))
    }

    /// The words on the badge of a node that holds a list of protected ranges
    /// — nil for every other node.
    public static func holdsChecks(_ node: UEFINode, in language: AppLanguage) -> String? {
        guard node.space == .file else { return nil }
        switch node.kind {
        case .file where node.guid == KnownGUIDs.amiHashFile:
            return L("Holds the AMI vendor hash table: ranges the firmware checks at boot", in: language)
        case .file where node.guid == KnownGUIDs.phoenixHashFile:
            return L("Holds the Phoenix vendor hash table: ranges the firmware checks at boot", in: language)
        case .flashDeviceMapStore:
            return L("Holds the Insyde flash device map: ranges the firmware checks at boot", in: language)
        default:
            return nil
        }
    }

    /// A protected range whose hash does not check out, on the node it starts
    /// at and on the node holding the list that names it (§6.2). An IBB that
    /// does not match is a caution, not an error: the reference implementation
    /// never makes that comparison, and until it is confirmed against boards
    /// known to boot it is not a verdict (§6.1).
    private static func hashProblems(
        of node: UEFINode, in image: UEFIImage, ranges: ProtectedRanges, in language: AppLanguage
    ) -> (errors: [String], cautions: [String]) {
        guard let fileRange = node.fileRange, !fileRange.isEmpty else { return ([], []) }
        let holdsList = holdsChecks(node, in: language) != nil
        var errors: [String] = []
        var cautions: [String] = []
        for range in ranges.ranges {
            let startsHere = range.range.map {
                $0.lowerBound == fileRange.lowerBound && fileRange.upperBound <= $0.upperBound
            } ?? false
            let namesIt = holdsList && fileRange.contains(range.source.lowerBound)
            guard startsHere || namesIt else { continue }
            switch range.verdict {
            case .mismatch:
                let text = L("%1$@%2$@ does not match its hash", in: language, range.kind.name, at(range))
                if range.kind.isIBB { cautions.append(text) } else { errors.append(text) }
            case .unsupported(let algorithm):
                cautions.append(L("%1$@%2$@ could not be checked: %3$@ is not computed here", in: language,
                                  range.kind.name, at(range), TCGHash.name(algorithm)))
            case .matches, .unchecked:
                break
            }
        }
        return (unique(errors), unique(cautions))
    }

    private static func at(_ range: ProtectedRange) -> String {
        range.range.map { " at " + $0.lowerBound.hexNumber } ?? ""
    }

    private static func unique(_ lines: [String]) -> [String] {
        var seen: Set<String> = []
        return lines.filter { seen.insert($0).inserted }
    }

    /// The rail's words: which section the node's bytes came out of.
    private static func decompressedFrom(_ node: UEFINode, in image: UEFIImage, in language: AppLanguage) -> String? {
        guard case .decompressed(let chain) = node.space, let outermost = chain.first else {
            return nil
        }
        let section = image.innermostNode(containing: outermost)
            .flatMap { $0.header.lowerBound == outermost ? $0.name : nil }
            ?? L("a compressed section", in: language)
        let hex = outermost.hexNumber
        var text = L("Decompressed from %1$@ at %2$@", in: language, section, hex)
        if chain.count > 1 { text = L("%1$@, %2$@ compressed sections deep", in: language, text, chain.count) }
        return text
    }

    /// What the parse said when this section did not decompress, found where
    /// the parse put it: at the section in the file, or inside the buffer the
    /// section itself sits in.
    private static func decompressionFailure(of node: UEFINode, in image: UEFIImage) -> String? {
        image.diagnostics.first { diagnostic in
            switch diagnostic.kind {
            case .decompressionFailed, .decompressedTooLarge: break
            default: return false
            }
            if node.space == .file {
                return diagnostic.inside == nil && diagnostic.offset == node.header.lowerBound
            }
            return diagnostic.inside == .init(space: node.space, offset: node.header.lowerBound)
        }?.message
    }
}
