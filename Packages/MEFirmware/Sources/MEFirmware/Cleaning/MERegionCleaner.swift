import Foundation

/// Returns an initialized CSME 11–16, 18 or 19 region to the state the
/// factory flashed, from nothing but the region's own bytes.
///
/// The rules, the dumps they were read from and the reasons to refuse are
/// `Design/ME_CLEANING.md`; the section numbers below are that document's. A
/// change here is checked against its pairs again (`MEFirmwareCLI --clean`).
public enum MERegionCleaner {

    /// A stretch of the region the cleaning rewrites.
    public struct Write: Sendable, Equatable {
        /// From the start of the bytes given to `clean`.
        public let offset: Int
        public let bytes: Data
    }

    public struct Outcome: Sendable, Equatable {
        /// The firmware's major version.
        public let major: Int
        /// The partitions that change, in the partition table's order.
        public let areas: [String]
        /// The changed bytes only, ascending and apart from each other.
        public let writes: [Write]
        /// What became of files 6 and 7 of CSME 11 to 14 (§6).
        public let configuration: Configuration

        public init(major: Int, areas: [String], writes: [Write],
                    configuration: Configuration = .init()) {
            self.major = major
            self.areas = areas
            self.writes = writes
            self.configuration = configuration
        }
    }

    public struct Configuration: Sendable, Equatable {
        /// File 6 was another build's: the firmware's own is in its place.
        public var isIntelReplaced = false
        /// File 7 was gone: it is made from the running settings.
        public var isOEMRebuilt = false
        /// Settings the OEM had changed and the firmware's own file 6 does not
        /// have any more, by path, or by number from CSME 13 on.
        public var dropped: [String] = []
        /// The settings that could not be read for that, by path. They hold
        /// Intel's default, the three system ids zeros.
        public var unread: [String] = []
        /// The settings known to come out other than the OEM's on some boards.
        public var uncertain: [String] = []
        /// AMT was in use: what it changed is not told from the OEM's settings.
        public var isAMTUsed = false
        /// Those of `unread` that are not encrypted: lost, or damaged.
        public var lost: [String] = []
        /// File 7 is there and does not read whole.
        public var isOEMDamaged = false
        /// What the reader's file gave. Settings it gave are in neither
        /// `unread` nor `uncertain`.
        public var source: Source?

        public init(isIntelReplaced: Bool = false, isOEMRebuilt: Bool = false, dropped: [String] = [], unread: [String] = [],
                    uncertain: [String] = [], isAMTUsed: Bool = false, lost: [String] = [], isOEMDamaged: Bool = false,
                    source: Source? = nil) {
            self.lost = lost
            self.isOEMDamaged = isOEMDamaged
            self.source = source
            self.isIntelReplaced = isIntelReplaced
            self.isOEMRebuilt = isOEMRebuilt
            self.dropped = dropped
            self.unread = unread
            self.uncertain = uncertain
            self.isAMTUsed = isAMTUsed
        }
    }

    /// What came out of the reader's file (`OEMSettingsSource`).
    public struct Source: Sendable, Equatable {
        /// File 6.
        public var isIntelTaken = false
        /// The whole of file 7.
        public var isOEMTaken = false
        /// Single settings, by path.
        public var settings: [String] = []
        /// The first boot is ordered to close End of Manufacturing by it.
        public var closesManufacturing = false

        public init(isIntelTaken: Bool = false, isOEMTaken: Bool = false, settings: [String] = [],
                    closesManufacturing: Bool = false) {
            self.isIntelTaken = isIntelTaken
            self.isOEMTaken = isOEMTaken
            self.settings = settings
            self.closesManufacturing = closesManufacturing
        }
    }

    /// What `clean` is doing, in this order. A volume without an EFS partition
    /// has no `buildingEFS`.
    public enum Stage: Sendable, Equatable {
        case checking, erasing, buildingMFS, buildingEFS, comparing
    }

    public enum Refusal: Error, Sendable, Equatable {
        /// No partition table with a readable MFS volume.
        case noFileSystem
        /// The table contradicts the region: an area to be written lies outside
        /// the ME region or over another one, is missing, or the MFS volume
        /// declares another size.
        case damagedPartitionTable
        /// The bytes hold a BIOS and no descriptor that says where the ME region
        /// ends.
        case unknownBounds
        /// A generation whose data areas are not worked out (§8). Nil when the
        /// firmware's version could not be read.
        case unsupported(major: Int?)
        /// A generation that is worked out, in a variant that is not.
        case unknownVariant(major: Int)
        /// `UEP` of CSME 14.5 is not as the factory left it, and what a platform
        /// writes there is not known (§3).
        case changedUEP
        /// The region holds no state of a platform: nothing to clean.
        case alreadyClean
        /// A file to be carried over cannot be read whole.
        case damagedFileSystem
        /// The OEM settings, file 7, are gone from the volume or damaged, and
        /// cannot be made from the running ones (§6).
        case noOEMConfiguration(isDamaged: Bool, Cause)
        /// File 6 is not the one the signed manifest names, and the catalogue
        /// does not have that one (§6).
        case foreignIntelConfiguration
        /// `FileTable.dat` is needed for the EFS volume and is not in hand, or
        /// has no table for it.
        case noFileTable
        /// The EFS volume does not read.
        case damagedEFS

        /// Why the running files do not give the OEM settings.
        public enum Cause: Sendable, Equatable {
            /// It is worked out for CSME 11 and 12 alone.
            case generation(Int)
            case unreadable
            /// These are gone, by path.
            case missing([String])
        }
    }

    /// The bytes to write over `region`, which starts at the ME region's start
    /// (or is a whole image). `fileTable` is needed for CSME 15 and 16 alone:
    /// the tables of 18 and later ship with the engine.
    /// `source` gives the OEM settings the region has lost, and nothing else;
    /// `intelSource` gives file 6 alone, as it need not be from the same board.
    /// Where nothing can be had from one, an `OEMSettingsSource.Unfit` is thrown.
    /// `progress` is called on the caller's thread as each stage begins.
    public static func clean(_ region: Data, fileTable: FileTable?, source: OEMSettingsSource? = nil,
                             intelSource: OEMSettingsSource? = nil,
                             progress: (Stage) -> Void = { _ in }) throws -> Outcome {
        try clean(region, fileTable: fileTable, catalogue: nil, given: source, intelSource: intelSource, progress: progress)
    }

    /// `catalogue` stands in for `IntelConfigurations.bundled`.
    static func clean(_ region: Data, fileTable: FileTable?, catalogue: [[UInt8]]?, given: OEMSettingsSource? = nil,
                      intelSource: OEMSettingsSource? = nil,
                      progress: (Stage) -> Void = { _ in }) throws -> Outcome {
        progress(.checking)
        let used = try examine(region)
        let source = used.source, live = used.live, mfs = used.mfs, volume = used.volume
        let major = used.major, region = used.region, platform = volume.ftblPlatform, isNewVolume = used.isNewVolume

        var kept: [(index: Int, content: [UInt8])] = [], configuration = Configuration()
        if !isNewVolume {
            guard let intel = volume.files.first(where: { $0.index == 6 }), !intel.content.isEmpty
            else { throw Refusal.damagedFileSystem }
            guard intel.intact else { throw Refusal.damagedFileSystem }
            let present = [UInt8](intel.content)
            var own = present
            if !IntelConfigurations.isFirmwaresOwn(present, in: region, bounds: used.bounds) {
                if let named = IntelConfigurations.file(namedIn: region, bounds: used.bounds,
                                                        from: catalogue ?? IntelConfigurations.bundled) {
                    own = named
                } else if let intelSource {
                    own = try intelSource.intel(namedIn: region, bounds: used.bounds, major: major)
                    configuration.source = Source(isIntelTaken: true)
                } else {
                    throw Refusal.foreignIntelConfiguration
                }
                configuration.isIntelReplaced = true
            }
            var oem: [UInt8]
            let file = volume.files.first { $0.index == 7 && !$0.content.isEmpty }
            if let file, file.intact {
                oem = [UInt8](file.content)
                if configuration.isIntelReplaced {
                    guard let converted = OEMSettingsFile.converted(oem, from: present, to: own, major: major)
                    else { throw Refusal.damagedFileSystem }
                    oem = converted.stream
                    configuration.dropped = converted.dropped
                }
                oem = SensorConfiguration.carried(into: oem, from: volume.files, major: major, platform: platform)
            } else {
                configuration.isOEMDamaged = file != nil
                oem = try oemSettings(of: volume, old: present, new: own, major: major, given: given,
                                      configuration: &configuration)
            }
            kept = [(6, own), (7, oem)]
        }

        progress(.erasing)
        var image = source
        for partition in live {
            let range = partition.offset..<(partition.offset + partition.size)
            switch partition.name {
            case "IVBP", "FLOG", "PSVN", "FDCR":
                erase(&image, range)
            case "UEP":
                try resetUEP(&image, partition, major: major, platform: platform)
            default:
                break
            }
        }
        progress(.buildingMFS)
        guard let rebuilt = MFSBuilder.volume(size: mfs.size, like: volume, files: kept, major: major)
        else { throw Refusal.damagedFileSystem }
        image.replaceSubrange(mfs.offset..<(mfs.offset + mfs.size), with: rebuilt)
        for mark in used.marks { erase(&image, mark) }
        if isNewVolume, let efs = live.first(where: { $0.name == "EFS" }) {
            progress(.buildingEFS)
            let range = efs.offset..<(efs.offset + efs.size)
            image.replaceSubrange(range, with: try EFSBuilder.emptied(
                Array(source[range]), major: major, platform: platform, dictionary: volume.ftblDictionary,
                fileTable: fileTable))
        }

        progress(.comparing)
        // Whatever the rules above did, nothing outside their areas changes.
        var outside = image
        for area in used.areas { outside.replaceSubrange(area, with: source[area]) }
        guard outside == source else { throw Refusal.damagedPartitionTable }
        let writes = changes(from: source, to: image)
        guard !writes.isEmpty else { throw Refusal.alreadyClean }
        let areas = live.filter { partition in
            writes.contains {
                $0.offset < partition.offset + partition.size
                    && $0.offset + $0.bytes.count > partition.offset
            }
        }.map(\.name)
        return Outcome(major: major, areas: areas, writes: writes, configuration: configuration)
    }

    /// File 7 where the volume has none that reads: from the running files, with
    /// what they do not tell from `given`, or the whole of it from there.
    static func oemSettings(of volume: MFSVolumeInfo, old: [UInt8], new: [UInt8], major: Int,
                                    given: OEMSettingsSource?, configuration: inout Configuration) throws -> [UInt8] {
        let platform = volume.ftblPlatform
        let rebuilt: OEMSettingsFile.Written
        do {
            rebuilt = try OEMSettingsFile.rebuilt(from: volume.files, old: old, new: new, major: major, platform: platform)
        } catch let reason as OEMSettingsFile.NotRebuilt {
            guard let whole = try given?.settings(for: new, major: major, platform: platform) else {
                let cause: Refusal.Cause
                switch reason {
                case .generation: cause = .generation(major)
                case .unreadable: cause = .unreadable
                case .missing(let paths): cause = .missing(paths)
                }
                throw Refusal.noOEMConfiguration(isDamaged: configuration.isOEMDamaged, cause)
            }
            configuration.source = configuration.source ?? Source()
            configuration.source?.isOEMTaken = true
            configuration.source?.closesManufacturing = EOMSetting.isOrdered(in: whole.file.stream, major: major) ?? false
            configuration.dropped = whole.file.dropped
            return SensorConfiguration.carried(into: whole.file.stream, from: volume.files, major: major, platform: platform)
        }
        configuration.isOEMRebuilt = true
        configuration.dropped = rebuilt.dropped
        configuration.isAMTUsed = rebuilt.isAMTUsed
        var stream = rebuilt.stream, taken: Set<String> = []
        if let (file, absent) = try given?.settings(for: new, major: major, platform: platform) {
            taken = Set(rebuilt.unread + rebuilt.uncertain).subtracting(absent)
            guard let joined = OEMSettingsFile.replacing(taken, in: stream, from: file.stream, intel: new, major: major)
            else { throw OEMSettingsSource.Unfit.damaged }
            stream = joined
            configuration.source = configuration.source ?? Source()
            configuration.source?.settings = (rebuilt.unread + rebuilt.uncertain).filter(taken.contains)
            configuration.source?.closesManufacturing = EOMSetting.isOrdered(in: stream, major: major) ?? false
        }
        configuration.unread = rebuilt.unread.filter { !taken.contains($0) }
        configuration.lost = rebuilt.lost.filter { !taken.contains($0) }
        configuration.uncertain = rebuilt.uncertain.filter { !taken.contains($0) }
        return stream
    }

    /// Whether `region` holds no state of a platform. False as well for one
    /// that cannot be cleaned: `clean` says why.
    public static func isClean(_ region: Data) -> Bool {
        do {
            _ = try examine(region)
            return false
        } catch {
            return error as? Refusal == .alreadyClean
        }
    }

    /// Whether `region` holds state of a platform and could be read as such: no
    /// claim about one that cannot be judged, but for a `UEP` of CSME 14.5 that
    /// is not the factory's: that counts as state.
    static func isUsed(_ region: Data) -> Bool { (try? examine(region)) != nil }

    /// A region a platform has run on, of a kind the cleaning is known for.
    private struct Used {
        let region: Data
        let source: [UInt8]
        /// The ME region in `source`.
        let bounds: Range<Int>
        /// Every stretch the cleaning may change: the partitions of `rewritten`
        /// and the marks. Apart from each other and from every other partition.
        let areas: [Range<Int>]
        /// The two marks of CSME 11 (§3).
        let marks: [Range<Int>]
        let live: [FPTParser.Partition]
        let mfs: FPTParser.Partition
        let volume: MFSVolumeInfo
        let major: Int
        let isNewVolume: Bool
    }

    private static func examine(_ region: Data) throws -> Used {
        let region = Data(region), source = [UInt8](region)
        guard let (partitions, mfs, table, bounds) = locate(in: region) else { throw Refusal.noFileSystem }
        guard let bounds = bounds ?? (holdsBIOS(source) ? nil : 0..<source.count)
        else { throw Refusal.unknownBounds }
        guard let volume = MFSParser.parse(in: region, offset: mfs.offset, size: mfs.size),
              volume.volumeSignatureValid else { throw Refusal.noFileSystem }
        guard let major = majorVersion(in: Array(source[bounds])) else { throw Refusal.unsupported(major: nil) }
        let isNewVolume = major >= 15
        guard let platforms = platforms[major] else { throw Refusal.unsupported(major: major) }
        guard platforms.contains(volume.ftblPlatform), mfs.size / pageSize >= 12
        else { throw Refusal.unknownVariant(major: major) }

        // An entry of FFs, in the offset or the size, is a partition that is not there.
        let present = partitions.filter {
            $0.isPlaced && $0.size > 0 && $0.size < 0xFFFF_FFFF
        }
        // The volume says its own size, so a wrong one in the table shows.
        guard volume.volumeSize == MFSBuilder.volumeSize(of: mfs.size, records: volume.fileRecordCount),
              !isNewVolume || present.contains(where: { $0.name == "EFS" })
        else { throw Refusal.damagedPartitionTable }
        let marks = major == 11 ? present.filter { $0.name == "PSVN" }.flatMap { psvn in
            [0x7D, 0x57].map { (psvn.offset - $0)..<(psvn.offset - $0 + 5) }
        } : []
        let areas = present.filter { rewritten.contains($0.name) }.map(extent) + marks
        let others = present.filter { !rewritten.contains($0.name) }.map { partition in
            let range = extent(partition)
            // CSME 11 builds give DLMP, 0x2000 bytes before MFS, the size 0x3000.
            guard major == 11, partition.name == "DLMP", partition.size == 0x3000,
                  mfs.offset - partition.offset == 0x2000 else { return range }
            return range.lowerBound..<mfs.offset
        } + [table]
        for (index, area) in areas.enumerated() {
            guard area.lowerBound >= bounds.lowerBound, area.upperBound <= bounds.upperBound,
                  !others.contains(where: { $0.overlaps(area) }),
                  !areas[(index + 1)...].contains(where: { $0.overlaps(area) })
            else { throw Refusal.damagedPartitionTable }
        }

        let live = present.filter { $0.offset + $0.size <= source.count }
        guard isInitialized(source, live, marks: marks, volume: volume, major: major)
        else { throw Refusal.alreadyClean }
        return Used(region: region, source: source, bounds: bounds, areas: areas, marks: marks, live: live,
                    mfs: mfs, volume: volume, major: major, isNewVolume: isNewVolume)
    }

    /// The partitions the cleaning changes (§3).
    private static let rewritten: Set<String> = ["MFS", "EFS", "IVBP", "FLOG", "PSVN", "FDCR", "UEP"]

    private static func extent(_ partition: FPTParser.Partition) -> Range<Int> {
        partition.offset..<(partition.offset + partition.size)
    }

    /// A UEFI firmware volume's header begins a page: its signature is at 0x28.
    static func holdsBIOS(_ bytes: [UInt8]) -> Bool {
        let signature = Array("_FVH".utf8)
        return stride(from: 0x28, to: max(0x28, bytes.count - 4), by: 0x1000).contains {
            bytes[$0..<($0 + 4)].elementsEqual(signature)
        }
    }

    // MARK: - What is there

    static let pageSize = 0x2000

    static var supportedVersions: Set<Int> { Set(platforms.keys) }

    /// The versions worked out, and the platforms their volumes name.
    private static let platforms: [Int: Set<Int>] = [
        11: [0x00], 12: [0x00], 13: [0x01, 0x11], 14: [0x02, 0x05], 15: [0x04], 16: [0x10], 18: [0x12], 19: [0x12],
    ]

    /// The partitions, the MFS volume among them, the table's own bytes, and the
    /// ME region where a descriptor says it.
    static func locate(in region: Data) -> (all: [FPTParser.Partition], mfs: FPTParser.Partition,
                                            table: Range<Int>, bounds: Range<Int>?)? {
        let bounds = FlashDescriptor.meRegion(in: region)
            .map { $0.base..<min($0.base + $0.size, region.count) }
        var from = bounds?.lowerBound ?? 0
        let end = min(bounds?.upperBound ?? region.count, region.count)
        while from < end, let anchor = FPTParser.findAnchor(in: region, in: from..<end) {
            if let table = FPTParser.decode(region, anchor: anchor),
               let mfs = table.partitions.first(where: { $0.name == "MFS" }),
               mfs.offset > 0, mfs.size >= pageSize, mfs.offset + mfs.size <= region.count,
               MFSParser.parse(in: region, offset: mfs.offset, size: mfs.size) != nil {
                return (table.partitions, mfs, anchor..<(anchor + 0x20 * (1 + table.partitions.count)), bounds)
            }
            from = anchor + 4
        }
        return nil
    }

    /// The major version in the manifest of the `FTPR` code partition; CSME 18
    /// and later have none, and carry the version in `RBEP`.
    static func majorVersion(in bytes: [UInt8]) -> Int? {
        majorVersion(ofPartition: "FTPR", in: bytes) ?? majorVersion(ofPartition: "RBEP", in: bytes)
    }

    private static func majorVersion(ofPartition name: String, in bytes: [UInt8]) -> Int? {
        version(ofPartition: name, in: bytes)?.first
    }

    /// Major, minor, hotfix and build of the first `FTPR` in `bytes`.
    static func version(in bytes: [UInt8]) -> [Int]? { version(ofPartition: "FTPR", in: bytes) }

    /// The version of the firmware in `region`, four numbers with dots.
    public static func version(of region: Data) -> String? {
        let region = Data(region)
        guard let place = locate(in: region) else { return nil }
        let bounds = place.bounds ?? 0..<region.count
        return version(in: [UInt8](region[bounds]))?.map(String.init).joined(separator: ".")
    }

    private static func version(ofPartition name: String, in bytes: [UInt8]) -> [Int]? {
        let directory = Array("$CPD".utf8), manifest = Array("$MN2".utf8)
        var at = 0
        while let found = firstIndex(of: directory, in: bytes, from: at, to: bytes.count) {
            if found + 16 <= bytes.count, Array(bytes[(found + 12)..<(found + 16)]) == Array(name.utf8),
               let tag = firstIndex(of: manifest, in: bytes, from: found,
                                    to: min(found + 0x3000, bytes.count)),
               tag + 16 <= bytes.count {
                return stride(from: tag + 8, to: tag + 16, by: 2).map { Int(bytes[$0]) | Int(bytes[$0 + 1]) << 8 }
            }
            at = found + 4
        }
        return nil
    }

    private static func firstIndex(of pattern: [UInt8], in bytes: [UInt8],
                                   from: Int, to end: Int) -> Int? {
        bytes.withUnsafeBufferPointer { buffer in
            var i = from
            while i + pattern.count <= end {
                if buffer[i] == pattern[0],
                   (1..<pattern.count).allSatisfy({ buffer[i + $0] == pattern[$0] }) { return i }
                i += 1
            }
            return nil
        }
    }

    private static func isInitialized(_ bytes: [UInt8], _ live: [FPTParser.Partition],
                                      marks: [Range<Int>], volume: MFSVolumeInfo, major: Int) -> Bool {
        if volume.files.contains(where: { !(major < 15 && ($0.index == 6 || $0.index == 7)) }) {
            return true
        }
        if marks.contains(where: { bytes[$0].contains { $0 != 0xFF } }) { return true }
        return live.contains { partition in
            var range = partition.offset..<(partition.offset + partition.size)
            switch partition.name {
            case "IVBP", "FLOG", "FDCR", "PSVN": break
            case "EFS" where major >= 15:
                // The factory's System page is the first of its kind, in order.
                guard let efs = EFSParser.parse(in: Data(bytes[range]), offset: 0, size: range.count,
                                                absoluteOffset: 0, mfsDictionary: volume.ftblDictionary)
                else { return true }  // cleaning it says that it is damaged
                return efs.revision != 1 || efs.dataPageOrder.enumerated().contains { $0.offset != Int($0.element) }
            case "UEP":
                // Factory tools may erase the second half and leave the bits (§7).
                if let rule = uepRule(major: major, platform: volume.ftblPlatform), rule.bits.isEmpty {
                    return !isFactoryUEP(bytes, partition, end: rule.end)
                }
                if hasPlatformBits(bytes, partition, major: major, platform: volume.ftblPlatform) { return true }
                range = min(range.lowerBound + 0x1000, range.upperBound)..<range.upperBound
            default: return false
            }
            return bytes[range].contains { $0 != 0xFF }
        }
    }

    // MARK: - What is written

    private static func erase(_ image: inout [UInt8], _ range: Range<Int>) {
        for index in range { image[index] = 0xFF }
    }

    /// What a platform sets in the first half of `UEP`: the bits to clear and
    /// where the checksummed part ends (§3). No bits: which ones is not known.
    private struct UEPRule {
        let bits: [(offset: Int, mask: UInt8)]
        let end: Int
    }

    private static func uepRule(major: Int, platform: Int) -> UEPRule? {
        func at(_ offsets: [Int], _ mask: UInt8) -> [(offset: Int, mask: UInt8)] {
            offsets.map { ($0, mask) }
        }
        let shared = at([0x69, 0x14D, 0x231], 0x04) + at([0x80, 0x1AC, 0x21C], 0x01)
            + at([0x114, 0x200, 0x2E0], 0x07)
        switch major {
        case 14 where platform == 5: return UEPRule(bits: [], end: 0x108)
        case 12, 14: return UEPRule(bits: at([0xC8, 0x158, 0x1E8], 0x03), end: 0x208)
        case 13: return UEPRule(bits: at([0x7C, 0x15C, 0x238], 0x03), end: 0x308)
        case 15: return UEPRule(bits: shared, end: 0x308)
        case 16: return UEPRule(bits: shared + at([0x72, 0x236, 0x2F2], 0x10), end: 0x308)
        case 18: return UEPRule(bits: at([0x56], 0x20) + at([0x58, 0x9C], 0x01), end: 0x208)
        case 19: return UEPRule(bits: at([0x38], 0x40) + at([0x3C, 0xAA], 0x01), end: 0x188)
        default: return nil
        }
    }

    /// Whether the first half carries a platform's bits. Under a wrong checksum
    /// they count as well, and cleaning refuses; another layout of CSME 13 does not.
    private static func hasPlatformBits(_ bytes: [UInt8], _ partition: FPTParser.Partition,
                                        major: Int, platform: Int) -> Bool {
        let base = partition.offset
        guard let rule = uepRule(major: major, platform: platform), partition.size == 0x2000,
              bytes[base..<(base + 4)].elementsEqual("$UEP".utf8),
              major != 13 || rule.bits.allSatisfy({ bytes[base + $0.offset] & ~$0.mask == 0 })
        else { return false }
        return rule.bits.contains { bytes[base + $0.offset] & $0.mask != 0 }
    }

    /// Whether a `UEP` whose bits are not known is as the factory left it: empty,
    /// or a table that ends at `end` under its checksum and nothing behind it.
    private static func isFactoryUEP(_ bytes: [UInt8], _ partition: FPTParser.Partition, end: Int) -> Bool {
        let base = partition.offset, range = extent(partition)
        if !bytes[range].contains(where: { $0 != 0xFF }) { return true }
        return partition.size == 0x2000 && bytes[base..<(base + 4)].elementsEqual("$UEP".utf8)
            && !bytes[(base + end)..<range.upperBound].contains { $0 != 0xFF }
            && MFSBuilder.crc16(bytes[(base + 6)..<(base + end)]) == UInt16(bytes[base + 4]) | UInt16(bytes[base + 5]) << 8
    }

    /// The platform's bits cleared and its second half erased (§3).
    private static func resetUEP(_ image: inout [UInt8], _ partition: FPTParser.Partition,
                                 major: Int, platform: Int) throws {
        let base = partition.offset
        guard image[extent(partition)].contains(where: { $0 != 0xFF }) else { return }
        guard let rule = uepRule(major: major, platform: platform), partition.size == 0x2000,
              image[base..<(base + 4)].elementsEqual("$UEP".utf8)
        else { throw Refusal.unknownVariant(major: major) }
        if rule.bits.isEmpty {
            guard isFactoryUEP(image, partition, end: rule.end) else { throw Refusal.changedUEP }
            return
        }
        // Never written and without a platform's bits: the factory's.
        guard image[(base + 0x1000)..<(base + 0x2000)].contains(where: { $0 != 0xFF })
                || rule.bits.contains(where: { image[base + $0.offset] & $0.mask != 0 }) else { return }
        let stored = UInt16(image[base + 4]) | UInt16(image[base + 5]) << 8
        // Another layout than the one the rule was read from ends elsewhere, or
        // (one CSME 13 dump) keeps something else at these offsets.
        guard MFSBuilder.crc16(image[(base + 6)..<(base + rule.end)]) == stored,
              major != 13 || rule.bits.allSatisfy({ image[base + $0.offset] & ~$0.mask == 0 })
        else { throw Refusal.unknownVariant(major: major) }
        for bit in rule.bits { image[base + bit.offset] &= ~bit.mask }
        erase(&image, (base + rule.end)..<(base + 0x2000))
        let crc = MFSBuilder.crc16(image[(base + 6)..<(base + rule.end)])
        image[base + 4] = UInt8(crc & 0xFF)
        image[base + 5] = UInt8(crc >> 8)
    }

    /// The bytes that differ, with gaps shorter than a row closed: a list of
    /// single bytes would be a longer transaction than the bytes themselves.
    private static func changes(from old: [UInt8], to new: [UInt8]) -> [Write] {
        var ranges: [Range<Int>] = []
        old.withUnsafeBufferPointer { a in
            new.withUnsafeBufferPointer { b in
                for i in 0..<min(a.count, b.count) where a[i] != b[i] {
                    if let last = ranges.last, i - last.upperBound < 16 {
                        ranges[ranges.count - 1] = last.lowerBound..<(i + 1)
                    } else {
                        ranges.append(i..<(i + 1))
                    }
                }
            }
        }
        return ranges.map { Write(offset: $0.lowerBound, bytes: Data(new[$0])) }
    }
}
