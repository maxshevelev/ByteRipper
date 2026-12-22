import Foundation
import LocalizedText

/// `EFI_FFS_FILE_HEADER` and its variants (§5).
enum FFS {
    static let headerSize: UInt64 = 0x18
    /// FFSv3 large file.
    static let largeHeaderSize: UInt64 = 0x20
    /// Lenovo's large file in an FFSv2 Revision 2 volume — not in any
    /// specification, and in plenty of laptops.
    static let lenovoHeaderSize: UInt64 = 0x1C

    /// The same bit means different things depending on the *volume's*
    /// revision, not the file's (§5.3), which is the trap in this structure.
    static let tailPresent: UInt8 = 0x01   // volume revision 1
    static let largeFile: UInt8 = 0x01     // FFSv3, and Lenovo in FFSv2 rev 2
    static let fixed: UInt8 = 0x04
    static let checksumBit: UInt8 = 0x40

    /// What the body checksum field holds when the file does not have one.
    static let fixedChecksum: UInt8 = 0x5A    // volume revision 1
    static let fixedChecksum2: UInt8 = 0xAA   // revision 2

    static let padType: UInt8 = 0xF0
    /// `RECOVERY_STARTUP_AP_DATA_X86_128K`: what EDK2's GenFv writes into the
    /// pad file in front of the Volume Top File — `jmp far F000:FFD0`, then
    /// zeros and two bytes the reference matches as written.
    static let startupApDataX86_128K: [UInt8] = [
        0xEA, 0xD0, 0xFF, 0x00, 0xF0, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x27, 0x2D,
    ]
    static let rawType: UInt8 = 0x01
    /// `EFI_FV_FILETYPE_ALL`: never a file's real type, and read the way a raw
    /// file is where it turns up.
    static let allType: UInt8 = 0x00

    /// The files whose body is an AMI NVAR store (§9): the store itself, and
    /// the two sets of defaults the firmware falls back to.
    /// AMI's ROM holes: files whose place in the flash is fixed and whose
    /// body is the vendor's, not structure (`AMI_ROM_HOLE_FILE_GUID_0..15`).
    static func isRomHole(_ guid: EFIGUID) -> Bool {
        let bytes = guid.bytes
        // 05CA01FC-0FC1-11DC-9011-00173153EBA8 up to 05CA020B-…: the first
        // dword counts, the rest is the same.
        let first = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
        return (0x05CA_01FC...0x05CA_020B).contains(first)
            && Array(bytes[4...]) == Array(romHoleTail)
    }
    private static let romHoleTail = KnownGUIDs.guid("05CA01FC-0FC1-11DC-9011-00173153EBA8").bytes[4...]

    static func holdsNvarStore(_ guid: EFIGUID, type: UInt8) -> Bool {
        (type == rawType || type == allType)
            && (guid == NvramGuids.nvramNvarStoreFileGuid
                || guid == NvramGuids.nvramNvarPeiExternalDefaultsFileGuid
                || guid == NvramGuids.nvramNvarBbDefaultsFileGuid)
    }
    /// In the file's *state* byte, not its attributes (§5.5).
    static let erasePolarity: UInt8 = 0x80

    /// Every file's body is a run of sections except these two, which are the
    /// bytes they say they are (§6).
    static func hasSections(_ type: UInt8) -> Bool {
        type != rawType && type != padType
    }
}

/// What a file's state byte says (§5.5).
public enum FileState {
    static let headerValid: UInt8 = 0x02
    static let headerInvalid: UInt8 = 0x20

    /// Whether the state marks the file's header as not to be trusted — not
    /// marked valid, or marked invalid — read under the volume's erase
    /// polarity *and* under the file's own polarity bit. A file marked so owes
    /// no checksum: the firmware does not take its header, and a sum over it
    /// says nothing. Under one reading only it is a file written under the
    /// other polarity, which `1.bin` has one of, valid the other way round, so
    /// its checksums are still checked. Nil for the volume's polarity when the
    /// file is read without its volume.
    public static func marksHeaderInvalid(_ state: UInt8, volumeErasePolarity: Bool?) -> Bool {
        func invalid(_ logical: UInt8) -> Bool {
            logical & headerInvalid != 0 || logical & headerValid == 0
        }
        // Under an erase polarity of 1 a bit is set by clearing it, so the
        // byte reads inverted.
        func logical(_ polarity: Bool) -> UInt8 { polarity ? ~state : state }
        let own = invalid(logical(state & FFS.erasePolarity != 0))
        guard let volumeErasePolarity else { return own }
        return own && invalid(logical(volumeErasePolarity))
    }

    /// A volume's erase polarity, from its header's attributes (§3.5); nil
    /// for a node that is not a volume or a header that does not read.
    public static func erasePolarity(ofVolume volume: UEFINode, in reader: ImageReader) -> Bool? {
        guard volume.kind == .volume,
              let attributes = reader.uint32(at: volume.header.lowerBound + 0x2C)
        else { return nil }
        return attributes & FV.erasePolarity != 0
    }
}

extension Parser {
    struct ParsedFile {
        var node: UEFINode
        /// Header through tail, before the walk aligns to the next file.
        var size: UInt64
    }

    /// One FFS file. Nil means the volume's body cannot be walked past this
    /// point — a size of zero or a header that does not fit — and the caller
    /// stops rather than looping on the same offset (§11).
    func parseFile(
        at offset: UInt64,
        limit: UInt64,
        ffsVersion: Int,
        volumeRevision: UInt8,
        volumeErasePolarity: Bool? = nil,
        depth: Int
    ) -> ParsedFile? {
        guard let name = reader.guid(at: offset),
              let headerChecksum = reader.uint8(at: offset + 0x10),
              let bodyChecksum = reader.uint8(at: offset + 0x11),
              let type = reader.uint8(at: offset + 0x12),
              let attributes = reader.uint8(at: offset + 0x13),
              let shortSize = reader.uint24(at: offset + 0x14),
              let state = reader.uint8(at: offset + 0x17)
        else {
            note(.truncated(.fileHeader), at: offset)
            return nil
        }

        let (headerSize, size) = fileSize(
            at: offset,
            shortSize: shortSize,
            attributes: attributes,
            ffsVersion: ffsVersion,
            volumeRevision: volumeRevision
        )
        guard let size else {
            note(.truncated(.fileHeader), at: offset + 0x18)
            return nil
        }
        guard size != 0 else {
            note(.zeroSize(.fileHeader), at: offset + 0x14)
            return nil
        }
        guard size >= headerSize else {
            note(.sizeMismatch(.fileHeader, stored: size, computed: headerSize), at: offset + 0x14)
            return nil
        }

        var end = offset + size
        if end > limit {
            note(.truncated(.fileBody), at: offset + 0x14)
            end = limit
            guard end - offset >= headerSize else { return nil }
        }

        // FFSv1 keeps two bytes of tail after the body, and nothing else does.
        let tailSize: UInt64 =
            volumeRevision == 1 && attributes & FFS.tailPresent != 0 && end - offset > headerSize
            ? 2 : 0
        let body = (offset + headerSize)..<(end - tailSize)
        let tail = (end - tailSize)..<end

        // A file its own state marks invalid is reported as that, and its
        // checksums are not held against it (§5.5).
        if FileState.marksHeaderInvalid(state, volumeErasePolarity: volumeErasePolarity) {
            note(.fileHeaderMarkedInvalid(state: state), at: offset + 0x17)
        } else {
            verifyFileChecksums(
                at: offset,
                headerSize: headerSize,
                body: body,
                headerChecksum: headerChecksum,
                bodyChecksum: bodyChecksum,
                attributes: attributes,
                volumeRevision: volumeRevision
            )
        }
        if type > 0x0F && type != FFS.padType {
            note(.unknownType(.fileHeader, type), at: offset + 0x12)
        }

        // A file's erase polarity is its own, taken from its state byte rather
        // than from the volume, so that a volume holding files written under
        // both polarities still reads (§5.5).
        let emptyByte: UInt8 = state & FFS.erasePolarity != 0 ? 0xFF : 0x00
        var children: [UEFINode] = []
        var isRomHole = false
        if FFS.holdsNvarStore(name, type: type), !body.isEmpty {
            // The body is the store, with no header of its own; when it does
            // not read as one, the file stays a leaf and the parse says why.
            children = parseNvarStore(body, emptyByte: emptyByte, probe: false, depth: depth + 1) ?? []
        } else if type == FFS.rawType || type == FFS.allType, !body.isEmpty {
            // A raw file's body is whatever its owner put there, read the way
            // the reference reads it (`parseFileBody`): an AMI ROM hole is the
            // vendor's and stays whole, and fixed; a Phoenix hash file is read
            // by the protected ranges; anything else is sections when it reads
            // as sections, and otherwise a raw area — which is where volumes,
            // microcode and the rest are found inside one.
            if FFS.isRomHole(name) {
                isRomHole = true
            } else if name != KnownGUIDs.phoenixHashFile {
                if readsAsSectionRun(body, ffsVersion: ffsVersion) {
                    children = walkSections(
                        body, ffsVersion: ffsVersion, emptyByte: emptyByte, depth: depth + 1, fileGuid: name
                    )
                } else {
                    // A raw area with nothing in it leaves the file a leaf, as
                    // the reference leaves it: one padding row the size of the
                    // body would say nothing the file's own row does not.
                    let found = scanRawArea(body, emptyByte: emptyByte, depth: depth + 1)
                    children = found.contains { $0.kind != .padding || !$0.children.isEmpty } ? found : []
                }
            }
        } else if FFS.hasSections(type), !body.isEmpty {
            children = walkSections(
                body, ffsVersion: ffsVersion, emptyByte: emptyByte, depth: depth + 1, fileGuid: name
            )
        } else if type == FFS.padType, !body.isEmpty {
            children = padFileBody(body, emptyByte: emptyByte)
        }

        let node = UEFINode(
            kind: .file,
            subtype: type,
            // A pad file's GUID is filler — all ones, as a rule — and names
            // nothing, so the file is called what it is.
            name: type == FFS.padType ? "Padding file"
                : KnownGUIDs.name(of: name) ?? userInterfaceName(in: children) ?? FFS.typeName(type),
            guid: name,
            header: offset..<(offset + headerSize),
            body: body,
            tail: tail,
            isFixed: attributes & FFS.fixed != 0 || isRomHole,
            children: children
        )
        return ParsedFile(node: node, size: end - offset)
    }

    /// A pad file's body, the way UEFITool's `parsePadFileBody` reads it: an
    /// erased body is nothing; otherwise the erased bytes up to the first
    /// written one — rounded down to eight, and only when there are eight —
    /// are free space, and the rest is either the Startup AP data or data that
    /// has no business in a pad file, which is reported.
    private func padFileBody(_ body: Range<UInt64>, emptyByte: UInt8) -> [UEFINode] {
        guard let firstWritten = reader.firstOffset(in: body, notEqualTo: emptyByte) else { return [] }
        var dataStart = body.lowerBound
        var nodes: [UEFINode] = []
        let leading = firstWritten - body.lowerBound
        if leading >= 8 {
            dataStart = body.lowerBound + leading / 8 * 8
            nodes.append(UEFINode(
                kind: .freeSpace, named: L("Free space"),
                range: body.lowerBound..<dataStart, isErased: true
            ))
        }
        let data = dataStart..<body.upperBound
        let signature = FFS.startupApDataX86_128K
        if reader.bytes(at: dataStart, count: UInt64(signature.count)) == signature {
            nodes.append(UEFINode(
                kind: .startupApData,
                subtype: UEFITypes.Sub.x86128kStartupApDataEntry,
                name: "Startup AP data",
                header: dataStart..<dataStart,
                body: data,
                isFixed: true
            ))
        } else {
            note(.nonUEFIDataInPadFile, at: dataStart)
            // A vendor that keeps a Boot Guard manifest or the FIT itself in
            // a pad file gets it named, under the row the reference shows.
            // The data is one padding row, and what the FIT names in it are
            // that row's rows — which become the Non-UEFI data's own.
            let pieces = readingFITComponents(
                padding(from: data.lowerBound, to: data.upperBound, emptyByte: emptyByte), emptyByte: emptyByte
            ).first?.children ?? []
            nodes.append(UEFINode(
                kind: .padding,
                named: L("Non-UEFI data"),
                header: dataStart..<dataStart,
                body: data,
                children: pieces.contains { $0.kind == .fitComponent } ? pieces : []
            ))
        }
        return nodes
    }

    /// The name a person gave the file, if one of its sections carries one.
    /// Worth going looking for: it is the only readable name most files have,
    /// and without it a volume is three hundred rows of GUIDs.
    private func userInterfaceName(in sections: [UEFINode]) -> String? {
        for section in sections where section.kind == .section {
            if section.subtype == Section.userInterface,
               let text = ucs2String(in: section.body) {
                return text
            }
            if let nested = userInterfaceName(in: section.children) {
                return nested
            }
        }
        return nil
    }

    /// The size the file header at `offset` declares, header included; nil
    /// when the header is not all there to say it.
    func declaredFileSize(at offset: UInt64, ffsVersion: Int, volumeRevision: UInt8) -> UInt64? {
        guard let attributes = reader.uint8(at: offset + 0x13),
              let shortSize = reader.uint24(at: offset + 0x14)
        else { return nil }
        return fileSize(at: offset, shortSize: shortSize, attributes: attributes,
                        ffsVersion: ffsVersion, volumeRevision: volumeRevision).size
    }

    /// §5.2, where the header's own size depends on a bit whose meaning depends
    /// on the volume. Nil size means the extended field is off the end of the
    /// image.
    private func fileSize(
        at offset: UInt64,
        shortSize: UInt32,
        attributes: UInt8,
        ffsVersion: Int,
        volumeRevision: UInt8
    ) -> (headerSize: UInt64, size: UInt64?) {
        let isLarge = attributes & FFS.largeFile != 0
        if ffsVersion == 3 && isLarge {
            return (FFS.largeHeaderSize, reader.uint64(at: offset + 0x18))
        }
        if ffsVersion == 2 && volumeRevision == 2 && isLarge {
            return (FFS.lenovoHeaderSize, reader.uint32(at: offset + 0x18).map(UInt64.init))
        }
        return (FFS.headerSize, UInt64(shortSize))
    }

    /// The header sum leaves out the two checksum bytes and the state byte,
    /// because those are written after it is computed and changed again every
    /// time the file is marked (§5.4).
    private func verifyFileChecksums(
        at offset: UInt64,
        headerSize: UInt64,
        body: Range<UInt64>,
        headerChecksum: UInt8,
        bodyChecksum: UInt8,
        attributes: UInt8,
        volumeRevision: UInt8
    ) {
        if let header = reader.bytes(at: offset, count: headerSize),
           let state = reader.uint8(at: offset + 0x17) {
            let sum = Checksums.sum8(header) &- headerChecksum &- bodyChecksum &- state
            let computed = 0 &- sum
            if computed != headerChecksum {
                note(
                    .checksumMismatch(
                        .fileHeader,
                        stored: UInt64(headerChecksum),
                        computed: UInt64(computed)
                    ),
                    at: offset + 0x10
                )
            }
        }

        guard !body.isEmpty else { return }
        let computed: UInt8
        if attributes & FFS.checksumBit != 0 {
            guard let sum = Checksums.sum8(of: body, in: reader) else { return }
            computed = 0 &- sum
        } else {
            computed = volumeRevision == 1 ? FFS.fixedChecksum : FFS.fixedChecksum2
        }
        if computed != bodyChecksum {
            note(
                .checksumMismatch(
                    .fileBody,
                    stored: UInt64(bodyChecksum),
                    computed: UInt64(computed)
                ),
                at: offset + 0x11
            )
        }
    }
}

extension UEFINode {
    /// An FFS file's type as the tree names it (`PEIM`, `Driver`, `PEI core`);
    /// nil for a node that is no file.
    public var fileTypeName: String? {
        guard kind == .file, let subtype else { return nil }
        return FFS.typeName(subtype)
    }
}

extension FFS {
    /// §5.6. Unknown codes keep their number, which is the only thing there is
    /// to say about a vendor type nobody documented.
    static func typeName(_ type: UInt8) -> String {
        switch type {
        case 0x01: return "Raw"
        case 0x02: return "Freeform"
        case 0x03: return "Security core"
        case 0x04: return "PEI core"
        case 0x05: return "DXE core"
        case 0x06: return "PEIM"
        case 0x07: return "Driver"
        case 0x08: return "Combined PEIM/driver"
        case 0x09: return "Application"
        case 0x0A: return "MM module"
        case 0x0B: return "Volume image"
        case 0x0C: return "Combined MM/DXE"
        case 0x0D: return "MM core"
        case 0x0E: return "MM standalone"
        case 0x0F: return "MM core standalone"
        case padType: return "Pad file"
        case 0xC0...0xDF: return "OEM file"
        case 0xE0...0xEF: return "Debug file"
        default: return String(format: "File type 0x%02X", type)
        }
    }
}
