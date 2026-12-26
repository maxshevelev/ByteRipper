import Foundation

/// Opens the access rights in a flash descriptor, as Flash Image Tool's
/// unlocked images have them, and takes End of Manufacturing out of the ME
/// configuration: with the order left in, the first boot closes Manufacturing
/// whatever the rights say.
///
/// The rules and the dumps they were read from are `Design/ME_STRUCTURES.md`,
/// "Opening the descriptor".
public enum DescriptorUnlocker {

    public enum EOM: Sendable, Equatable {
        /// The configuration ordered it, and no longer does.
        case cleared
        case alreadyOff
        /// No setting that can be read: file 7 is gone, or a checksum is wrong.
        case notFound
    }

    public struct Outcome: Sendable, Equatable {
        public let major: Int
        /// Whether the rights change: false where only the setting does.
        public let opensRights: Bool
        public let eom: EOM
        /// A platform has run on the region. Its file system keeps a copy of the
        /// setting that only the engine can sign, so it stays as it is.
        public let isInitialized: Bool
        /// From the start of the image.
        public let descriptorWrites: [MERegionCleaner.Write]
        /// From the start of the bytes given as the region.
        public let regionWrites: [MERegionCleaner.Write]

        public init(major: Int, opensRights: Bool, eom: EOM, isInitialized: Bool,
                    descriptorWrites: [MERegionCleaner.Write], regionWrites: [MERegionCleaner.Write]) {
            self.major = major
            self.opensRights = opensRights
            self.eom = eom
            self.isInitialized = isInitialized
            self.descriptorWrites = descriptorWrites
            self.regionWrites = regionWrites
        }
    }

    public enum Refusal: Error, Sendable, Equatable {
        /// The image does not begin with a flash descriptor.
        case noDescriptor
        /// The descriptor, or a copy of it, does not have its parts where every
        /// known one has them.
        case damagedDescriptor
        /// Rights of a generation that is not worked out. Nil when the
        /// firmware's version could not be read.
        case unsupported(major: Int?)
        /// The rights are open and nothing orders End of Manufacturing.
        case alreadyUnlocked
    }

    /// How much of the image's start holds every copy of the descriptor.
    public static let descriptorLength = 0x4000
    private static let copyStep = 0x1000

    /// `descriptor` is the image's first `descriptorLength` bytes, `region` the
    /// ME region.
    public static func unlock(descriptor: Data, region: Data) throws -> Outcome {
        let descriptor = Data(descriptor), region = Data(region)
        let copies = try masterSections(in: descriptor)
        guard let major = MERegionCleaner.majorVersion(in: [UInt8](region)) else {
            throw Refusal.unsupported(major: nil)
        }
        // Before CSME 11 a master's word is laid out differently.
        guard MERegionCleaner.supportedVersions.contains(major) else { throw Refusal.unsupported(major: major) }

        let bytes = [UInt8](descriptor)
        var rights: [MERegionCleaner.Write] = []
        for section in copies {
            for at in stride(from: section, to: section + 4 * masters(major), by: 4) {
                let word = [UInt8](bytes[at..<(at + 4)])
                // The low byte is reserved on CSME 11 and extends the masks later.
                let open = [major == 11 ? word[0] : 0xFF, 0xFF, 0xFF, 0xFF]
                // A word of zeros is a master the chipset does not have.
                guard word != [0, 0, 0, 0], word != open else { continue }
                rights.append(MERegionCleaner.Write(offset: at, bytes: Data(open)))
            }
        }

        let setting = eomSetting(in: region, major: major)
        let clearing = setting?.clearing ?? []
        guard !rights.isEmpty || !clearing.isEmpty else { throw Refusal.alreadyUnlocked }
        return Outcome(
            major: major, opensRights: !rights.isEmpty,
            eom: setting.map { $0.isOn ? .cleared : .alreadyOff } ?? .notFound,
            isInitialized: MERegionCleaner.isUsed(region),
            descriptorWrites: rights,
            regionWrites: clearing.map { MERegionCleaner.Write(offset: $0.offset, bytes: Data($0.bytes)) })
    }

    /// The setting the build wrote, or nil where it cannot be read.
    static func eomSetting(in region: Data, major: Int) -> EOMSetting? {
        guard let (partitions, mfs, _, _) = MERegionCleaner.locate(in: region) else { return nil }
        if major >= 15 {
            return partitions.first { $0.name == "FITC" && $0.isPlaced && $0.size > 0 }
                .flatMap { EOMSetting.inPartition(region, range: $0.offset..<($0.offset + $0.size)) }
        }
        return MFSParser.parse(in: region, offset: mfs.offset, size: mfs.size)
            .flatMap { EOMSetting.inFileSystem(region, volume: $0, offset: mfs.offset, major: major) }
    }

    /// BIOS, ME, GbE, one unused, EC, and one more from CSME 18.
    private static func masters(_ major: Int) -> Int { major >= 18 ? 6 : 5 }

    /// Where the master words of every copy of the descriptor are: CSME 18 and
    /// later keep a second one a page after the first.
    ///
    /// The descriptor says itself where its parts are, and every image of CSME 11
    /// to 20 at hand (over 700) has them in the same places. Only those are
    /// written: a damaged address would lead into the straps or the region
    /// table. A copy that differs refuses the whole, or it would stay locked.
    private static func masterSections(in data: Data) throws -> [Int] {
        let bytes = [UInt8](data), section = 0x80
        func hasSignature(_ base: Int) -> Bool {
            base + copyStep <= bytes.count && bytes[(base + 0x10)..<(base + 0x14)].elementsEqual([0x5A, 0xA5, 0xF0, 0x0F])
        }
        func check(_ base: Int) throws -> Int {
            func address(_ at: Int) -> Int { Int(bytes[base + at]) << 4 }
            // Components, regions, masters, and the two tables of straps.
            guard address(0x14) == 0x30, address(0x16) == 0x40, address(0x18) == section,
                  address(0x1A) >= section + 4 * 6, address(0x1C) >= section + 4 * 6
            else { throw Refusal.damagedDescriptor }
            return base + section
        }
        guard hasSignature(0) else { throw Refusal.noDescriptor }
        let first = try check(0)
        // The descriptor region's own last page, from the region table.
        let pages = (Int(bytes[0x42]) | Int(bytes[0x43] & 0x7F) << 8) + 1
        let end = min(pages * copyStep, bytes.count)
        return try [first] + stride(from: copyStep, to: max(end, copyStep), by: copyStep)
            .filter(hasSignature).map(check)
    }
}
