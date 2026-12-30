import Foundation

/// The setting that orders End of Manufacturing on the first boot, as the build
/// wrote it (`Design/ME_STRUCTURES.md`): where its bytes are, and the same
/// bytes with the order taken out.
///
/// CSME 15 and later keep the OEM settings in the `FITC` partition, CSME 11 to
/// 14 in file 7 of the MFS volume. `/home/mca/eom` holds the flag as a byte;
/// from CSME 15 `/home/mca/eom_config` holds it as bit 0 as well, beside
/// `FlexibleEomSettings`, which stays.
struct EOMSetting {
    /// Whether the build orders End of Manufacturing.
    let isOn: Bool
    /// What to write to take the order out: the setting and the checksum over
    /// it, by offset in the region. Empty where it is off.
    let clearing: [(offset: Int, bytes: [UInt8])]

    private typealias FileID = ManufacturingDecoder.FileID

    /// From the `FITC` partition at `range`. Nil where its header, its checksums
    /// or its records do not read: nothing is changed on a guess.
    static func inPartition(_ region: Data, range: Range<Int>) -> EOMSetting? {
        let headerLength = 0x10
        guard range.lowerBound >= 0, range.upperBound <= region.count, range.count > headerLength else { return nil }
        let bytes = [UInt8](region.subdata(in: range))
        let length = Int(get32(bytes, 8))
        guard get32(bytes, 0) == 1, length > 4, headerLength + length <= bytes.count,
              // The first checksum covers the header up to the second, with its
              // own place as zeros; the second covers the records.
              CRC32.crc32(Data(bytes[0..<4] + [0, 0, 0, 0] + bytes[8..<12])) == get32(bytes, 4)
        else { return nil }
        var payload = Array(bytes[headerLength..<(headerLength + length)])
        guard CRC32.crc32(Data(payload)) == get32(bytes, 12),
              let places = places(in: Data(payload), byID: true) else { return nil }

        var writes: [(offset: Int, bytes: [UInt8])] = []
        for place in places where payload[place.offset] & place.mask != 0 {
            payload[place.offset] &= ~place.mask
            writes.append((range.lowerBound + headerLength + place.offset, [payload[place.offset]]))
        }
        guard !writes.isEmpty else { return EOMSetting(isOn: false, clearing: []) }
        var checksum = [UInt8](repeating: 0, count: 4)
        MFSBuilder.put32(&checksum, 0, CRC32.crc32(Data(payload)))
        writes.append((range.lowerBound + 12, checksum))
        return EOMSetting(isOn: true, clearing: writes)
    }

    /// From file 7 of the MFS volume at `offset`. Nil where the file is gone or
    /// not whole, or the chunk's own checksum does not hold.
    static func inFileSystem(_ region: Data, volume: MFSVolumeInfo, offset: Int, major: Int) -> EOMSetting? {
        guard let file = volume.files.first(where: { $0.index == 7 }), file.intact,
              let places = places(in: file.content, byID: major >= 13) else { return nil }
        let content = [UInt8](file.content), size = MFSParser.chunkRawSize
        let changing = places.filter { content[$0.offset] & $0.mask != 0 }
        guard !changing.isEmpty else { return EOMSetting(isOn: false, clearing: []) }

        var writes: [(offset: Int, bytes: [UInt8])] = []
        for (chunk, places) in Dictionary(grouping: changing, by: { $0.offset / size }) {
            guard chunk < file.extents.count else { return nil }
            let start = offset + file.extents[chunk].lowerBound
            let page = start - (start - offset) % MFSParser.pageSize
            let perPage = (MFSParser.pageSize - MFSParser.pageHeaderSize)
                / (MFSParser.dataIndexSize + MFSParser.chunkAllSize)
            let slot = (start - page - MFSParser.pageHeaderSize - perPage) / MFSParser.chunkAllSize
            guard start + size + 2 <= region.count, slot >= 0 else { return nil }
            var bytes = [UInt8](region.subdata(in: (region.startIndex + start)..<(region.startIndex + start + size)))
            let index = get16(region, page + 0x0E) + slot
            guard seal(bytes, index: index) == get16(region, start + size) else { return nil }
            for place in places { bytes[place.offset % size] &= ~place.mask }
            let checksum = seal(bytes, index: index)
            writes.append((start, bytes + [UInt8(checksum & 0xFF), UInt8(checksum >> 8)]))
        }
        return EOMSetting(isOn: true, clearing: writes.sorted { $0.offset < $1.offset })
    }

    /// Whether file 7 of a CSME 11 to 14 volume orders it. Nil where the file or
    /// the record is not there.
    static func isOrdered(in volume: MFSVolumeInfo, major: Int) -> Bool? {
        guard let file = volume.files.first(where: { $0.index == 7 }), file.intact else { return nil }
        return isOrdered(in: [UInt8](file.content), major: major)
    }

    /// The same of the content of a file 7.
    static func isOrdered(in file: [UInt8], major: Int) -> Bool? {
        places(in: Data(file), byID: major >= 13)?.contains { file[$0.offset] & $0.mask != 0 }
    }

    /// The bytes that hold the flag and its bit in each. Nil where the stream
    /// has no `/home/mca/eom`.
    private static func places(in stream: Data, byID: Bool) -> [(offset: Int, mask: UInt8)]? {
        var out: [(offset: Int, mask: UInt8)] = []
        if byID {
            for record in MFSParser.decodeConfigIDRecords(stream) ?? [] where record.offset + record.size <= stream.count {
                if record.fileID == FileID.eom, record.size == 1 { out.append((record.offset, 0xFF)) }
                if record.fileID == FileID.eomConfig, record.size == 2 { out.append((record.offset, 0x01)) }
            }
        } else {
            var path: [String] = []
            for record in MFSParser.decodeConfigRecords(stream) ?? [] {
                if record.isFolder {
                    if record.name == ".." { _ = path.popLast() } else { path.append(record.name) }
                } else if record.name == "eom", path == ["home", "mca"], record.size == 1,
                          record.offset < stream.count {
                    out.append((record.offset, 0xFF))
                }
            }
        }
        return out.isEmpty ? nil : out
    }

    private static func seal(_ bytes: [UInt8], index: Int) -> Int {
        Int(MFSBuilder.crc16((bytes + [UInt8(index & 0xFF), UInt8(index >> 8 & 0xFF)])[...]))
    }

    private static func get16(_ data: Data, _ at: Int) -> Int {
        Int(data[data.startIndex + at]) | Int(data[data.startIndex + at + 1]) << 8
    }

    private static func get32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << (8 * UInt32($1)) }
    }
}
