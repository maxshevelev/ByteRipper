import Foundation

/// A file the reader gives for the settings a region has lost: a vendor's BIOS,
/// a dump of the same board or an ME region alone (`Design/ME_CLEANING.md` §6).
/// Only files 6 and 7 of its MFS volume are read; whether it is from the same
/// board cannot be told and is not asked.
public struct OEMSettingsSource: Sendable, Equatable {
    /// Why nothing can be taken from a file.
    public enum Unfit: Error, Sendable, Equatable {
        /// No ME region of CSME with a readable MFS volume.
        case noRegion
        /// An update packed for BIOS Guard: the region lies in it in blocks.
        case biosGuard
        /// Another generation, or a variant whose settings go by other numbers.
        case otherGeneration
        /// A BIOS and no descriptor to say where the region ends.
        case unknownBounds
        /// Corporate settings for a Consumer ME: most have no place there.
        case otherVariant
        /// File 6 is wanted, and only the same build has the right one.
        case otherBuild
        /// No file 7. A region no board has run on never had one: a stock region.
        case noSettings(isStock: Bool)
        /// File 6 or 7 does not read whole.
        case damaged
    }

    /// The version of the ME, four numbers with dots.
    public let version: String
    let major: Int
    let platform: Int
    let intel: [UInt8]?
    let oem: [UInt8]?
    let isDamaged: Bool
    let isStock: Bool

    public init(_ file: Data) throws {
        let file = Data(file)
        guard let (image, mfs, bounds) = Self.region(in: file) else {
            throw file.prefix(0x1000).range(of: Data("_AMIPFAT".utf8)) == nil ? Unfit.noRegion : Unfit.biosGuard
        }
        guard bounds != 0..<image.count || !MERegionCleaner.holdsBIOS([UInt8](image)) else { throw Unfit.unknownBounds }
        // Inside the region alone: a BIOS can hold an update of another version.
        guard let version = MERegionCleaner.version(in: [UInt8](image[bounds])),
              let volume = MFSParser.parse(in: image, offset: mfs.offset, size: mfs.size), volume.volumeSignatureValid
        else { throw Unfit.noRegion }
        func stored(_ index: Int) -> MFSLowLevelFile? {
            volume.files.first { $0.index == index && !$0.content.isEmpty }
        }
        let intel = stored(6), oem = stored(7)
        self.version = version.map(String.init).joined(separator: ".")
        major = version[0]
        platform = volume.ftblPlatform
        self.intel = intel.flatMap { $0.intact ? [UInt8]($0.content) : nil }
        self.oem = oem.flatMap { $0.intact ? [UInt8]($0.content) : nil }
        isDamaged = intel?.intact != true || oem?.intact == false
        isStock = !volume.files.contains { $0.index != 6 && $0.index != 7 }
    }

    /// The image from its descriptor on, where there is one, and in it the MFS
    /// partition and the ME region. A vendor's capsule has a header
    /// before the descriptor. No image has more than a few descriptors; a file
    /// made up of them is not searched to its end.
    private static func region(in file: Data) -> (image: Data, mfs: FPTParser.Partition, bounds: Range<Int>)? {
        let signature = Data([0x5A, 0xA5, 0xF0, 0x0F])
        var from = 0, tries = 16
        while tries > 0, let found = file.range(of: signature, in: from..<file.count)?.lowerBound {
            // The slice is not copied until it proves to be a descriptor.
            if found >= 0x10, FlashDescriptor.meRegion(in: file[(found - 0x10)...]) != nil {
                tries -= 1
                let image = Data(file[(found - 0x10)...])
                if let place = MERegionCleaner.locate(in: image) {
                    return (image, place.mfs, place.bounds ?? 0..<image.count)
                }
            }
            from = found + 4
        }
        return MERegionCleaner.locate(in: file).map { (file, $0.mfs, $0.bounds ?? 0..<file.count) }
    }

    /// File 7 in the form `intel`, the firmware's own file 6, asks for, and the
    /// settings this file does not have, by path.
    func settings(for intel: [UInt8], major: Int, platform: Int) throws -> (file: OEMSettingsFile.Written, absent: Set<String>) {
        guard self.major == major, self.platform == platform else { throw Unfit.otherGeneration }
        guard !isDamaged || (oem != nil && self.intel != nil) else { throw Unfit.damaged }
        guard let oem else { throw Unfit.noSettings(isStock: isStock) }
        guard let old = self.intel, let own = OEMSettingsFile.rows(oem, major: major),
              let wanted = OEMSettingsFile.rows(intel, major: major), let before = OEMSettingsFile.rows(old, major: major)
        else { throw Unfit.damaged }
        guard OEMSettingsFile.isOneVariant(before, wanted) else { throw Unfit.otherVariant }
        guard let converted = OEMSettingsFile.converted(oem, from: old, to: intel, major: major)
        else { throw Unfit.damaged }
        let present = Set(own.filter { !$0.isFolder }.map(\.key))
        return (converted, Set(wanted.filter { !$0.isFolder && $0.isOEM }.map(\.key)).subtracting(present))
    }

    /// File 6, where the firmware's manifest names it.
    func intel(namedIn region: Data, bounds: Range<Int>, major: Int) throws -> [UInt8] {
        guard self.major == major else { throw Unfit.otherGeneration }
        guard let intel else { throw Unfit.damaged }
        guard IntelConfigurations.isFirmwaresOwn(intel, in: region, bounds: bounds) else { throw Unfit.otherBuild }
        return intel
    }
}
