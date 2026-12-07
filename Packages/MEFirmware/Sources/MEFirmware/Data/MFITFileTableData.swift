import Foundation
import MapData

/// One EFS table a Flash Image Tool carries: where each file of a volume of
/// that dictionary sits, and the `FTBL` row that gives it a path and its
/// Integrity flag — the two halves `FileTable.dat` keeps per platform, here
/// per tool.
///
/// `FileTable.dat` has no table for the volumes CSME 18 and later write: their
/// MFS volume names FTBL platform 0x12, which the file does not carry, and the
/// platform byte no longer tells the generations apart — CSME 18 and CSME 20
/// both write 0x12, with different tables. The tool that built an image does
/// carry its table, as the blob upstream's `-mfs_ftbl` option parses; these are
/// those tables, taken from the tools by
/// `Skills/me-eom-structures/scripts/mfit_file_tables.py`.
public struct MFITFileTable: Sendable, Equatable {
    /// `mfit-<version>-<dictionary>`.
    public let id: String
    /// The tool's own version (its PE file version).
    public let tool: FITVersion
    /// The File Table Dictionary the table is for.
    public let dictionary: Int
    /// The EFST revision — the volume's System page names it (`dictionaryRevision`).
    public let revision: Int
    /// The Data pages a volume built from this table commits and reserves.
    public let committedPages: Int
    public let reservedPages: Int
    /// The files, in the order they sit in the data area.
    public let entries: [FileTable.EFSEntry]
    /// VFS ID → the `FTBL` row that claims the file. Missing where no row
    /// does (the tool's `_UNLOCK` variants).
    public let records: [Int: FileTable.Entry]

    public init(id: String, tool: FITVersion, dictionary: Int, revision: Int,
                committedPages: Int, reservedPages: Int,
                entries: [FileTable.EFSEntry], records: [Int: FileTable.Entry]) {
        self.id = id
        self.tool = tool
        self.dictionary = dictionary
        self.revision = revision
        self.committedPages = committedPages
        self.reservedPages = reservedPages
        self.entries = entries
        self.records = records
    }

    /// The tool's version as it prints, `18.0.10.2285`.
    public var toolLabel: String {
        "\(tool.major).\(tool.minor).\(tool.hotfix).\(tool.build)"
    }

    /// The files the `FTBL` rows flag as Integrity-protected.
    public var integrityFileIDs: Set<Int> {
        Set(records.filter { $0.value.integrity }.keys)
    }
}

/// The tools' EFS tables read from `FileTables.bin`, and the choice of one for
/// a volume.
///
/// The file is generated from the JSON under
/// `Packages/MEFirmware/MapSources/filetable` and committed
/// (`Design/MAP_DATA.md`). Its header carries a version the code was marked
/// with too (`MFITFileTableDataVersion`); a file whose version differs is
/// refused before a section is read, and the volume is then left unnamed, as
/// it was before these tables existed.
public enum MFITFileTables {
    static let formatVersion = MFITFileTableDataVersion.formatVersion
    static let expectedVersion = MFITFileTableDataVersion.version

    private static let loaded: Result<[MFITFileTable], MapDataError> = {
        guard let url = resourceURL else {
            return .failure(.resourceMissing("FileTables.bin"))
        }
        do {
            return .success(try decode(Data(contentsOf: url)))
        } catch let error as MapDataError {
            return .failure(error)
        } catch {
            return .failure(.corrupt(error.localizedDescription))
        }
    }()

    static var resourceURL: URL? {
        Bundle.module.url(forResource: "FileTables", withExtension: "bin",
                          subdirectory: "FileTables")
    }

    /// The committed bytes, for a test to damage a copy of.
    static var bundledData: Data? {
        resourceURL.flatMap { try? Data(contentsOf: $0) }
    }

    /// What went wrong, for the tests. Nil when the resource loaded.
    static var failure: MapDataError? {
        if case .failure(let error) = loaded { return error }
        return nil
    }

    /// Every table, in the resource's order. Empty when it did not load.
    public static var all: [MFITFileTable] {
        guard case .success(let tables) = loaded else { return [] }
        return tables
    }

    /// The table with this id, for the presentation to name a volume's files
    /// with the table the engine chose (`EFSVolume.fileTable`).
    public static func table(id: String) -> MFITFileTable? {
        all.first { $0.id == id }
    }

    // MARK: - Choosing

    /// The table this volume was built from, or nil when none can be said
    /// to be.
    ///
    /// The candidates are the tables of the firmware's own generation (the
    /// tool's major is the firmware's) for the volume's dictionary and EFST
    /// revision, that commit and reserve the volume's own page counts. A
    /// candidate fits when every file it places is where the volume's bytes
    /// put one: the 4-byte metadata lies inside the data area, and a written
    /// file (metadata `Size` other than 0xFFFF) is no larger than the room the
    /// table gives it and ends inside the area. A wrong table reads metadata
    /// out of the middle of another file, and a size larger than its room is
    /// what that looks like — the same test upstream's `efs_anl` makes before
    /// it trusts a file ("wrong EFST").
    ///
    /// A table confirms itself only by the files it finds written: a volume
    /// with none (erased, or never booted) fits every candidate and confirms
    /// none, so nothing is chosen and the volume stays unnamed. Of the tables
    /// that fit, those that find the most written files are the best; a table
    /// that misses a file reads erased flash where another reads content.
    ///
    /// Two builds of one generation can lay a dictionary out differently —
    /// MFIT 18.1 adds two files to 18.0's 0A, 0B and 1E. The best tables must
    /// therefore agree on what they read: the same files, at the same offsets,
    /// of the same sizes. Then the reading is one and the same whichever is
    /// named, and the tool whose version is nearest the firmware's is the
    /// label. If they disagree, the bytes do not say which tool built the
    /// volume, and nothing is chosen.
    public static func choose(from tables: [MFITFileTable] = all,
                              dataArea: Data, dictionary: Int, revision: Int,
                              committedPages: Int, reservedPages: Int,
                              firmware: FITVersion) -> MFITFileTable? {
        var fitting: [(table: MFITFileTable, written: Set<WrittenFile>)] = []
        for table in candidates(from: tables, dictionary: dictionary, revision: revision,
                                committedPages: committedPages,
                                reservedPages: reservedPages, firmware: firmware) {
            guard let written = writtenFiles(table, in: dataArea),
                  !written.isEmpty else { continue }
            fitting.append((table, written))
        }
        guard let most = fitting.map(\.written.count).max() else { return nil }
        let best = fitting.filter { $0.written.count == most }
        guard best.allSatisfy({ $0.written == best[0].written }) else { return nil }
        func distance(_ tool: FITVersion) -> [Int] {
            [abs(tool.minor - firmware.minor), abs(tool.hotfix - firmware.hotfix),
             abs(tool.build - firmware.build)]
        }
        return best.min { distance($0.table.tool).lexicographicallyPrecedes(distance($1.table.tool)) }?
            .table
    }

    /// True when the volume is known to hold no file, though no table can be
    /// named for it. Two things must both hold:
    ///
    /// - there are candidates, every one fits the area, and none finds a file
    ///   written — every table that could have built the volume reads it as
    ///   empty;
    /// - the area itself holds nothing but erased bytes and unwritten
    ///   metadata (`holdsOnlyUnwrittenMetadata`), so a file the candidates do
    ///   not place — a build whose layout we have no table for — is not
    ///   missed.
    ///
    /// Which tool built the volume the bytes do not say — `choose` names none
    /// — but the answer is the same whichever did. False with no candidate:
    /// then nothing is known.
    public static func noneFindsAFile(from tables: [MFITFileTable] = all,
                                      dataArea: Data, dictionary: Int, revision: Int,
                                      committedPages: Int, reservedPages: Int,
                                      firmware: FITVersion) -> Bool {
        let found = candidates(from: tables, dictionary: dictionary, revision: revision,
                               committedPages: committedPages, reservedPages: reservedPages,
                               firmware: firmware)
        return !found.isEmpty
            && found.allSatisfy { writtenFiles($0, in: dataArea)?.isEmpty == true }
            && holdsOnlyUnwrittenMetadata(dataArea)
    }

    /// True when every byte of the area is erased (0xFF) except the second
    /// half of unwritten file metadata. The Flash Image Tool lays out every
    /// file slot of a volume it builds with its 4-byte metadata: a `Size` of
    /// 0xFFFF (never written) and a 16-bit word beside it that is written.
    /// So an empty volume holds runs of at most two non-erased bytes, each
    /// right after a 0xFFFF. A written file's metadata and content cannot
    /// both look like that: its `Size` is under 0xFF00, so its high byte is
    /// not 0xFF and normally joins the word beside it in a run of three or
    /// more. Only where both the `Size`'s low byte and a byte of that word are
    /// 0xFF can the metadata pass — and then the content after it fails,
    /// unless it too is all but erased.
    static func holdsOnlyUnwrittenMetadata(_ area: Data) -> Bool {
        let bytes = [UInt8](area)
        var index = 0
        while index < bytes.count {
            guard bytes[index] != 0xFF else { index += 1; continue }
            var end = index
            while end < bytes.count, bytes[end] != 0xFF { end += 1 }
            guard end - index <= 2, index >= 2,
                  bytes[index - 1] == 0xFF, bytes[index - 2] == 0xFF else { return false }
            index = end
        }
        return true
    }

    /// The tables of the firmware's own generation for the volume's
    /// dictionary and EFST revision that commit and reserve its page counts.
    static func candidates(from tables: [MFITFileTable], dictionary: Int, revision: Int,
                           committedPages: Int, reservedPages: Int,
                           firmware: FITVersion) -> [MFITFileTable] {
        tables.filter { table in
            table.tool.major == firmware.major
                && table.dictionary == dictionary && table.revision == revision
                && table.committedPages == committedPages
                && table.reservedPages == reservedPages
        }
    }

    /// One file a table finds written: which file, where, and how long.
    struct WrittenFile: Hashable {
        var fileID: Int
        var dataOffset: Int
        var size: Int
    }

    /// The files the table finds written in the area, or nil when a file it
    /// places cannot be where it says.
    static func writtenFiles(_ table: MFITFileTable, in area: Data) -> Set<WrittenFile>? {
        var written: Set<WrittenFile> = []
        for entry in table.entries {
            let start = entry.dataOffset
            guard start >= 0, start + EFSParser.metadataSize <= area.count else { return nil }
            let at = area.startIndex + start
            let size = Int(area[at]) | (Int(area[at + 1]) << 8)
            if size == 0xFFFF { continue }
            guard size <= entry.size,
                  start + EFSParser.metadataSize + size <= area.count else { return nil }
            written.insert(WrittenFile(fileID: entry.fileID, dataOffset: start, size: size))
        }
        return written
    }

    // MARK: - Reading

    private static let mapRecordSize = 36
    private static let fileRecordSize = 40
    /// A Data page's bytes between its header and footer: the stride of the
    /// table's page numbers in the data area.
    static let pageDataSize = EFSParser.pageSize - EFSParser.pageHeaderSize
        - EFSParser.pageFooterSize

    static func decode(_ data: Data) throws -> [MFITFileTable] {
        let file = try MapFile(data: data, expectedVersion: expectedVersion)
        guard file.kind == .fileTable else {
            throw MapDataError.wrongKind(file.kind.rawValue)
        }
        let mapsSection = try file.requireSection(.maps)
        let filesSection = try file.requireSection(.files)

        let count = Int(try file.u32(mapsSection.offset))
        let mapsAt = try file.records(mapsSection, offset: 4, count: count,
                                      size: mapRecordSize, name: "map")
        var tables: [MFITFileTable] = []
        tables.reserveCapacity(count)
        for index in 0..<count {
            let at = mapsAt + index * mapRecordSize
            let id = try file.string(try file.u32(at)) ?? ""
            let tool = FITVersion(major: Int(try file.u16(at + 8)),
                                  minor: Int(try file.u16(at + 10)),
                                  hotfix: Int(try file.u16(at + 12)),
                                  build: Int(try file.u16(at + 14)))
            let dictionary = Int(try file.u16(at + 16))
            let revision = Int(try file.u16(at + 18))
            let committed = Int(try file.u16(at + 20))
            let reserved = Int(try file.u16(at + 22))
            let fileCount = Int(try file.u32(at + 28))
            let filesOffset = Int(try file.u32(at + 32))
            let filesAt = try file.records(filesSection, offset: filesOffset,
                                           count: fileCount, size: fileRecordSize,
                                           name: "file")
            var entries: [FileTable.EFSEntry] = []
            var records: [Int: FileTable.Entry] = [:]
            for fileIndex in 0..<fileCount {
                let record = filesAt + fileIndex * fileRecordSize
                let name = try file.string(try file.u32(record)) ?? ""
                let vfs = Int(try file.u16(record + 8))
                let page = Int(try file.u16(record + 10))
                let pageOffset = Int(try file.u16(record + 12))
                let size = Int(try file.u16(record + 14))
                let flags = try file.u16(record + 26)
                let efstReserved = Int(try file.u32(record + 32))
                entries.append(FileTable.EFSEntry(
                    dataOffset: page * pageDataSize + pageOffset, page: page,
                    pageOffset: pageOffset, size: size, fileID: vfs,
                    reserved: efstReserved, name: name))
                guard flags & 1 != 0 else { continue }
                let access = Int(try file.u16(record + 20))
                records[vfs] = FileTable.Entry(
                    fileID: String(format: "%08X", try file.u32(record + 16)),
                    path: try file.string(try file.u32(record + 4)) ?? "",
                    integrity: access & 1 != 0,
                    encryption: access & 2 != 0,
                    antiReplay: access & 4 != 0,
                    accessUnknown: access >> 3,
                    groupID: Int(try file.u16(record + 22)),
                    userID: Int(try file.u16(record + 24)),
                    vfsID: vfs,
                    unknown: Int(try file.u32(record + 28)))
            }
            tables.append(MFITFileTable(
                id: id, tool: tool, dictionary: dictionary, revision: revision,
                committedPages: committed, reservedPages: reserved,
                entries: entries.sorted { $0.dataOffset < $1.dataOffset },
                records: records))
        }
        return tables
    }
}
