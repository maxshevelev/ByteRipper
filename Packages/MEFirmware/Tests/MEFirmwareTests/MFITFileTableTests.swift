import XCTest
@testable import MEFirmware

/// The EFS file tables the Flash Image Tools carry (`FileTables.bin`), and the
/// choice of one for a volume `FileTable.dat` has no table for.
final class MFITFileTableTests: XCTestCase {
    // MARK: - The resource

    func testTheResourceLoadsWithTheVersionTheCodeWasMarkedWith() {
        XCTAssertNil(MFITFileTables.failure)
        let tools = Set(MFITFileTables.all.map(\.toolLabel))
        XCTAssertEqual(tools, ["18.0.10.2285", "18.1.18.2749", "19.0.0.1854",
                               "20.0.0.1482", "21.0.2.1482"])
        // Five dictionaries per tool, as each tool's blob carries them.
        XCTAssertEqual(MFITFileTables.all.count, 25)
    }

    /// The table the CSME 18 dumps at hand were built from, as MFIT 18.0
    /// states it: where its files sit, and which of them carry an Integrity
    /// table.
    func testTheCSME18TableKeepsTheToolsPlacesAndFlags() throws {
        let table = try XCTUnwrap(MFITFileTables.table(id: "mfit-18.0.10.2285-0B"))
        XCTAssertEqual(table.tool, FITVersion(major: 18, minor: 0, hotfix: 10, build: 2285))
        XCTAssertEqual(table.dictionary, 0x0B)
        XCTAssertEqual(table.revision, 1)
        XCTAssertEqual(table.committedPages, 12)
        XCTAssertEqual(table.reservedPages, 6)
        XCTAssertEqual(table.entries.count, 18)
        XCTAssertEqual(table.entries.map(\.dataOffset), table.entries.map(\.dataOffset).sorted())

        let smip = try XCTUnwrap(table.entries.first { $0.name == "SMIP" })
        XCTAssertEqual(smip.fileID, 19)
        XCTAssertEqual(smip.page, 3)
        XCTAssertEqual(smip.pageOffset, 132)
        XCTAssertEqual(smip.dataOffset, 3 * 0xFE8 + 132, "a Data page holds 0xFE8 bytes of files")
        XCTAssertEqual(smip.size, 2104)
        XCTAssertEqual(table.records[19]?.path, "/home/rbe/smip")
        XCTAssertEqual(table.records[19]?.integrity, true)
        XCTAssertEqual(table.records[19]?.fileID, "10023E00")

        // The tool's `_UNLOCK` variants have no FTBL row, and stay unflagged.
        let unlock = try XCTUnwrap(table.entries.first { $0.name == "ICC_MPHYTBL_UNLOCK" })
        XCTAssertNil(table.records[unlock.fileID])
        XCTAssertTrue(table.integrityFileIDs.contains(19))
        XCTAssertFalse(table.integrityFileIDs.contains(unlock.fileID))
    }

    func testAStaleVersionIsRefusedBeforeAnySectionIsRead() throws {
        var data = try XCTUnwrap(MFITFileTables.bundledData)
        let wrong = MFITFileTables.expectedVersion + 1
        data[8] = UInt8(truncatingIfNeeded: wrong)
        data[9] = UInt8(truncatingIfNeeded: wrong >> 8)
        data[10] = UInt8(truncatingIfNeeded: wrong >> 16)
        data[11] = UInt8(truncatingIfNeeded: wrong >> 24)
        XCTAssertThrowsError(try MFITFileTables.decode(data)) { error in
            guard case .versionMismatch(let file, let code)? = error as? MapDataError else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(file, wrong)
            XCTAssertEqual(code, MFITFileTables.expectedVersion)
        }
    }

    // MARK: - Choosing a table

    /// A table of three files at 0, 0x10 and 0x20, each with the room given.
    private func table(_ id: String, tool: FITVersion, offsets: [Int] = [0, 0x10, 0x20],
                       sizes: [Int] = [8, 8, 8], dictionary: Int = 0x0B,
                       committed: Int = 12) -> MFITFileTable {
        let entries = zip(offsets, sizes).enumerated().map { index, place in
            FileTable.EFSEntry(dataOffset: place.0, page: 0, pageOffset: place.0,
                               size: place.1, fileID: index, reserved: 0,
                               name: "FILE\(index)")
        }
        return MFITFileTable(id: id, tool: tool, dictionary: dictionary, revision: 1,
                             committedPages: committed, reservedPages: 6,
                             entries: entries, records: [:])
    }

    /// A data area with a 6-byte file at 0, nothing written at 0x10, and a
    /// 4-byte file at 0x20: each file is its 4-byte metadata (`Size`, unknown)
    /// and then its bytes; the rest is erased flash.
    private func area() -> Data {
        var bytes = [UInt8](repeating: 0xFF, count: 0x40)
        bytes.replaceSubrange(0..<10, with: [6, 0, 0x12, 0x34, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41])
        bytes.replaceSubrange(0x20..<0x28, with: [4, 0, 0x12, 0x34, 0x42, 0x42, 0x42, 0x42])
        return Data(bytes)
    }

    private let eighteen = FITVersion(major: 18, minor: 0, hotfix: 5, build: 2098)

    private func choose(_ tables: [MFITFileTable], firmware: FITVersion? = nil) -> MFITFileTable? {
        MFITFileTables.choose(from: tables, dataArea: area(), dictionary: 0x0B, revision: 1,
                              committedPages: 12, reservedPages: 6,
                              firmware: firmware ?? eighteen)
    }

    func testATableWhoseFilesTheAreaHoldsIsChosen() {
        let fits = table("fits", tool: FITVersion(major: 18, minor: 0, hotfix: 10, build: 2285))
        XCTAssertEqual(MFITFileTables.writtenFiles(fits, in: area())?.count, 2)
        XCTAssertEqual(choose([fits])?.id, "fits")
    }

    /// A wrong table reads its metadata out of the middle of a file: the
    /// "size" there is the file's own content, larger than the room the table
    /// gives — upstream's "wrong EFST".
    func testATableThatReadsAFileLargerThanItsRoomIsRefused() {
        let shifted = table("shifted", tool: FITVersion(major: 18, minor: 0, hotfix: 10, build: 2285),
                            offsets: [0, 0x06, 0x20])
        XCTAssertNil(MFITFileTables.writtenFiles(shifted, in: area()))
        XCTAssertNil(choose([shifted]))

        let cramped = table("cramped", tool: FITVersion(major: 18, minor: 0, hotfix: 10, build: 2285),
                            sizes: [4, 8, 8])
        XCTAssertNil(choose([cramped]), "a 6-byte file in 4 bytes of room")

        let pastTheEnd = table("pastTheEnd", tool: FITVersion(major: 18, minor: 0, hotfix: 10, build: 2285),
                               offsets: [0, 0x10, 0x3E])
        XCTAssertNil(choose([pastTheEnd]), "metadata that does not fit in the area")
    }

    func testOnlyTheFirmwaresOwnGenerationAndTheVolumesShapeAreCandidates() {
        let twenty = table("twenty", tool: FITVersion(major: 20, minor: 0, hotfix: 0, build: 1482))
        XCTAssertNil(choose([twenty]), "a CSME 20 tool's table is not a CSME 18 volume's")
        let otherDictionary = table("dict", tool: FITVersion(major: 18, minor: 0, hotfix: 10, build: 2285),
                                    dictionary: 0x0A)
        XCTAssertNil(choose([otherDictionary]))
        let otherPages = table("pages", tool: FITVersion(major: 18, minor: 0, hotfix: 10, build: 2285),
                               committed: 23)
        XCTAssertNil(choose([otherPages]))
    }

    /// The table that finds more written files wins; between two that read
    /// the same files, the tool nearest the firmware's version is the label.
    func testTheTableThatFindsMostFilesAndThenTheNearestToolWins() {
        let nearer = table("18.0", tool: FITVersion(major: 18, minor: 0, hotfix: 10, build: 2285))
        let farther = table("18.1", tool: FITVersion(major: 18, minor: 1, hotfix: 18, build: 2749))
        XCTAssertEqual(choose([farther, nearer])?.id, "18.0")
        XCTAssertEqual(choose([nearer, farther],
                              firmware: FITVersion(major: 18, minor: 1, hotfix: 20, build: 2800))?.id,
                       "18.1")

        // A table that misses the file at 0x20 reads erased flash where the
        // other reads a file: it finds fewer, and loses however near it is.
        let missing = table("missing", tool: FITVersion(major: 18, minor: 0, hotfix: 5, build: 2098),
                            offsets: [0, 0x10, 0x30])
        XCTAssertEqual(MFITFileTables.writtenFiles(missing, in: area())?.count, 1)
        XCTAssertEqual(choose([missing, farther])?.id, "18.1")
    }

    /// A volume with nothing written fits every table and confirms none: an
    /// erased or never-booted EFS is not named after the nearest tool.
    func testAnAreaWithNothingWrittenConfirmsNoTable() {
        let erased = Data(repeating: 0xFF, count: 0x40)
        let tool = table("18.0", tool: FITVersion(major: 18, minor: 0, hotfix: 10, build: 2285))
        XCTAssertEqual(MFITFileTables.writtenFiles(tool, in: erased)?.count, 0)
        XCTAssertNil(MFITFileTables.choose(from: [tool], dataArea: erased, dictionary: 0x0B,
                                           revision: 1, committedPages: 12, reservedPages: 6,
                                           firmware: eighteen))
    }

    /// Two tables that find as many files but read them differently — another
    /// file at an offset, or another size — leave the bytes unable to say
    /// which tool built the volume: nothing is chosen, however near one is.
    func testBestTablesThatReadDifferentFilesChooseNothing() {
        // Both find two files; the second reads the file at 0x20 as file 7.
        let one = table("one", tool: FITVersion(major: 18, minor: 0, hotfix: 5, build: 2098))
        var renamed = one.entries
        renamed[2] = FileTable.EFSEntry(dataOffset: 0x20, page: 0, pageOffset: 0x20, size: 8,
                                        fileID: 7, reserved: 0, name: "OTHER")
        let other = MFITFileTable(id: "other", tool: FITVersion(major: 18, minor: 1, hotfix: 18, build: 2749),
                                  dictionary: 0x0B, revision: 1, committedPages: 12, reservedPages: 6,
                                  entries: renamed, records: [:])
        XCTAssertNil(choose([one, other]))
    }

    /// A never-booted volume names no table, but when every table that
    /// could have built it finds it empty, it is known to hold no file. With
    /// no candidate, or one that finds a file, nothing is known that way.
    func testAVolumeEveryCandidateFindsEmptyHoldsNoFile() {
        let empty = Data(repeating: 0xFF, count: 18 * MFITFileTables.pageDataSize)
        let tables = MFITFileTables.all
        func none(_ area: Data, major: Int = 18) -> Bool {
            MFITFileTables.noneFindsAFile(from: tables, dataArea: area, dictionary: 0x0A,
                                          revision: 1, committedPages: 12, reservedPages: 6,
                                          firmware: FITVersion(major: major, minor: 0,
                                                               hotfix: 5, build: 2066))
        }
        XCTAssertNil(MFITFileTables.choose(from: tables, dataArea: empty, dictionary: 0x0A,
                                           revision: 1, committedPages: 12, reservedPages: 6,
                                           firmware: FITVersion(major: 18, minor: 0, hotfix: 5,
                                                                build: 2066)))
        XCTAssertTrue(none(empty))
        XCTAssertFalse(none(empty, major: 22), "no tool's table for the generation")
        // Unwritten metadata — Size 0xFFFF and the word beside it — is still
        // empty; a run of three or more written bytes is not.
        var slots = empty
        slots.replaceSubrange(0x100..<0x104, with: Data([0xFF, 0xFF, 0x6C, 0x2D]))
        XCTAssertTrue(none(slots))
        var stray = empty
        stray.replaceSubrange(0x100..<0x104, with: Data([0x20, 0x00, 0x12, 0x34]))
        XCTAssertFalse(none(stray), "a file no candidate places")
        XCTAssertTrue(MFITFileTables.holdsOnlyUnwrittenMetadata(slots))
        // A Size whose low byte is 0xFF, beside a word with a 0xFF in it, can
        // pass as metadata — the content written after it does not.
        var lowFF = empty
        lowFF.replaceSubrange(0x100..<0x108, with: Data([0xFF, 0x01, 0x6C, 0xFF, 0x5A, 0x5A, 0x5A, 0x5A]))
        XCTAssertFalse(MFITFileTables.holdsOnlyUnwrittenMetadata(lowFF))
        XCTAssertFalse(MFITFileTables.holdsOnlyUnwrittenMetadata(Data([0x6C, 0x2D, 0xFF])),
                       "a word with no 0xFFFF before it is not unwritten metadata")
        var written = empty
        let smip = 3 * MFITFileTables.pageDataSize + 132
        written[smip] = 0x10
        written[smip + 1] = 0x00
        XCTAssertFalse(none(written))
    }

    // MARK: - The shipped 18.x tables

    /// MFIT 18.1 lays out 0A as 18.0 does plus two files (30, 31) at the end.
    /// A volume with those written is 18.1's whatever the firmware's version;
    /// one without them reads the same through both, and the nearer tool is
    /// the label.
    func testOn0ATheShipped18xTablesAreToldApartByTheirExtraFiles() throws {
        let tables = MFITFileTables.all
        let page = MFITFileTables.pageDataSize
        var area = Data(repeating: 0xFF, count: 18 * page)
        func write(_ size: Int, at offset: Int) {
            area[offset] = UInt8(size & 0xFF)
            area[offset + 1] = UInt8(size >> 8)
            area[offset + 2] = 0x12
            area[offset + 3] = 0x34
            for index in 0..<size { area[offset + 4 + index] = 0x5A }
        }
        write(0x10, at: 3 * page + 132)   // SMIP, in both
        let pick = { (firmware: FITVersion) in
            MFITFileTables.choose(from: tables, dataArea: area, dictionary: 0x0A, revision: 1,
                                  committedPages: 12, reservedPages: 6, firmware: firmware)?.id
        }
        XCTAssertEqual(pick(eighteen), "mfit-18.0.10.2285-0A")
        XCTAssertEqual(pick(FITVersion(major: 18, minor: 1, hotfix: 20, build: 2800)),
                       "mfit-18.1.18.2749-0A")

        let extra = try XCTUnwrap(MFITFileTables.table(id: "mfit-18.1.18.2749-0A")?
            .entries.first { $0.fileID == 30 })
        write(0x20, at: extra.dataOffset)
        XCTAssertEqual(pick(eighteen), "mfit-18.1.18.2749-0A",
                       "18.0's table does not see file 30, so it finds fewer")
    }

    /// 0C is the same in both 18.x tools: the nearer one is the label.
    func testOn0CTheIdentical18xTablesGiveTheNearerTool() {
        let page = MFITFileTables.pageDataSize
        var area = Data(repeating: 0xFF, count: 18 * page)
        let smip = 3 * page + 132
        area.replaceSubrange(smip..<(smip + 6), with: [2, 0, 0x12, 0x34, 0x5A, 0x5A])
        let pick = { (firmware: FITVersion) in
            MFITFileTables.choose(dataArea: area, dictionary: 0x0C, revision: 1,
                                  committedPages: 12, reservedPages: 6, firmware: firmware)?.id
        }
        XCTAssertEqual(pick(eighteen), "mfit-18.0.10.2285-0C")
        XCTAssertEqual(pick(FITVersion(major: 18, minor: 1, hotfix: 20, build: 2800)),
                       "mfit-18.1.18.2749-0C")
    }
}
