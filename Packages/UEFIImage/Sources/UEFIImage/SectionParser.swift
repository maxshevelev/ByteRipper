import Foundation
import LocalizedText

/// `EFI_COMMON_SECTION_HEADER` and the section types (§6).
enum Section {
    static let headerSize: UInt64 = 4
    /// FFSv3 only: a size of `0xFFFFFF` means the real one follows in 32 bits.
    static let extendedHeaderSize: UInt64 = 8
    static let extendedSizeMarker: UInt32 = 0xFF_FFFF
    /// Sections sit on four-byte boundaries, where files sit on eight.
    static let alignment: UInt64 = 4

    static let compression: UInt8 = 0x01
    static let guidDefined: UInt8 = 0x02
    static let disposable: UInt8 = 0x03
    static let userInterface: UInt8 = 0x15
    static let firmwareVolumeImage: UInt8 = 0x17
    static let freeformSubtypeGUID: UInt8 = 0x18
    static let raw: UInt8 = 0x19

    /// `EFI_COMPRESSION_SECTION`, which follows the common header.
    static let compressionHeaderSize: UInt64 = 5
    static let notCompressed: UInt8 = 0x00

    /// `EFI_GUID_DEFINED_SECTION`: a GUID, a `DataOffset` and attributes.
    static let guidDefinedHeaderSize: UInt64 = 20

    /// What each type puts after the common header, as far as a probe needs
    /// to know (`parse*SectionHeader` in the reference): a section shorter
    /// than this is not the section its type says.
    static func typeHeaderSize(_ type: UInt8) -> UInt64 {
        switch type {
        case compression: return compressionHeaderSize
        case guidDefined: return guidDefinedHeaderSize
        case freeformSubtypeGUID: return 16
        case 0x14: return 2       // version: the build number
        case 0x20, 0xF0: return 4 // Insyde and Phoenix postcode
        default: return 0
        }
    }

    /// §6.1. A vendor type nobody documented keeps its number.
    static func typeName(_ type: UInt8) -> String {
        switch type {
        case compression: return "Compressed section"
        case guidDefined: return "GUID-defined section"
        case disposable: return "Disposable section"
        case 0x10: return "PE32 image"
        case 0x11: return "PIC image"
        case 0x12: return "TE image"
        case 0x13: return "DXE dependency"
        case 0x14: return "Version"
        case userInterface: return "Name"
        case 0x16: return "Compatibility16"
        case firmwareVolumeImage: return "Volume image"
        case freeformSubtypeGUID: return "Freeform subtype GUID"
        case raw: return "Raw"
        case 0x1B: return "PEI dependency"
        case 0x1C: return "MM dependency"
        case 0x20: return "Insyde postcode"
        case 0xF0: return "Phoenix postcode"
        default: return String(format: "Section type 0x%02X", type)
        }
    }

    static func isKnown(_ type: UInt8) -> Bool {
        // 0x1A is not a section type. The gap is the specification's, and a
        // range that papers over it would wave through the one value in here
        // that means something is wrong.
        (0x01...0x03).contains(type) || (0x10...0x19).contains(type)
            || type == 0x1B || type == 0x1C || type == 0x20 || type == 0xF0
    }
}

extension Parser {
    /// A file's body, read as the run of sections it is (§6).
    ///
    /// Encapsulating sections are where the tree stops being a list: a
    /// compression section holds sections, a volume image section holds a
    /// volume, and the volume holds files again. A compressed section says
    /// which algorithm it is, and one this package decodes grows children
    /// when its row is opened (`COMPRESSED_SECTIONS.md` §6.1); the others stay
    /// leaves.
    ///
    /// `fileGuid` is the file the sections belong to, when the walk knows it:
    /// a raw section means something different in some files (§9). A buffer
    /// decompressed from a section is walked without it.
    func walkSections(
        _ body: Range<UInt64>,
        ffsVersion: Int,
        emptyByte: UInt8,
        depth: Int,
        fileGuid: EFIGUID? = nil
    ) -> [UEFINode] {
        guard depth < limits.maxDepth else {
            note(.recursionLimit, at: body.lowerBound)
            return []
        }
        var nodes: [UEFINode] = []
        var offset = body.lowerBound

        while offset < body.upperBound {
            guard body.upperBound - offset >= Section.headerSize else {
                nodes += padding(from: offset, to: body.upperBound, emptyByte: emptyByte)
                break
            }
            guard let shortSize = reader.uint24(at: offset),
                  let type = reader.uint8(at: offset + 3)
            else {
                nodes += padding(from: offset, to: body.upperBound, emptyByte: emptyByte)
                break
            }

            var headerSize = Section.headerSize
            var size = UInt64(shortSize)
            if shortSize == Section.extendedSizeMarker && ffsVersion == 3 {
                guard let extended = reader.uint32(at: offset + 4) else {
                    note(.truncated(.sectionHeader), at: offset)
                    break
                }
                headerSize = Section.extendedHeaderSize
                size = UInt64(extended)
            }
            // A size of zero, one smaller than the header or one past what is
            // left is not a section: the rest of the body is data of some
            // other kind, said once, as the reference says it (§6).
            let end = offset + size
            guard size >= headerSize, size != 0, end <= body.upperBound else {
                nodes.append(nonUEFIData(from: offset, to: body.upperBound, emptyByte: emptyByte))
                break
            }

            nodes.append(parseSection(
                at: offset, end: end, headerSize: headerSize, type: type,
                ffsVersion: ffsVersion, emptyByte: emptyByte, depth: depth, fileGuid: fileGuid
            ))

            guard let next = alignUp(end - body.lowerBound, to: Section.alignment)
                .map({ body.lowerBound + $0 }), next > offset
            else { break }
            nodes += padding(from: end, to: min(next, body.upperBound), emptyByte: emptyByte)
            offset = next
        }
        return nodes
    }

    /// What is left of a body once it stops reading as sections: one row of
    /// Non-UEFI data, as UEFITool draws it. A sound it opens with — ASUS keeps
    /// its POST sound as a Freeform file's whole body — is a row inside it,
    /// beyond the reference, the way the FIT's structures are inside a pad
    /// file's.
    private func nonUEFIData(from start: UInt64, to end: UInt64, emptyByte: UInt8) -> UEFINode {
        note(.nonUEFIDataInSections, at: start)
        var children: [UEFINode] = []
        if let sound = parseSound(at: start, limit: end) {
            children = [sound] + padding(from: sound.body.upperBound, to: end, emptyByte: emptyByte)
        }
        return UEFINode(
            kind: .padding,
            named: L("Non-UEFI data"),
            header: start..<start,
            body: start..<end,
            children: children
        )
    }

    /// Whether `body` reads as a run of sections, the way the reference's
    /// probe asks before it reads a raw file's body as one: every section's
    /// size at least a header and within what is left, every type's own
    /// header there, a GUID-defined section's `DataOffset` inside it, and the
    /// next section four-aligned. Unknown types pass, as they do there. Reads
    /// and reports nothing — a raw file that is not sections is no defect.
    func readsAsSectionRun(_ body: Range<UInt64>, ffsVersion: Int) -> Bool {
        var offset = body.lowerBound
        while offset < body.upperBound {
            let remaining = body.upperBound - offset
            guard remaining >= Section.headerSize,
                  let shortSize = reader.uint24(at: offset),
                  let type = reader.uint8(at: offset + 3)
            else { return false }
            var headerSize = Section.headerSize
            var size = UInt64(shortSize)
            if ffsVersion == 3 && shortSize == Section.extendedSizeMarker {
                guard remaining >= Section.extendedHeaderSize,
                      let extended = reader.uint32(at: offset + 4)
                else { return false }
                headerSize = Section.extendedHeaderSize
                size = UInt64(extended)
            }
            guard size >= Section.headerSize, size <= remaining,
                  size >= headerSize + Section.typeHeaderSize(type)
            else { return false }
            if type == Section.guidDefined {
                guard let dataOffset = reader.uint16(at: offset + headerSize + 16),
                      UInt64(dataOffset) <= size
                else { return false }
            }
            guard let next = alignUp(offset + size - body.lowerBound, to: Section.alignment) else { return false }
            offset = body.lowerBound + next
        }
        return true
    }

    private func parseSection(
        at offset: UInt64,
        end: UInt64,
        headerSize: UInt64,
        type: UInt8,
        ffsVersion: Int,
        emptyByte: UInt8,
        depth: Int,
        fileGuid: EFIGUID?
    ) -> UEFINode {
        var name = Section.typeName(type)
        var guid: EFIGUID?
        var bodyStart = offset + headerSize
        var readsBodyAsSections = false
        // A compressed section this parser decodes is left closed, the way a
        // volume is: decoding one is megabytes of work nobody asked for until
        // its row is opened (`COMPRESSED_SECTIONS.md` §6.1).
        var decodable = false
        var compression: SectionCompression?

        switch type {
        case Section.disposable:
            readsBodyAsSections = true

        case Section.compression:
            bodyStart = min(offset + headerSize + Section.compressionHeaderSize, end)
            if let algorithm = reader.uint8(at: offset + headerSize + 4) {
                readsBodyAsSections = algorithm == Section.notCompressed
                name = compressionName(algorithm)
                decodable = CompressedSection.algorithm(compressionType: algorithm) != nil
                if algorithm != Section.notCompressed {
                    compression = SectionCompression(
                        algorithm: CompressedSection.algorithmName(compressionType: algorithm),
                        decodes: decodable
                    )
                }
            }

        case Section.guidDefined:
            guid = reader.guid(at: offset + headerSize)
            // The body starts where the section says it does, not where the
            // structure ends: vendors put certificates and their own headers in
            // between, and `DataOffset` is the only thing that knows (§6.3).
            if let dataOffset = reader.uint16(at: offset + headerSize + 16),
               UInt64(dataOffset) >= headerSize + Section.guidDefinedHeaderSize,
               offset + UInt64(dataOffset) <= end {
                bodyStart = offset + UInt64(dataOffset)
            } else {
                bodyStart = min(offset + headerSize + Section.guidDefinedHeaderSize, end)
            }
            if guid == CompressedSection.amdZlib {
                bodyStart = amdZlibBodyStart(section: offset, dataStart: bodyStart, end: end)
            }
            if let guid, let known = KnownGUIDs.guidedSection(guid) {
                name = "\(known.name) section"
                readsBodyAsSections = !known.transformsBody
            }
            if let guid {
                decodable = CompressedSection.algorithm(guid: guid) != nil
                if let algorithm = CompressedSection.algorithmName(guid: guid) {
                    compression = SectionCompression(algorithm: algorithm, decodes: decodable)
                }
                // A compressed body has to be processed before it is read, and
                // the section is meant to say so (§6.3). Reported, and decoded
                // all the same.
                if CompressedSection.isCompressed(guid: guid),
                   let attributes = reader.uint16(at: offset + headerSize + 18),
                   attributes & CompressedSection.processingRequired == 0 {
                    note(.processingRequiredNotSet, at: offset)
                }
            }

        case Section.freeformSubtypeGUID:
            // The subtype GUID is the header's, as the reference draws it,
            // and says what the body is: a vendor's data, read as a raw area
            // the way the reference reads it — ASUS keeps its animated boot
            // logo here, a GIF per screen size (§6.4).
            if let subtype = reader.guid(at: offset + headerSize), offset + headerSize + 16 <= end {
                guid = subtype
                bodyStart = offset + headerSize + 16
            }

        default:
            if !Section.isKnown(type) {
                note(.unknownType(.sectionHeader, type), at: offset + 3)
            }
        }

        let body = bodyStart..<end
        var children: [UEFINode] = []
        if !body.isEmpty {
            if readsBodyAsSections {
                children = walkSections(
                    body, ffsVersion: ffsVersion, emptyByte: emptyByte, depth: depth + 1, fileGuid: fileGuid
                )
            } else if type == Section.raw && fileGuid == NvramGuids.ffsPhoenixRawSectionEvsaGuid {
                // Phoenix keeps an EVSA store — the Secure Boot defaults among
                // others — in the raw section of a file of its own, and its
                // body reads as an NVRAM volume's does (§9).
                children = walkNvramVolumeBody(body, emptyByte: emptyByte, depth: depth + 1)
            } else if type == Section.raw {
                // The external defaults file's raw section is an NVAR store and
                // is meant to read as one. Any other raw section is tried, the
                // way the reference tries every one: a store opens `NVAR`, so a
                // body that does not costs one read to turn down (§9).
                let isDefaults = fileGuid == NvramGuids.nvramNvarExternalDefaultsFileGuid
                children = parseNvarStore(
                    body, emptyByte: emptyByte, probe: !isDefaults, depth: depth + 1
                )
                    // Most of a firmware's pictures — the logo, the setup
                    // screen's icons — are a raw section's whole body.
                    ?? pictureBody(body, emptyByte: emptyByte)
                    // Anything else is a raw area, as the reference reads it:
                    // the GL703GE keeps a volume in one, behind 12 erased
                    // bytes. One holding nothing found stays a leaf.
                    ?? rawAreaFindings(body, emptyByte: emptyByte, depth: depth + 1)
                    ?? []
            } else if type == Section.firmwareVolumeImage {
                // A volume inside a section, and files inside that: the point at
                // which this format starts over one level down (§6.4).
                if let volume = parseVolume(at: bodyStart, limit: end, depth: depth + 1) {
                    children = [volume]
                }
            } else if type == Section.freeformSubtypeGUID, guid != nil {
                // A raw area with nothing in it leaves the section a leaf, as
                // a raw file's body does.
                children = rawAreaFindings(body, emptyByte: emptyByte, depth: depth + 1) ?? []
            } else if type == Section.userInterface, let text = ucs2String(in: body) {
                name = text
            }
        }

        return UEFINode(
            kind: .section,
            subtype: type,
            name: name,
            guid: guid,
            header: offset..<bodyStart,
            body: body,
            compression: compression,
            isExpandable: decodable && !body.isEmpty,
            childDepth: depth + 1,
            children: children
        )
    }

    /// Where an AMD Zlib section's stream starts: after the vendor's header,
    /// which belongs to the section's header as the reference draws it (§2.2).
    /// The header's `CompressedSize` is meant to account for the rest of the
    /// section exactly; when it does not, that is said and the stream is read
    /// all the same, as the reference reads it. A section too short to hold
    /// the header keeps its data where `DataOffset` puts it, and does not
    /// decode.
    private func amdZlibBodyStart(section offset: UInt64, dataStart: UInt64, end: UInt64) -> UInt64 {
        let streamStart = dataStart + CompressedSection.amdZlibHeaderSize
        guard streamStart <= end,
              let stored = reader.uint32(at: dataStart + CompressedSection.amdZlibCompressedSizeOffset)
        else { return dataStart }
        if UInt64(stored) != end - streamStart {
            note(.sizeMismatch(.amdZlibHeader, stored: UInt64(stored), computed: end - streamStart), at: offset)
        }
        return streamStart
    }

    /// What a scan of `body` as a raw area finds, or nil when it finds
    /// nothing but padding: a section body with nothing in it stays a leaf.
    private func rawAreaFindings(_ body: Range<UInt64>, emptyByte: UInt8, depth: Int) -> [UEFINode]? {
        let found = scanRawArea(body, emptyByte: emptyByte, depth: depth, volumesMustFit: true)
        return found.contains { $0.kind != .padding || !$0.children.isEmpty } ? found : nil
    }

    private func compressionName(_ algorithm: UInt8) -> String {
        switch algorithm {
        case Section.notCompressed: return "Uncompressed section"
        case 0x01: return "Tiano compressed section"
        // EDK2 calls it customized; every image that uses it means LZMA.
        case 0x02: return "LZMA compressed section"
        case 0x86: return "LZMA with x86 filter section"
        default: return String(format: "Compressed section (type 0x%02X)", algorithm)
        }
    }

    /// A user-interface section is a UCS-2 string with a terminating zero
    /// (§6.4) — the name a person gave the file, and the only readable name
    /// most files have.
    func ucs2String(in range: Range<UInt64>) -> String? {
        guard let bytes = reader.bytes(range), bytes.count >= 2 else { return nil }
        var units: [UInt16] = []
        for index in stride(from: 0, to: bytes.count - 1, by: 2) {
            let unit = UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
            if unit == 0 { break }
            units.append(unit)
        }
        let text = String(decoding: units, as: UTF16.self)
        return text.isEmpty ? nil : text
    }
}
