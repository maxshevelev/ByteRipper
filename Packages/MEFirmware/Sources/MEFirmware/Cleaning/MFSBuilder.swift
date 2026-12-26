import Foundation

/// Writes an MFS volume the way the Flash Image Tool does: the pages, the log
/// of System chunks, the chains of the files it is given
/// (`Design/ME_CLEANING.md` §4).
enum MFSBuilder {
    private static let chunk = MFSParser.chunkRawSize
    private static let slot = MFSParser.chunkAllSize
    private static let header = MFSParser.pageHeaderSize
    private static let chunksPerDataPage = 122
    private static let chunksPerSystemPage = 120

    /// The size a volume in a partition of `size` bytes declares in its header.
    static func volumeSize(of size: Int, records: Int) -> Int {
        let pages = size / MFSParser.pageSize
        let dataChunks = max(0, pages - pages / 12 - 1) * chunksPerDataPage
        return (systemChunks(records: records, dataChunks: dataChunks) + dataChunks) * chunk
    }

    private static func systemChunks(records: Int, dataChunks: Int) -> Int {
        (MFSParser.volumeHeaderSize + 2 * (records + dataChunks) + chunk - 1) / chunk
    }

    /// A volume of `size` bytes with the header fields of `model` and `files`
    /// in it. Nil when the files do not fit.
    static func volume(size: Int, like model: MFSVolumeInfo,
                       files: [(index: Int, content: [UInt8])], major: Int) -> [UInt8]? {
        let pageSize = MFSParser.pageSize
        let pages = size / pageSize
        let systemPages = pages / 12
        let dataPages = pages - systemPages - 1
        let records = model.fileRecordCount
        guard systemPages >= 1, dataPages > files.count else { return nil }
        let dataChunks = dataPages * chunksPerDataPage
        let systemChunks = systemChunks(records: records, dataChunks: dataChunks)
        // The format's own limits: a chunk's index is 16 bits, 14 in the log, and
        // so is an entry of the allocation table.
        guard systemChunks <= 0x3FFF, systemChunks + dataChunks <= 0xFFFF, records + dataChunks < 0xFFFE
        else { return nil }

        var area = [UInt8](repeating: 0, count: systemChunks * chunk)
        put32(&area, 0, MFSParser.volumeTag)
        area[4] = UInt8(truncatingIfNeeded: model.ftblDictionary)
        area[5] = UInt8(truncatingIfNeeded: model.ftblPlatform)
        put16(&area, 6, model.ftblReserved)
        put32(&area, 8, UInt32((systemChunks + dataChunks) * chunk))
        put16(&area, 12, records)

        func systemChunk(_ index: Int) -> (Int, [UInt8]) {
            (index, Array(area[(index * chunk)..<((index + 1) * chunk)]))
        }
        var log = [systemChunk(0)]
        var data: [Int: [UInt8]] = [:]
        var linear = 0
        var lastFree = dataPages - 1
        for file in files.sorted(by: { $0.index < $1.index }) {
            guard file.index < records, !file.content.isEmpty else { return nil }
            let pieces = stride(from: 0, to: file.content.count, by: chunk).map {
                Array(file.content[$0..<min($0 + chunk, file.content.count)])
            }
            var places: [Int] = []
            if major >= 12 {
                places = (0..<min(chunksPerDataPage, pieces.count)).map { lastFree * chunksPerDataPage + $0 }
                lastFree -= 1
            }
            while places.count < pieces.count {
                places.append(linear)
                linear += 1
            }
            guard linear <= (lastFree + 1) * chunksPerDataPage else { return nil }
            var touched: [Int] = []
            for k in pieces.indices.reversed() {
                data[places[k]] = pieces[k] + [UInt8](repeating: 0, count: chunk - pieces[k].count)
                let entry = MFSParser.volumeHeaderSize + 2 * (records + places[k])
                put16(&area, entry, k + 1 < pieces.count ? records + places[k + 1] : pieces[k].count)
                for index in [entry / chunk, (entry + 1) / chunk] where !touched.contains(index) {
                    touched.append(index)
                }
            }
            log += touched.map(systemChunk)
            let record = MFSParser.volumeHeaderSize + 2 * file.index
            put16(&area, record, records + places[0])
            log.append(systemChunk(record / chunk))
        }
        guard log.count <= chunksPerSystemPage else { return nil }

        var out = [UInt8](repeating: 0xFF, count: size)
        // CSME 18 has a volume with half a page over, and it is zero.
        for index in (pages * pageSize)..<size { out[index] = 0 }
        for page in 0..<pages {
            let base = page * pageSize
            let isScratch = page == pages - 1
            let isData = page >= systemPages && !isScratch
            let firstChunk = isData ? systemChunks + (page - systemPages) * chunksPerDataPage : 0
            var head = [UInt8](repeating: 0, count: header)
            put32(&head, 0, MFSParser.pageTag)
            put32(&head, 4, UInt32(page + 1))
            put32(&head, 8, 1)
            put16(&head, 12, page + 1)
            put16(&head, 14, firstChunk)
            // The Scratch page has no tag, and its checksum still counts it.
            head[16] = crc8(head[0..<16])
            if isScratch { put32(&head, 0, 0) }
            out.replaceSubrange(base..<(base + header), with: head)

            if page == 0 {
                var previous: UInt16 = 0
                let chunks = base + header + 2 * (chunksPerSystemPage + 1)
                for (position, entry) in log.enumerated() {
                    put16(&out, base + header + 2 * position,
                          Int(CRC16_14.transform(previous) ^ UInt16(entry.0)))
                    previous = UInt16(entry.0)
                    out.replaceSubrange((chunks + position * slot)..<(chunks + (position + 1) * slot),
                                        with: sealed(entry.1, index: entry.0))
                }
                put16(&out, base + header + 2 * log.count, 0x7FFF)
            } else if isData {
                let chunks = base + header + chunksPerDataPage
                for position in 0..<chunksPerDataPage {
                    guard let bytes = data[(page - systemPages) * chunksPerDataPage + position] else { continue }
                    out[base + header + position] = 0
                    out.replaceSubrange((chunks + position * slot)..<(chunks + (position + 1) * slot),
                                        with: sealed(bytes, index: firstChunk + position))
                }
            }
        }
        return out
    }

    /// A chunk followed by the CRC-16 of its bytes and its index.
    private static func sealed(_ bytes: [UInt8], index: Int) -> [UInt8] {
        let crc = crc16((bytes + [UInt8(index & 0xFF), UInt8(index >> 8)])[...])
        return bytes + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    /// CRC-16/CCITT, initial value 0xFFFF.
    static func crc16(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        }
        return crc
    }

    /// CRC-8, polynomial 0x07, initial value 1.
    static func crc8(_ bytes: ArraySlice<UInt8>) -> UInt8 {
        var crc: UInt8 = 1
        for byte in bytes {
            crc ^= byte
            for _ in 0..<8 { crc = crc & 0x80 != 0 ? (crc << 1) ^ 0x07 : crc << 1 }
        }
        return crc
    }

    static func put16(_ bytes: inout [UInt8], _ at: Int, _ value: Int) {
        bytes[at] = UInt8(value & 0xFF)
        bytes[at + 1] = UInt8(value >> 8 & 0xFF)
    }

    static func put32(_ bytes: inout [UInt8], _ at: Int, _ value: UInt32) {
        for k in 0..<4 { bytes[at + k] = UInt8(value >> (8 * UInt32(k)) & 0xFF) }
    }
}
