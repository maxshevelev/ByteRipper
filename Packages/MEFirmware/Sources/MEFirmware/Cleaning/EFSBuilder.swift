import Foundation

/// An EFS volume without its files, as a factory image has it: the pages, and
/// an empty slot at each file's place (`Design/ME_CLEANING.md` §4).
enum EFSBuilder {
    private static let pageSize = EFSParser.pageSize
    private static let head = EFSParser.pageHeaderSize
    private static let body = pageSize - head - EFSParser.pageFooterSize

    /// Slots of CSME 16.1 volumes the published table of platform 0x10 does not
    /// list; seen in factory images of 16.1.32.
    private static let laterSlots16 = [0x6B5B, 0x6B9D, 0x6BDA, 0x6C17, 0x6C44]

    /// The slots every factory image of 18 to 20 has and Intel's tables do not
    /// list, or a platform that rewrote its pages leaves out (§4). Always
    /// written.
    private static let factorySlots: [Int: [Int]] = [
        18: [0x3878, 0x3CA4, 0x3F88, 0x3F90, 0x7092, 0x7116, 0x718A, 0x7262, 0x74C9, 0x7542, 0x7573, 0x75A0],
        19: [0x3EF8, 0x3F7C, 0x3F84, 0x6FCA, 0x73F6, 0x7796, 0x780A, 0x78E2, 0x7B99],
        20: [0x3878, 0x3EF8, 0x3F7C, 0x3F84, 0x6FCA, 0x73F6, 0x7796, 0x780A, 0x78E2, 0x7B99, 0x7BD5],
    ]
    /// The dictionaries those factory images have. In another one the same place
    /// can lie inside a file, as all of them do in 1E.
    private static let factoryDictionaries = [0x0A, 0x0B]
    /// Slots of volumes made by a later 18.1 build (2544, 2644; not 2383):
    /// written where the volume has them.
    private static let laterSlots18 = [0x79DC, 0x7A19]

    static func emptied(_ old: [UInt8], major: Int, platform: Int, dictionary: Int,
                        fileTable: FileTable?) throws -> [UInt8] {
        let data = Data(old)
        guard let volume = EFSParser.parse(in: data, offset: 0, size: old.count, absoluteOffset: 0,
                                           mfsDictionary: dictionary),
              volume.systemHeaderCRCValid, volume.indexesCRCValid
        else { throw MERegionCleaner.Refusal.damagedEFS }
        let committed = Int(volume.dataPagesCommitted)
        let count = committed + Int(volume.dataPagesReserved)
        let area = [UInt8](EFSParser.dataArea(in: data, offset: 0, size: old.count,
                                              order: volume.dataPageOrder))
        guard area.count == count * body, (count + 2) * pageSize <= old.count
        else { throw MERegionCleaner.Refusal.damagedEFS }
        var places = try places(of: volume, area: area, major: major, platform: platform,
                                dictionary: dictionary, fileTable: fileTable)
        for page in 0..<count {
            // An empty slot off the table: its size is FFFF and the marker is
            // this page's.
            let mark = marker(page)
            for at in (page * body)..<((page + 1) * body - 3)
            where area[at] == 0xFF && area[at + 1] == 0xFF
                && area[at + 2] == mark[0] && area[at + 3] == mark[1] {
                places.insert(at)
            }
        }
        let later = major == 16 ? laterSlots16 : major == 18 ? laterSlots18 : []
        if !later.isEmpty {
            for at in later
            where at + 4 <= area.count && area[at..<(at + 4)].contains(where: { $0 != 0xFF }) {
                places.insert(at)
            }
        }

        // What is not written in the old volume was not in the factory's either,
        // but for the slots known to be in all of them.
        let written = Set(places.filter {
            $0 + 4 <= area.count && !(area[$0 + 2] == 0xFF && area[$0 + 3] == 0xFF)
        }).union(factorySlots[major] ?? [])

        let systemBase = (0..<(old.count / pageSize)).map { $0 * pageSize }
            .filter { EFSParser.pageKind(data, at: $0) == .system }
            .max { word(old, $0 + 4) < word(old, $1 + 4) } ?? 0
        var system = Array(old[systemBase..<(systemBase + 12)])
        MFSBuilder.put32(&system, 4, 1)
        let index = (0..<count).map { UInt8($0) } + [UInt8](repeating: 0, count: EFSParser.indexPaddingLength)

        var out = [UInt8](repeating: 0xFF, count: old.count)
        let first = sealed(system) + sealed(index)
        out.replaceSubrange(0..<first.count, with: first)
        let dataHeader = sealed([1] + [UInt8](repeating: 0, count: 11))
        for page in 0..<count {
            var bytes = [UInt8](repeating: 0xFF, count: pageSize)
            bytes.replaceSubrange(0..<head, with: dataHeader)
            for at in written where at / body == page && at % body + 4 <= body {
                bytes.replaceSubrange((head + at % body + 2)..<(head + at % body + 4), with: marker(page))
            }
            if page < committed {
                let crc = CRC32.crc32IV0Raw(Data(bytes[head..<(pageSize - 4)]))
                MFSBuilder.put32(&bytes, pageSize - 4, crc)
            }
            let base = (page + 2) * pageSize
            out.replaceSubrange(base..<(base + pageSize), with: bytes)
        }
        return out
    }

    /// Where the files of this very platform and dictionary sit — never the
    /// stand-in `FileTable.resolve` falls back to: a slot at a wrong place is
    /// a wrong volume.
    private static func places(of volume: EFSVolume, area: [UInt8], major: Int, platform: Int,
                               dictionary: Int, fileTable: FileTable?) throws -> Set<Int> {
        guard major < 18 else {
            guard factoryDictionaries.contains(Int(volume.dictionary))
            else { throw MERegionCleaner.Refusal.unknownVariant(major: major) }
            // Of the tools' tables, those that read the volume and find the
            // most of its files.
            let fitting = MFITFileTables.candidates(
                from: MFITFileTables.all, dictionary: Int(volume.dictionary),
                revision: Int(volume.dictionaryRevision),
                committedPages: Int(volume.dataPagesCommitted),
                reservedPages: Int(volume.dataPagesReserved),
                firmware: FITVersion(major: major, minor: 0, hotfix: 0, build: 0)
            ).compactMap { table in
                MFITFileTables.writtenFiles(table, in: Data(area)).map { (table, $0.count) }
            }
            guard let most = fitting.map(\.1).max() else { throw MERegionCleaner.Refusal.unknownVariant(major: major) }
            return Set(fitting.filter { $0.1 == most }.flatMap { $0.0.entries.map(\.dataOffset) })
        }
        guard let fileTable else { throw MERegionCleaner.Refusal.noFileTable }
        let resolution = fileTable.resolve(platform: platform, dictionary: dictionary)
        guard !resolution.assumedPlatform, !resolution.assumedDictionary,
              let entries = fileTable.efsEntries(platform: platform, dictionary: dictionary,
                                                 revision: Int(volume.dictionaryRevision)),
              !entries.isEmpty else { throw MERegionCleaner.Refusal.noFileTable }
        return Set(entries.map(\.dataOffset))
    }

    /// What a slot of data page `page` is marked with.
    private static func marker(_ page: Int) -> [UInt8] {
        let crc = MFSBuilder.crc16([UInt8(page >> 8), UInt8(page & 0xFF)][...])
        return [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    private static func sealed(_ bytes: [UInt8]) -> [UInt8] {
        var crc = [UInt8](repeating: 0, count: 4)
        MFSBuilder.put32(&crc, 0, CRC32.crc32IV0Raw(Data(bytes)))
        return bytes + crc
    }

    private static func word(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << (8 * UInt32($1)) }
    }
}
