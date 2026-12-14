import Foundation
import MEFirmware
import MEPresentation
import ToolModuleCore

/// The ME region's bytes, and the reads both tool-modules make over them
/// (`Design/ME_REGION_IN_UEFI_TREE_PLAN.md`).
///
/// The UEFI Structure and the ME Analyzer read the same region the same way,
/// down to the fallback for a dump with no descriptor. That reading used to be
/// written out twice, once in each tool-module, where a fix to either copy
/// could drift from the other — which is what the project's rule about code two
/// tool-modules need is for.
///
/// Everything here does its own work off the main actor, because both callers
/// are on it: a panel that materialised a 16 MB region on the main actor would
/// take the window with it.
public enum MEReads {
    /// Where the fresh firmware database comes from. One seam for both
    /// tool-modules rather than one each: the reads below are shared, so the
    /// source they read from is shared too, and a test that installs its own
    /// covers both panels. The tool-modules keep their own `dataSource` as the
    /// name their tests and their doc comments use — each forwards here.
    public static var dataSource: any MEADataSource = MEAGitHubDataRepository()

    // MARK: - Bytes

    /// The whole content, as one `Data`. The engine takes a region buffer, so
    /// the reader is materialised; chunked so a large image is never assembled
    /// in one giant append.
    public static func readAll(_ snapshot: any ToolContentReader) throws -> Data {
        try readRange(snapshot, 0..<snapshot.size)
    }

    /// `range`, as one `Data` — the same chunked-read shape as `readAll`,
    /// narrowed to just the bytes the engine actually needs.
    public static func readRange(
        _ snapshot: any ToolContentReader, _ range: Range<UInt64>
    ) throws -> Data {
        var data = Data()
        let chunk = 1 << 20
        var offset = range.lowerBound
        while offset < range.upperBound {
            let length = Int(min(UInt64(chunk), range.upperBound - offset))
            data.append(contentsOf: try snapshot.read(at: offset, length: length))
            offset += UInt64(length)
        }
        return data
    }

    /// The bytes handed to the engine: the ME region when the shared tree could
    /// resolve it, the whole file otherwise. Both the parse and the later
    /// checksum request go through here, so the digests describe the same
    /// buffer the analysis was made from and not a differently chosen one.
    ///
    /// A region that is empty rather than absent names no bytes, and falls back
    /// with the rest.
    public static func regionBytes(
        _ snapshot: any ToolContentReader, _ meRegion: Range<UInt64>?
    ) throws -> Data {
        if let meRegion, meRegion.lowerBound < meRegion.upperBound {
            return try readRange(snapshot, meRegion)
        }
        return try readAll(snapshot)
    }

    /// Where `regionBytes` starts in the open file.
    public static func regionBase(_ meRegion: Range<UInt64>?) -> Int {
        guard let meRegion, meRegion.lowerBound < meRegion.upperBound else { return 0 }
        return Int(meRegion.lowerBound)
    }

    /// The flash descriptor's own page — the first 4 KiB of the open file, which
    /// is where a descriptor sits when the file is a whole-flash image. The
    /// engine's facts about End of Manufacturing need one thing out of it (the
    /// BIOS master's masks) that the ME region slice cannot carry; a bare ME
    /// dump has no descriptor there, and the reader answers nil rather than a
    /// page of whatever the file starts with.
    public static func descriptorBytes(_ snapshot: any ToolContentReader) -> Data? {
        guard snapshot.size >= 0x1000 else { return nil }
        let page = try? readRange(snapshot, 0..<0x1000)
        guard let page, page.count >= 0x1000,
              page[page.startIndex + 0x10] == 0x5A,
              page[page.startIndex + 0x11] == 0xA5,
              page[page.startIndex + 0x12] == 0xF0,
              page[page.startIndex + 0x13] == 0x0F else { return nil }
        return page
    }

    // MARK: - The engine

    /// Off the main actor: materialise just the ME region (when the shared tree
    /// could resolve it) and hand it to the engine at that region's own base
    /// offset, so every address the engine reports is still absolute in the
    /// open file. Falls back to the whole file when the region is not known —
    /// no descriptor recognized yet, or a bare ME dump with no descriptor at
    /// all — where the engine's own `$FPT` search over the whole buffer is what
    /// covers it, unchanged.
    public static func analyze(
        _ snapshot: any ToolContentReader,
        analyzer: MEFirmwareAnalyzer,
        meRegion: Range<UInt64>?
    ) async -> Result<FirmwareAnalysis, Error> {
        await Task.detached(priority: .userInitiated) {
            do {
                let data = try regionBytes(snapshot, meRegion)
                let baseOffset = regionBase(meRegion)
                let analysis = try await analyzer.analyze(
                    region: data, baseOffset: baseOffset,
                    descriptorBytes: descriptorBytes(snapshot))
                return .success(analysis)
            } catch {
                return .failure(error)
            }
        }.value
    }

    /// Off the main actor: a first reading, quick enough to show at once. It
    /// takes `FileTable.dat` only as far as `source` already holds it, and
    /// `Huffman.dat` never: with the dictionaries the engine decompresses every
    /// Huffman module to check it, which is most of a CSE analysis's time — so
    /// a first reading with them in hand was the whole analysis, and the panel
    /// waited for it on every dump but the first of a run. It says which of the
    /// two the analysis asked for and did without; a reading that did without
    /// neither is the analysis, and one that did is shown while `analyze` reads
    /// again with them.
    public static func firstReading(
        _ snapshot: any ToolContentReader,
        source: any MEADataSource,
        meRegion: Range<UInt64>?
    ) async -> Result<MEAFirstReading, Error> {
        let held = HeldDatabases(base: source,
                                 table: await source.heldFileTable(),
                                 dictionaries: nil)
        let result = await analyze(snapshot, analyzer: MEFirmwareAnalyzer(data: held), meRegion: meRegion)
        let missed = await held.missed
        return result.map {
            MEAFirstReading(analysis: $0, missedFileTable: missed.fileTable, missedHuffman: missed.huffman)
        }
    }

    /// The ME region read the way every panel reads it: shown at once, and
    /// read again with what was missing.
    ///
    /// From a source that fetches over the network, every database the
    /// analysis may ask for starts downloading at once, side by side
    /// (`MEADownloads`), and a first reading follows, quick enough to show
    /// (`firstReading`): when it did without nothing, it is the analysis
    /// and is returned. Otherwise it goes to `shown` with what it is pending
    /// on — the panel puts it up, its database-dependent rows saying so — and
    /// the region is read again in full, through `provider` when there is one,
    /// so two panels asking in the same moment read it once. A source that
    /// answers at once is read in full straight away.
    ///
    /// What is returned is the analysis to keep. The caller writes it to the
    /// cache, after its own guard, as `MEAAnalysisProviding` asks; and it
    /// answers a cached analysis itself before calling this, since that needs
    /// no reading at all. `provider` nil reads past the cache — for a caller
    /// that knows what the cache holds is out of date.
    @MainActor
    public static func read(
        _ snapshot: any ToolContentReader,
        meRegion: Range<UInt64>?,
        analyzer: MEFirmwareAnalyzer,
        source: any MEADataSource,
        provider: (any MEAAnalysisProviding)?,
        firstReading shown: @MainActor (FirmwareAnalysis, MEAPending) -> Void
    ) async -> Result<FirmwareAnalysis, Error> {
        // A source that answers at once — a stub, a local file — holds all it
        // will ever hold: a first reading would only be the reading twice.
        if source.fetchesOverTheNetwork {
            MEADownloads.shared.prefetch(from: source)
            switch await firstReading(snapshot, source: source, meRegion: meRegion) {
            case .success(let reading) where reading.isComplete:
                return .success(reading.analysis)
            case .success(let reading):
                shown(reading.analysis, reading.pending)
            case .failure(let error):
                // The bytes or `MEA.dat` failed it, and the full reading needs
                // both: it would fail the same way, after a second wait.
                return .failure(error)
            }
        }
        if let provider {
            return await provider.meAnalysis(for: meRegion) {
                await analyze(snapshot, analyzer: analyzer, meRegion: meRegion)
            }
        }
        return await analyze(snapshot, analyzer: analyzer, meRegion: meRegion)
    }

    /// Whether this analysis has anything that needs `FileTable.dat`: an
    /// FTBL-mode MFS volume, which cannot name its files; an EFS volume, whose
    /// pages carry no directory, so that without the table it lists no files
    /// at all; an ID-keyed Configuration record, which has no path without it.
    /// A legacy volume names its files through its home directory.
    public static func fileTableWanted(_ analysis: FirmwareAnalysis) -> Bool {
        let volume = analysis.mfsVolume
        return (volume?.usesFTBL == true && volume?.files.isEmpty == false)
            || analysis.efsVolume != nil
            || !configurationIDs(analysis).isEmpty
    }

    /// Every ID-keyed Configuration record in the analysis, wherever it came
    /// from: the FITC partition's payload and a newer volume's own 6/7 streams
    /// are keyed into the same table.
    public static func configurationIDs(_ analysis: FirmwareAnalysis) -> [Int] {
        (analysis.oemConfiguration?.recordsByID ?? []).map(\.fileID)
            + (analysis.mfsVolume?.configurationsByID ?? []).flatMap { $0.records.map(\.fileID) }
    }

    /// Whether reading this image again with `Huffman.dat` would read more of
    /// it: a Huffman-packed `pm` or `rbe` module, whose metadata table is
    /// behind the dictionary, or — on an identified firmware — a Huffman module
    /// the check can decompress. Asked of the analysis alone, without the
    /// region's bytes; the analyzer's own test (`huffmanSlices`) also leaves
    /// out an erased module, so this may say yes where the check finds nothing.
    public static func huffmanDictionariesWanted(_ analysis: FirmwareAnalysis) -> Bool {
        guard let partition = analysis.codePartition else { return false }
        let packedMetadata = partition.modules.contains {
            ($0.name == "pm" || $0.name == "rbe") && $0.isHuffman
        }
        let checkable = partition.modules.contains { module in
            guard module.isHuffman, module.size > 0 else { return false }
            guard let met = partition.modules.first(where: { $0.name == module.name + ".met" }) else {
                return true
            }
            return (met.extensions ?? []).contains {
                $0.moduleAttributes?.compression == 1 && $0.moduleAttributes?.encryption == 0
            }
        }
        return packedMetadata || (!analysis.variant.isEmpty && checkable)
    }

    /// Off the main actor: the same region `analyze` was given, digested. An
    /// unreadable file leaves every field nil, and the group then goes rather
    /// than standing there promising numbers it cannot get.
    public static func checksums(
        _ snapshot: any ToolContentReader, meRegion: Range<UInt64>?
    ) async -> MEFirmware.Checksums {
        // `Checksums` is spelled out: `UEFIImage` has one of its own, and a
        // caller of this can see both.
        await Task.detached(priority: .userInitiated) {
            guard let data = try? regionBytes(snapshot, meRegion) else {
                return MEFirmware.Checksums()
            }
            return await MEFirmwareAnalyzer.checksums(of: data)
        }.value
    }

    /// Off the main actor: the table fetched (or taken from the source's own
    /// in-memory cache) and turned into this volume's names. Nil when there is
    /// nothing to name with — no source configured, no network, a table that
    /// cannot be parsed — which the caller treats as "the rows keep their
    /// numbers".
    public static func fileNames(
        mfs: MFSVolume?,
        efs: EFSVolume?,
        configIDs: [Int],
        platform: Int,
        dictionary: Int
    ) async -> (mfs: MFSFileNames?, efs: EFSFileNames?, config: ConfigRecordPaths?)? {
        guard let table = try? await dataSource.fileTable() else {
            // Offline, a volume the engine located with a Flash Image Tool
            // table can still be named: those tables ship with the engine.
            guard let named = efs.flatMap({ EFSFileNames(toolTableOf: $0) }) else { return nil }
            return (nil, named, nil)
        }
        return await Task.detached(priority: .utility) {
            (mfs.map { MFSFileNames(table: table, volume: $0) },
             efs.map {
                 EFSFileNames(table: table, volume: $0,
                              platform: platform, dictionary: dictionary)
             },
             configIDs.isEmpty ? nil
                 : ConfigRecordPaths(table: table, fileIDs: configIDs,
                                     platform: platform, dictionary: dictionary))
        }.value
    }

    /// A data error's line for the status row. The engine's `MEADataError` is a
    /// `LocalizedError` with its own wording; anything else is an internal
    /// failure worth saying plainly.
    public static func describe(_ error: Error) -> String {
        (error as? MEADataError)?.errorDescription
            ?? "The analysis failed: \(error.localizedDescription)"
    }
}

/// A first reading of a dump (`MEReads.firstReading`), and which databases it
/// asked for and did without.
public struct MEAFirstReading: Sendable {
    public var analysis: FirmwareAnalysis
    public var missedFileTable: Bool
    public var missedHuffman: Bool

    /// Read with everything it asked for: this is the analysis.
    public var isComplete: Bool { !missedFileTable && !missedHuffman }

    /// What the values it shows cannot be trusted for yet.
    public var pending: MEAPending {
        MEAPending(fileTable: missedFileTable && MEReads.fileTableWanted(analysis),
                   huffman: missedHuffman && MEReads.huffmanDictionariesWanted(analysis))
    }
}

/// A source that answers `FileTable.dat` and `Huffman.dat` with what was in
/// hand when the reading began and nothing else, and remembers which of them
/// the analysis asked for and did not get.
private actor HeldDatabases: MEADataSource {
    let base: any MEADataSource
    let table: FileTable?
    let dictionaries: HuffmanDictionaries?
    private(set) var missed = (fileTable: false, huffman: false)

    init(base: any MEADataSource, table: FileTable?, dictionaries: HuffmanDictionaries?) {
        self.base = base
        self.table = table
        self.dictionaries = dictionaries
    }

    func database() async throws -> MEADatabase {
        try await base.database()
    }

    func fileTable() throws -> FileTable {
        guard let table else {
            missed.fileTable = true
            throw MEADataError.malformed(file: "FileTable.dat (not in hand yet)")
        }
        return table
    }

    func huffmanDictionaries() throws -> HuffmanDictionaries {
        guard let dictionaries else {
            missed.huffman = true
            throw MEADataError.malformed(file: "Huffman.dat (not in hand yet)")
        }
        return dictionaries
    }

    func heldFileTable() -> FileTable? { table }
    func heldHuffmanDictionaries() -> HuffmanDictionaries? { dictionaries }
}
