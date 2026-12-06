import Foundation

/// CSE EFS (Extended File System) + FITC ("OEM Configuration") on-flash
/// partition decode — upstream `efs_anl` (MEA.py 8621) and `fitc_anl`
/// (MEA.py 8572). These are *raw* FPT partitions ("EFS" / "FITC") on the newer
/// (CSME 15) whole-flash layout, not contents of a Huffman module body.
///
/// `parse` is the byte-derived structural decode. The file walk that follows it
/// (`dataArea` + `files`) needs the external `FileTable.dat`: an EFS volume's
/// pages are one flat byte area, and the offsets that cut it into files are the
/// EFST records, with the Integrity flag that decides each file's end coming
/// from the FTBL rows beside them — which is why upstream calls that read
/// necessary and not optional (MEA.py 8846). FITC *config records* stay a
/// parked DB increment. Verified byte-for-byte on the CSME 15.0.30 dump's EFS
/// @0x267000 and FITC @0x1F2000.
enum EFSParser {

    static let pageSize = 0x1000          // EFS page size (upstream page_size)
    static let pageHeaderSize = 0x10      // EFS_Page_Header
    static let pageFooterSize = 0x08      // EFS_Page_Footer
    static let crcLength = 0x04
    static let indexPaddingLength = 0x08
    static let metadataSize = 0x04        // EFS_File_Metadata

    /// Decode the EFS volume occupying `region[offset ..< offset+size]`.
    /// `absoluteOffset` is the volume's position in the analyzed image (reported
    /// as `EFSVolume.offset`); `mfsDictionary` is the owning MFS volume's File
    /// Table Dictionary id (nil when no MFS decodes alongside), used to check
    /// the System page's Dictionary matches.
    ///
    /// Returns nil when the volume holds no System page.
    ///
    /// Ours, past upstream: upstream reads only a volume whose page 0 is the
    /// System page, and whose first index area is still the identity order
    /// (the format regex of MEA.py 8643) — a volume as the Flash Image Tool
    /// builds it. The System page has two slots, pages 0 and 1, and the
    /// firmware moves it between them: once the page it is on is full of index
    /// areas, it starts the other slot and zeroes the old page's header. A
    /// volume from a board that has run for a while therefore has its System
    /// page on page 1 and a zeroed header on page 0, and upstream skips it as
    /// "unrecognizable". Here the System page is found wherever it is, and a
    /// page whose header is all zero is a retired System page — a Data page's
    /// header never is: it carries the page's counter and its CRC.
    static func parse(in region: Data, offset: Int, size: Int,
                      absoluteOffset: Int, mfsDictionary: Int?) -> EFSVolume? {
        guard offset >= 0, size >= pageSize, offset + size <= region.count else { return nil }
        let buffer = region.subdata(in: offset..<(offset + size))
        let pageCount = buffer.count / pageSize
        guard pageCount >= 1 else { return nil }

        // ——— Page inventory: classify by header (`pageKind`). Scratch pages
        // must be erased; a retired System page keeps its old index areas and
        // is not checked.
        var systemPages: [Int] = []       // page bases (index * pageSize)
        var dataPages: [Int] = []
        var retiredPageCount = 0
        var scratchBytes = 0              // Scratch pages accumulate for an all-FF check
        var scratchIsAllFF = true
        for page in 0..<pageCount {
            let base = page * pageSize
            switch pageKind(buffer, at: base) {
            case .system:
                systemPages.append(base)
            case .data:
                dataPages.append(base)
            case .retiredSystem:
                retiredPageCount += 1
            case .scratch:
                for i in 0..<pageSize where buffer[base + i] != 0xFF {
                    scratchIsAllFF = false
                }
                scratchBytes += pageSize
            }
        }
        // No System page anywhere: nothing here is an EFS volume. Of two —
        // a dump read while the page was moving between its slots — the live
        // one is the one with the higher Revision, which each move raises;
        // the second is still reported as a defect (`systemPageCount`).
        guard let systemBase = systemPages.max(by: {
            (EFSParser.u32(buffer, at: $0 + 0x04) ?? 0) < (EFSParser.u32(buffer, at: $1 + 0x04) ?? 0)
        }) else { return nil }
        let systemPageCount = systemPages.count
        let dataPageCount = dataPages.count
        let scratchPageCount = scratchBytes / pageSize

        // ——— System Page facts, of the live System page.
        let dictionary = EFSParser.u16(buffer, at: systemBase + 0x02) ?? 0
        let revision = EFSParser.u32(buffer, at: systemBase + 0x04) ?? 0
        let unknown1 = buffer[systemBase + 0x08]
        let dataPagesCommitted = buffer[systemBase + 0x09]
        let dataPagesReserved = buffer[systemBase + 0x0A]
        let dictionaryRevision = buffer[systemBase + 0x0B]

        // System Page Header CRC-32: over header bytes [0x00:0x0C]
        // (Unknown0 … DictRevision), IV 0 raw register.
        let sysHeaderSpan = buffer[systemBase..<(systemBase + 0x0C)]
        let sysHeaderCRCStored = EFSParser.u32(buffer, at: systemBase + 0x0C) ?? 0
        let systemHeaderCRCValid =
            CRC32.crc32IV0Raw(sysHeaderSpan) == sysHeaderCRCStored

        // Total Data Pages as reported by the System header, and the System
        // Index Area geometry that follows it. Each index area on the System
        // page is [sys_dat_count index bytes][8 zero padding][4 CRC].
        let sysDataCount = Int(dataPagesCommitted) + Int(dataPagesReserved)
        let dataPageCountMatchesSystem = dataPageCount == sysDataCount
        let indexAreaSize = sysDataCount + indexPaddingLength + crcLength

        // 1st Index Area padding: the 8 bytes right after the first index
        // area's count of index bytes (immediately after the header) are zero.
        let firstPaddingStart = pageHeaderSize + sysDataCount
        var firstIndexPaddingEmpty = true
        if firstPaddingStart + indexPaddingLength <= pageSize {
            for i in 0..<indexPaddingLength
            where buffer[systemBase + firstPaddingStart + i] != 0x00 {
                firstIndexPaddingEmpty = false
            }
        } else {
            firstIndexPaddingEmpty = false
        }

        // Locate the System page's current index area: the last area written
        // sits immediately before the page's first run of free (0xFF) space big
        // enough for one area. Upstream searches the whole page for that run and
        // steps back `indexAreaSize` (MEA.py 8734).
        var indexOffset = -1
        if indexAreaSize <= pageSize - pageHeaderSize {
            search: for probe in (pageHeaderSize...(pageSize - indexAreaSize)) {
                var allFF = true
                for i in 0..<indexAreaSize where buffer[systemBase + probe + i] != 0xFF {
                    allFF = false
                    break
                }
                if allFF { indexOffset = probe - indexAreaSize; break search }
            }
        }

        // The current index area: `sysDataCount` index bytes (a permutation into
        // the physically-classified Data pages) + 8 zero padding + 4 CRC.
        var dataPageOrder: [UInt8] = []
        var indexesCRCValid = false
        if indexOffset >= 0 {
            var valid = true
            for i in 0..<sysDataCount {
                guard indexOffset + i < buffer.count - systemBase else { valid = false; break }
                dataPageOrder.append(buffer[systemBase + indexOffset + i])
            }
            if valid {
                let indexSpanStart = systemBase + indexOffset
                let indexSpanEnd = indexSpanStart + sysDataCount + indexPaddingLength
                let indexCRCRegion = buffer[indexSpanStart..<indexSpanEnd]
                let indexCRCStored = EFSParser.u32(buffer, at: indexSpanEnd) ?? 0
                indexesCRCValid = CRC32.crc32IV0Raw(indexCRCRegion) == indexCRCStored
            }
        }

        // ——— Data Page header/footer CRC-32 validation, in System index order.
        // A reserved/empty Data page is skipped when its content region is all
        // 0xFF and its stored footer CRC is 0xFFFFFFFF (upstream dat_ftr_crc32_skip).
        var dataPageHeaderCRCsValid = true
        var dataPageFooterCRCsValid = true
        let orderValid = dataPageOrder.count == dataPageCount
            && dataPageOrder.allSatisfy { Int($0) < dataPageCount }
        if orderValid {
            for value in dataPageOrder {
                let base = dataPages[Int(value)]
                // Header CRC-32 over [0x00:0x0C].
                let headerCRCStored = EFSParser.u32(buffer, at: base + 0x0C) ?? 0
                if CRC32.crc32IV0Raw(buffer[base..<(base + 0x0C)]) != headerCRCStored {
                    dataPageHeaderCRCsValid = false
                }
                // Footer CRC-32 over the page from the header end to the footer
                // CRC itself: [0x10 : pageSize-4].
                let body = buffer[(base + pageHeaderSize)..<(base + pageSize - crcLength)]
                let footerCRCStored = EFSParser.u32(buffer, at: base + pageSize - crcLength) ?? 0
                var bodyAllFF = true
                for byte in body where byte != 0xFF { bodyAllFF = false; break }
                let skip = bodyAllFF && footerCRCStored == 0xFFFF_FFFF
                if !skip && CRC32.crc32IV0Raw(body) != footerCRCStored {
                    dataPageFooterCRCsValid = false
                }
            }
        } else {
            dataPageHeaderCRCsValid = dataPageCount == 0
            dataPageFooterCRCsValid = dataPageCount == 0
        }

        return EFSVolume(
            offset: absoluteOffset,
            pageSize: pageSize,
            systemPageCount: systemPageCount,
            dataPageCount: dataPageCount,
            scratchPageCount: scratchPageCount,
            scratchPagesEmpty: scratchIsAllFF,
            dataPageCountMatchesSystem: dataPageCountMatchesSystem,
            dictionary: dictionary,
            revision: revision,
            unknown1: unknown1,
            dictionaryRevision: dictionaryRevision,
            dataPagesCommitted: dataPagesCommitted,
            dataPagesReserved: dataPagesReserved,
            systemHeaderCRCValid: systemHeaderCRCValid,
            indexesCRCValid: indexesCRCValid,
            firstIndexPaddingEmpty: firstIndexPaddingEmpty,
            dataPageOrder: dataPageOrder,
            dataPageHeaderCRCsValid: dataPageHeaderCRCsValid,
            dataPageFooterCRCsValid: dataPageFooterCRCsValid,
            matchesMFSDictionary: mfsDictionary.map { Int(dictionary) == $0 },
            retiredSystemPageCount: retiredPageCount)
    }

    /// What a page is, by its header.
    enum PageKind: Equatable {
        /// A File Table Dictionary id in neither 0x0000 nor 0xFFFF.
        case system
        /// A Dictionary of 0x0000/0xFFFF, a non-erased Unknown0 (not 0xFFFF),
        /// and a header that is not all zero.
        case data
        /// A header of nothing but zeros: the slot the System page has moved
        /// away from, its old index areas still under the header.
        case retiredSystem
        /// Anything else — an erased page.
        case scratch
    }

    static func pageKind(_ buffer: Data, at base: Int) -> PageKind {
        let dictionary = EFSParser.u16(buffer, at: base + 0x02) ?? 0
        let unknown0 = EFSParser.u16(buffer, at: base + 0x00) ?? 0xFFFF
        if dictionary != 0x0000 && dictionary != 0xFFFF { return .system }
        if base + pageHeaderSize <= buffer.count,
           (base..<(base + pageHeaderSize)).allSatisfy({ buffer[$0] == 0 }) {
            return .retiredSystem
        }
        return unknown0 != 0xFFFF ? .data : .scratch
    }

    // MARK: - The file walk (upstream 8745–8850, `-unp86` only)

    /// The volume's data area: its Data pages in System-index order, each
    /// contributing the bytes between its 0x10 header and its 0x8 footer
    /// (upstream `efs_data_all`). This is the buffer the EFS table's offsets
    /// are offsets into — the volume has no other notion of a file position.
    ///
    /// Empty when `order` is not a permutation of the volume's Data pages: the
    /// index area is what says which physical page is the logical first, and
    /// without a usable one there is no data area to speak of.
    static func dataArea(in region: Data, offset: Int, size: Int,
                         order: [UInt8]) -> Data {
        guard offset >= 0, size >= pageSize, offset + size <= region.count else { return Data() }
        let buffer = region.subdata(in: offset..<(offset + size))
        let bases = dataPageBases(in: buffer)
        guard order.count == bases.count,
              order.allSatisfy({ Int($0) < bases.count }),
              Set(order).count == order.count else { return Data() }
        var area = Data()
        area.reserveCapacity(bases.count * (pageSize - pageHeaderSize - pageFooterSize))
        for value in order {
            let base = bases[Int(value)]
            area.append(buffer[(base + pageHeaderSize)..<(base + pageSize - pageFooterSize)])
        }
        return area
    }

    /// Where the data area's bytes are: for each Data page in System-index
    /// order, the stretch of `region` its contribution to the area comes from
    /// — the same pages, in the same order, `dataArea` reads. Empty where
    /// `dataArea` is.
    static func dataAreaPages(in region: Data, offset: Int, size: Int,
                              order: [UInt8]) -> [Range<Int>] {
        guard offset >= 0, size >= pageSize, offset + size <= region.count else { return [] }
        let buffer = region.subdata(in: offset..<(offset + size))
        let bases = dataPageBases(in: buffer)
        guard order.count == bases.count,
              order.allSatisfy({ Int($0) < bases.count }),
              Set(order).count == order.count else { return [] }
        return order.map { value in
            let base = offset + bases[Int(value)]
            return (base + pageHeaderSize)..<(base + pageSize - pageFooterSize)
        }
    }

    /// `span` of the data area as stretches of the image, in the data area's
    /// order: cut where a page's contribution ends, and joined where the next
    /// one happens to follow it in the image. `pages` are `dataAreaPages`,
    /// already moved to image addresses; nil when the span runs past them.
    static func extents(of span: Range<Int>, through pages: [Range<Int>]) -> [Range<Int>]? {
        var result: [Range<Int>] = []
        var areaStart = 0
        for page in pages {
            let areaEnd = areaStart + page.count
            defer { areaStart = areaEnd }
            let lower = max(span.lowerBound, areaStart)
            let upper = min(span.upperBound, areaEnd)
            guard lower < upper else { continue }
            let piece = (page.lowerBound + lower - areaStart)..<(page.lowerBound + upper - areaStart)
            if let last = result.last, last.upperBound == piece.lowerBound {
                result[result.count - 1] = last.lowerBound..<piece.upperBound
            } else {
                result.append(piece)
            }
        }
        guard result.reduce(0, { $0 + $1.count }) == span.count else { return nil }
        return result
    }

    /// The physical bases of the volume's Data pages, in page order — the same
    /// classification `parse` makes (`pageKind`).
    private static func dataPageBases(in buffer: Data) -> [Int] {
        (0..<(buffer.count / pageSize)).map { $0 * pageSize }
            .filter { pageKind(buffer, at: $0) == .data }
    }

    /// The volume's files: one per EFS table entry that the data area actually
    /// carries, in the order they sit there.
    ///
    /// Each entry gives an offset; the four bytes there are the file's own
    /// metadata, and its `Size` — preferred over the table's length, as
    /// upstream prefers it — is how much follows. `integrityFileIDs` are the
    /// files the FTBL rows flag as Integrity-protected: their content ends with
    /// an `MFS_Integrity_Table`, and nothing in the EFS bytes says so, which is
    /// why the flags are an argument.
    ///
    /// Skipped, exactly as upstream skips them: an entry the data area is too
    /// small to hold, a metadata `Size` of 0xFFFF (a file never written), and a
    /// file whose metadata claims more bytes than the table allotted it — the
    /// table is then the wrong one for this volume, and cutting the area at its
    /// offsets would name bytes that belong to something else.
    static func files(dataArea: Data, entries: [FileTable.EFSEntry],
                      integrityFileIDs: Set<Int>,
                      variant: String, major: Int, minor: Int,
                      platform: Int) -> [EFSFile] {
        let sec = MFSHomeDecoder.secHeaderSize(variant: variant, major: major,
                                               minor: minor, platform: platform)
        var result: [EFSFile] = []
        for entry in entries.sorted(by: { $0.dataOffset < $1.dataOffset }) {
            let start = entry.dataOffset
            guard start >= 0, start + metadataSize <= dataArea.count,
                  let storedSize = EFSParser.u16(dataArea, at: start),
                  let unknown = EFSParser.u16(dataArea, at: start + 0x02) else { continue }
            guard storedSize != 0xFFFF else { continue }
            let stored = Int(storedSize)
            guard stored <= entry.size,
                  start + metadataSize + stored <= dataArea.count else { continue }
            let content = dataArea.subdata(
                in: (start + metadataSize)..<(start + metadataSize + stored))

            var contentSize = stored
            var integrity: MFSIntegrityTable? = nil
            if integrityFileIDs.contains(entry.fileID) {
                var tableSize = sec
                if content.count >= sec {
                    var table = MFSHomeDecoder.integrityTable(Data(content.suffix(sec)))
                    if sec == 0x28, let read = table, read.arCounter > 0xFFFF,
                       content.count >= 0x38,
                       let wider = MFSHomeDecoder.integrityTable(
                           Data(content.suffix(0x38).prefix(0x28))) {
                        // The same workaround the MFS split needs: the table
                        // sits 0x10 earlier than it looked, and the extra bytes
                        // are part of what the file ends with.
                        tableSize = 0x38
                        table = wider
                    }
                    integrity = table
                }
                contentSize = max(0, stored - tableSize)
            }
            result.append(EFSFile(fileID: entry.fileID, dataOffset: start,
                                  storedSize: stored, metadataUnknown: Int(unknown),
                                  contentSize: contentSize, integrity: integrity,
                                  contentDigest: Digest.sha256Hex(content.prefix(contentSize))))
        }
        return result
    }

    // MARK: - little-endian reads (bounds-checked, nil when out of range)

    private static func u16(_ data: Data, at index: Int) -> UInt16? {
        guard index >= 0, index + 2 <= data.count else { return nil }
        return UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
    }

    private static func u32(_ data: Data, at index: Int) -> UInt32? {
        guard index >= 0, index + 4 <= data.count else { return nil }
        return UInt32(data[index])
            | (UInt32(data[index + 1]) << 8)
            | (UInt32(data[index + 2]) << 16)
            | (UInt32(data[index + 3]) << 24)
    }
}

/// FITC header + content integrity decode (upstream `fitc_anl`, MEA.py 8572),
/// plus the payload its config-record walk reads. A revision-1 volume carries,
/// in its 0x10-byte `FITC_Header`, two plain CRC-32s: the header's own (over
/// bytes [0x00:0x04] + zeroed [0x04:0x08] + [0x08:0x0C]) and the config data's
/// (over bytes [0x10 : 0x10+DataLength]). Any other revision (the CSME 15 TGP
/// alpha layout) carries no checksums: config length comes from the first u32 at +0x04 and
/// the tail past it must be 0xFF padding. Both branches are byte-derived; the
/// config data itself is a Configuration record stream, and which record struct
/// it carries is an identity answer — so `configPayload` hands those bytes out
/// and the decode runs from the analyzer's identity-gated phase
/// (`MFSParser.decodeConfigIDRecords`), the same way the EFS file walk does.
enum FITCParser {
    static let headerSize = 0x10         // FITC_Header

    /// Decode the FITC partition occupying `region[offset ..< offset+size]`.
    /// Returns nil when the area is too small to hold a header.
    static func parse(in region: Data, offset: Int, size: Int,
                      absoluteOffset: Int) -> OEMConfiguration? {
        guard offset >= 0, size >= headerSize, offset + size <= region.count else { return nil }
        let buffer = region.subdata(in: offset..<(offset + size))

        var result = OEMConfiguration(
            offset: absoluteOffset,
            headerRevision: FITCParser.u32(buffer, at: 0x00) ?? 0,
            dataLength: nil, headerCRCStored: nil, headerCRCValid: nil,
            dataCRCStored: nil, dataCRCValid: nil,
            configLength: nil, paddingAllFF: nil)
        // Where the payload begins, made absolute: the record offsets inside it
        // are offsets from there, so this is what turns one into a position in
        // the image.
        result.payloadOffset = absoluteOffset
            + ((result.headerRevision == 1) ? headerSize : 0x04)

        if result.headerRevision == 1 {
            // Header CRC-32 span is the first 0x0C bytes with HeaderChecksum
            // zeroed (upstream fitc_hdr_data); data CRC over the config payload.
            let dataLength = Int(FITCParser.u32(buffer, at: 0x08) ?? 0)
            result.dataLength = dataLength
            result.headerCRCStored = FITCParser.u32(buffer, at: 0x04)

            var headerSpan = Data()
            headerSpan.append(buffer[0x00..<0x04])
            headerSpan.append(Data(repeating: 0, count: 4))
            headerSpan.append(buffer[0x08..<0x0C])
            if let stored = result.headerCRCStored {
                result.headerCRCValid = CRC32.crc32(headerSpan) == stored
            }

            if dataLength >= 0, headerSize + dataLength <= buffer.count {
                result.dataCRCStored = FITCParser.u32(buffer, at: 0x0C)
                let payload = buffer[headerSize..<(headerSize + dataLength)]
                if let stored = result.dataCRCStored {
                    result.dataCRCValid = CRC32.crc32(payload) == stored
                }
            }
        } else {
            // Non-revision-1: config length at +0x00, config at +0x04, and the
            // region past the config is padding that must be all 0xFF.
            let configLength = Int(FITCParser.u32(buffer, at: 0x00) ?? 0)
            result.configLength = configLength
            if configLength >= 0, 0x04 + configLength <= buffer.count {
                let padding = buffer[(0x04 + configLength)...]
                var allFF = true
                for byte in padding where byte != 0xFF { allFF = false; break }
                result.paddingAllFF = allFF
            }
        }
        return result
    }

    /// The partition's configuration payload — the bytes the record stream is
    /// read out of: `[0x10 : 0x10+DataLength]` on a revision-1 header, and
    /// `[0x04 : 0x04+length]` on the alpha layout whose first u32 *is* the
    /// length. Both branches are the ones `parse` already checks, read again
    /// here rather than kept alive: the payload is wanted once, after identity.
    ///
    /// Nil where the header's own length runs past the partition — there is no
    /// saying how much of it was meant.
    static func configPayload(in region: Data, offset: Int, size: Int) -> Data? {
        guard offset >= 0, size >= headerSize, offset + size <= region.count else { return nil }
        let buffer = region.subdata(in: offset..<(offset + size))
        let revision = FITCParser.u32(buffer, at: 0x00) ?? 0
        let start = revision == 1 ? headerSize : 0x04
        let length = revision == 1
            ? Int(FITCParser.u32(buffer, at: 0x08) ?? 0)
            : Int(revision)
        guard length > 0, start + length <= buffer.count else { return nil }
        return buffer.subdata(in: start..<(start + length))
    }

    private static func u32(_ data: Data, at index: Int) -> UInt32? {
        guard index >= 0, index + 4 <= data.count else { return nil }
        return UInt32(data[index])
            | (UInt32(data[index + 1]) << 8)
            | (UInt32(data[index + 2]) << 16)
            | (UInt32(data[index + 3]) << 24)
    }
}
