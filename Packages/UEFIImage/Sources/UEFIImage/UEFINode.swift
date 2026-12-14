import Foundation
import LocalizedText

/// One element of a firmware image: a volume, a file, a section, a stretch of
/// padding (`Design/UEFI/UEFI_IMAGE_FORMAT.md`, "Рекомендуемая модель данных").
///
/// A node is *ranges of the image*, never bytes. Nothing here copies the file:
/// a 32 MiB image parses into a few thousand nodes holding three ranges each,
/// and anyone who wants the bytes reads them back through the same
/// `ImageReader`. That is also what keeps the model honest for an editor —
/// a node says where a structure is, so writing to it is writing to the file
/// rather than to a copy of it that has to be put back.
///
/// The ranges are in the node's `space`: the file for nearly everything, the
/// buffer a compressed section decompresses to for what was found inside one.
/// Ranges in two spaces are never compared, and anything that means "bytes of
/// the file" asks for `fileRange`, which a node inside has none of.
///
/// `header` / `body` / `tail` are contiguous and non-overlapping, and the split
/// is the whole shape of this format: almost every level is a header followed
/// by a body that the next level parses. `tail` is used only by FFSv1 files
/// with `FFS_ATTRIB_TAIL_PRESENT` and is empty everywhere else.
/// `Hashable` is fully synthesized, `==` and `hash` together. It once hashed
/// by `id` alone, because `NSOutlineView` was handed nodes as its items and a
/// node hashed through its whole subtree made every item lookup a stall. That
/// left a hash and an equality that disagreed about what "the same node" meant
/// — same `id`, different `children` — and an outline believing those were two
/// different items is exactly what closed a row again the moment its branch
/// arrived. The panel now hands the outline a row object per path
/// (`UEFITreeRow`), so a node is a plain value again and its two halves agree.
public struct UEFINode: Identifiable, Hashable, Sendable {
    /// Where the node sits in the tree. Stamped by `UEFIImage` once the tree is
    /// built, so the parser never has to carry a counter around.
    public var id: NodeID
    public var kind: UEFINodeKind
    /// The format's own type byte, read according to `kind`: an FFS file type
    /// for a file, a section type for a section. Untyped on purpose — these are
    /// one-byte codes with vendor ranges and unknown values, and turning an
    /// unknown code into a case would lose the number worth showing.
    public var subtype: UInt8?
    /// What to call it on screen. The parser fills in the best it has: a
    /// user-interface section's string, a known GUID's name, or the type.
    public var name: String
    /// The name in words, for a name the parser made up rather than read —
    /// "Free space", "LENV block 2": put into words in the language of
    /// whoever shows it, while `name` keeps it in English.
    public var nameText: LocalizedText?
    /// A volume's file system, a file's name, a section's definition GUID.
    public var guid: EFIGUID?

    public var header: Range<UInt64>
    public var body: Range<UInt64>
    public var tail: Range<UInt64>

    /// Cannot be moved when the image is rebuilt (§11): the VTF, whatever FIT
    /// points at, anything a Boot Guard range covers, a file marked
    /// `FFS_ATTRIB_FIXED`.
    public var isFixed: Bool
    /// Which bytes `header`, `body` and `tail` are in (`ByteSpace`).
    public var space: ByteSpace
    /// For a section whose body is compressed: the algorithm, and whether this
    /// parser opens it. Nil for everything else.
    public var compression: SectionCompression?
    /// Lies inside a compressed container, so its absolute address means
    /// nothing — the decompressor puts it wherever it likes. Every address
    /// check skips these.
    public var isCompressed: Bool { space != .file }
    /// Nothing but the erase byte: free space, or padding that was never used.
    public var isErased: Bool
    /// True when this container's children have not been computed yet but
    /// *could be non-empty if they were* — a volume whose files nobody has
    /// asked for, a raw-area region nobody has scanned. It is what draws the
    /// disclosure triangle in an outline view, and it goes false the moment
    /// the children are materialized, whether or not any turned up.
    public var isExpandable: Bool = false
    /// The parser's own recursion depth for this node's children, recorded
    /// where the node was left closed so that expanding it later lands at the
    /// same depth an all-at-once parse would have reached (§11's limit is
    /// measured in parser recursions, and the tree's path depth is not the
    /// same number — an Intel image's root and its regions cost a path level
    /// each and no recursion at all). Meaningless on a node that is not
    /// `isExpandable`.
    public var childDepth: Int = 0
    /// For a block named after the one EC image at its start (`ECImage`):
    /// how long that image is, which the panel puts in the name beside it.
    /// Nil everywhere else.
    public var namedImageLength: UInt64?

    public var children: [UEFINode]

    public init(
        id: NodeID = .root,
        kind: UEFINodeKind,
        subtype: UInt8? = nil,
        name: String,
        guid: EFIGUID? = nil,
        header: Range<UInt64>,
        body: Range<UInt64>,
        tail: Range<UInt64>? = nil,
        isFixed: Bool = false,
        space: ByteSpace = .file,
        compression: SectionCompression? = nil,
        isErased: Bool = false,
        isExpandable: Bool = false,
        childDepth: Int = 0,
        children: [UEFINode] = []
    ) {
        self.id = id
        self.kind = kind
        self.subtype = subtype
        self.name = name
        self.guid = guid
        self.header = header
        self.body = body
        self.tail = tail ?? (body.upperBound..<body.upperBound)
        self.isFixed = isFixed
        self.space = space
        self.compression = compression
        self.isErased = isErased
        self.isExpandable = isExpandable
        self.childDepth = childDepth
        self.children = children
    }

    /// A node with a name the parser made up: `name` is it in English.
    public init(
        id: NodeID = .root,
        kind: UEFINodeKind,
        subtype: UInt8? = nil,
        named text: LocalizedText,
        guid: EFIGUID? = nil,
        header: Range<UInt64>,
        body: Range<UInt64>,
        tail: Range<UInt64>? = nil,
        isFixed: Bool = false,
        space: ByteSpace = .file,
        compression: SectionCompression? = nil,
        isErased: Bool = false,
        isExpandable: Bool = false,
        childDepth: Int = 0,
        children: [UEFINode] = []
    ) {
        self.init(id: id, kind: kind, subtype: subtype, name: text.text(in: .english), guid: guid,
                  header: header, body: body, tail: tail, isFixed: isFixed, space: space,
                  compression: compression, isErased: isErased, isExpandable: isExpandable,
                  childDepth: childDepth, children: children)
        nameText = text
    }

    /// The same, with no header of its own.
    public init(kind: UEFINodeKind, named text: LocalizedText, range: Range<UInt64>, isErased: Bool = false) {
        self.init(kind: kind, named: text, header: range.lowerBound..<range.lowerBound, body: range,
                  isErased: isErased)
    }

    /// The name in `language`.
    public func displayName(in language: AppLanguage) -> String {
        nameText?.text(in: language) ?? name
    }

    /// A node with no header of its own — padding, free space, data nobody
    /// claimed. All body.
    public init(
        kind: UEFINodeKind,
        name: String,
        range: Range<UInt64>,
        isErased: Bool = false
    ) {
        self.init(
            kind: kind,
            name: name,
            header: range.lowerBound..<range.lowerBound,
            body: range,
            isErased: isErased
        )
    }

    /// Everything the node covers, header through tail.
    public var range: Range<UInt64> {
        let end = max(header.upperBound, max(body.upperBound, tail.upperBound))
        return header.lowerBound..<max(header.lowerBound, end)
    }

    /// Everything the node covers, as bytes of the file — nil for a node inside
    /// a compressed section, whose ranges are into a buffer. What looks a node
    /// up by a file offset, draws it over the dump or writes to it asks for
    /// this, and so has to say what it does with a node that has none.
    public var fileRange: Range<UInt64>? {
        space == .file ? range : nil
    }

    /// This node and all of its descendants, outermost first — the order a
    /// reader meets them in.
    public var flattened: [UEFINode] {
        [self] + children.flatMap(\.flattened)
    }

}

/// What a compressed section says about its body: the algorithm, by the name a
/// panel shows, and whether this parser decodes it
/// (`Design/UEFI/COMPRESSED_SECTIONS.md`). A section that decodes but has
/// neither children nor anything left to open did not decompress.
public struct SectionCompression: Hashable, Sendable {
    public var algorithm: String
    public var decodes: Bool

    public init(algorithm: String, decodes: Bool) {
        self.algorithm = algorithm
        self.decodes = decodes
    }
}

/// What an element *is*. No associated values: the fields behind each kind stay
/// in the image, where a consumer that wants `Attributes` can read them through
/// the reader it already has. What the tree carries is the structure — which is
/// the part that costs a parse to work out.
public enum UEFINodeKind: String, Equatable, Sendable, CaseIterable, Codable {
    case capsule
    /// The whole of an Intel flash image: a descriptor and the regions it maps,
    /// under one root the way UEFITool shows it (§2.2). Its body is the whole
    /// image and its children are the descriptor and regions laid out in it.
    case intelImage
    /// The fallback root of a file that is neither a capsule nor an Intel
    /// descriptor image: whatever the scan found, grouped under one Image node
    /// the way UEFITool always shows one (§4). Same `Image` type as
    /// `.intelImage`, told apart by subtype — an empty header and a body that is
    /// the whole range, with the raw-area scan as children.
    case uefiImage
    case flashDescriptor
    case region
    case volume
    case file
    case section
    case microcode
    /// The stores an NVRAM volume body is read as (§9). Each is a distinct kind
    /// because the tree's Type column is keyed by kind and no byte on the node
    /// says which store it is — the parser matched a signature to know.
    case vssStore
    case vss2Store
    case ftwStore
    case fdcStore
    case sysFStore
    case flashMapStore
    case evsaStore
    case cmdbStore
    case slicData
    /// A variable or entry inside one of those stores.
    case vssEntry
    case sysFEntry
    case evsaEntry
    case flashMapEntry
    /// An AMI NVAR entry (§9). Not under a store node of its own: an NVAR
    /// store has no header, and its entries sit straight under the file or
    /// raw section whose body it is, the way UEFITool shows them.
    case nvarEntry
    /// The table of GUIDs at an NVAR store's end, which entries name by index.
    case nvarGuidStore
    /// A Dell DVAR store, found by the raw-area scan, and one of its entries
    /// (§9). An entry's name is its name id in hex and its GUID its
    /// namespace's, as the reference shows them.
    case dvarStore
    case dvarEntry
    /// An Insyde H2O Flash Device Map, found by the raw-area scan, and one of
    /// its entries — the ranges it names are protected
    /// (`BOOT_GUARD_PROTECTED_RANGES.md` §5.3).
    case flashDeviceMapStore
    case flashDeviceMapEntry
    /// A range a flash device map names that the raw-area scan had left as
    /// padding — the EC firmware, a password, the BIOS version table — named
    /// by its region type (`UEFI_IMAGE_FORMAT.md` §9). UEFITool shows these
    /// bytes as padding, and so does the Type column: the map, not anything
    /// in the bytes, says what they are.
    case flashDeviceMapRegion
    /// One embedded controller image among several in a block of EC
    /// firmware — padding, a map region, the descriptor's EC region — from
    /// its start to its last written byte (`UEFI_IMAGE_FORMAT.md` §9). Like a
    /// map region, it classifies as UEFITool's padding.
    case ecImage
    /// A part of an EC image the bytes say is there (`ECImage.ECPart`): the
    /// vectors, the signature, the code, the `.data` initializer, the erased
    /// space past the image, a chip read's run-time data. The subtype is the
    /// part's kind. Padding to UEFITool, as the image is.
    case ecImagePart
    /// One area of a chip read's run-time data (`ECRuntimeData`): the
    /// boot-retry counter, the host flags, the event log, the auto power-on
    /// byte, or written bytes no area explains. The subtype is the area's
    /// kind. Padding to UEFITool, as the part it is in is.
    case ecRuntimeArea
    /// A structure the FIT names — the table, the Startup ACM, a Boot Guard
    /// manifest — read out of padding (`UEFI_IMAGE_FORMAT.md` §9). The subtype
    /// is the FIT type that names it (`FITComponent.Kind`). Padding to
    /// UEFITool, as a map region is.
    case fitComponent
    /// A picture — JPEG, PNG, GIF or BMP — the raw-area scan found outside
    /// every volume, or the body of a raw section opens with
    /// (`UEFI_IMAGE_FORMAT.md` §9). The subtype is its `Picture.Format`; it is
    /// named by format and size in pixels, and is padding to UEFITool.
    case picture
    /// A sound — a WAV file — found where a file's body stops reading as
    /// sections (`UEFI_IMAGE_FORMAT.md` §9). Named by its sample rate and
    /// channels; padding to UEFITool, as a picture is.
    case sound
    /// An AMD microcode patch read out of padding (`UEFI_IMAGE_FORMAT.md`
    /// §7.2): no signature, a header whose fields all check out. Its own
    /// type to UEFITool, as Intel's is.
    case amdMicrocode
    /// HP's signature block read out of padding (`HPSignatureBlock`): two
    /// ranges, a signature and a payload naming the BIOS version. Padding to
    /// UEFITool, as a FIT structure is.
    case hpSignatureBlock
    /// AMI's GPNV store read out of padding (`GPNVRecord`) — ASUS's record
    /// of the machine: serial numbers, model, Windows key — and one record in
    /// it. Padding to UEFITool, as an HP signature block is.
    case gpnvStore
    case gpnvRecord
    /// Lenovo's store of the machine's identity (`LenovoDMIStore`): the
    /// `LDBG` change log and its entries, and the two `LENV` blocks — the
    /// subtype 1 on the one the firmware reads, 0 on the other — and their
    /// entries.
    /// Read in place of the map regions that declare them, or out of
    /// padding. Padding to UEFITool, as a GPNV store is.
    case lenovoDMIStore
    case ldbgLog
    case ldbgEntry
    case lenvBlock
    case lenvEntry
    /// The DMI area where Acer's firmware keeps the machine's identity
    /// (`AcerDMIStore`): an 8 KiB block of the system serial, the
    /// motherboard serial, the UUID, the model. Read out of the padding
    /// inside the BIOS
    /// region — no PDR, no fixed offset, found by its content. Padding to
    /// UEFITool, as a GPNV store is.
    case acerDMIStore
    /// The DMI area where Panasonic's firmware keeps the machine's identity
    /// (`PanasonicDMIStore`): a header naming the model, a directory, and the
    /// records it lists — the asset tag, a serial, the Windows product key
    /// among them — and one record, whose subtype is its ID. Read out of the
    /// padding inside the BIOS region, found by its content. Padding to
    /// UEFITool, as Acer's area is.
    case panasonicDMIStore
    case panasonicDMIRecord
    /// InsydeH2O's `$DMI` store (`InsydeDMIStore`), the values written over
    /// the firmware's SMBIOS tables — the serial numbers, the UUID, the
    /// model — and one record of it, named by the field it writes, whose
    /// subtype is the SMBIOS structure type. Read out of the padding inside the BIOS region, found
    /// by its content. Padding to UEFITool, as Panasonic's area is.
    case insydeDMIStore
    case insydeDMIRecord
    /// One value of a vendor's identity area kept as a field of the area's
    /// bytes (`DMIField`): under Acer's DMI area, under Panasonic's and its
    /// records, and under HP's `HP_MUD`
    /// entry. Its subtype is how the value is written. Padding to UEFITool,
    /// as the area is.
    case dmiField
    /// The AMD PSP's map read out of padding (`AMDFirmware`): the Embedded
    /// Firmware Structure, a directory — the subtype is its
    /// `AMDFirmware.DirectoryKind` — and a blob a directory lists, whose
    /// subtype is its type. Padding to UEFITool, as an HP signature block is.
    case amdEFS
    case amdDirectory
    case amdFirmwareEntry
    /// An AMI BIOS Guard update file at the top of the file
    /// (`BIOSGuardUpdate`, `UEFI_IMAGE_FORMAT.md` §1.2): its header with the
    /// table, and the blocks. Like a compressed section, what it holds is not
    /// its bytes but what they make — the BIOS region its blocks' data
    /// assembles to — so its children are in that space, one per entry of the
    /// table.
    case biosGuardUpdate
    /// One entry of that table — `FV_MAIN_WRAPPER`, `NVRAM` — as the stretch
    /// of the assembled region it covers, read as a raw area.
    case biosGuardEntry
    /// The x86 Startup AP data EDK2's GenFv writes into the pad file before
    /// the Volume Top File: a far jump the application processors start at.
    /// It is code at a fixed address, so it does not move.
    case startupApData
    /// Space between elements that belongs to no structure.
    case padding
    /// The unused tail of a volume's body (§5.8).
    case freeSpace
    /// Bytes inside a volume that are not an FFS file and not free space.
    case nonUEFIData
}

/// Where a node sits in the tree, as the path of child indices from the root.
///
/// Not an offset: two parses of the same image give the same paths, a path
/// survives being written down in a zone id, and it reads back as a route —
/// which is what a diagnostic about a node three levels down needs to say.
public struct NodeID: Hashable, Sendable, Codable, CustomStringConvertible {
    public var path: [Int]

    public init(_ path: [Int] = []) {
        self.path = path
    }

    /// The path a `description` names — what an analysis manifest carries as
    /// `source.node`, so a code badge can find the image without a scan.
    /// Nil for a text that is not `"root"` and not dot-separated indices.
    public init?(_ description: String) {
        guard description != "root" else {
            self.init()
            return
        }
        let parts = description.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var path: [Int] = []
        path.reserveCapacity(parts.count)
        for part in parts {
            guard let index = Int(part), index >= 0 else { return nil }
            path.append(index)
        }
        self.init(path)
    }

    public static let root = NodeID()

    public func child(_ index: Int) -> NodeID {
        NodeID(path + [index])
    }

    public var description: String {
        path.isEmpty ? "root" : path.map(String.init).joined(separator: ".")
    }
}
