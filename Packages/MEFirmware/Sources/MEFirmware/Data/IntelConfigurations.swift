import Foundation
import FirmwareCompression

/// Intel's default settings of CSME 11 to 14 — file 6 of the MFS volume,
/// `intel.cfg` — by the firmware build they belong to (`Design/ME_CLEANING.md`
/// §6).
///
/// A field update replaces the code and leaves the old file 6. The signed
/// manifest of `FTPR` holds the SHA-256 of the right one, so a file is chosen
/// by that digest and by nothing else: no version is guessed, and a file that
/// is not the firmware's own cannot be returned.
///
/// The catalogue is one resource, made by `MEFirmwareCLI --intel-cfg` out of
/// stock regions and dumps. It is encoded with a password that stands here in
/// the open: that keeps the content from being indexed and protects nothing.
///
///     "BRIC", UInt16 format, UInt16 count, SHA-256 of the files' run,
///     then encoded: LZMA of that run, count × (UInt32 length, bytes)
///
/// `MERegionCleaner` takes files from it; what is public is for `MEFirmwareCLI`.
public enum IntelConfigurations {
    static let format = 1
    private static let tag = Array("BRIC".utf8)
    private static let password = "ByteRipper intel.cfg"
    /// More than the catalogue comes to; a larger size is a damaged file.
    private static let limit: UInt64 = 64 << 20

    /// The files of the catalogue the app carries; none where it is damaged.
    public static let bundled: [[UInt8]] = {
        guard let url = Bundle.module.url(forResource: "IntelConfigurations", withExtension: "bin",
                                          subdirectory: "IntelConfigurations"),
              let data = try? Data(contentsOf: url) else { return [] }
        return decode([UInt8](data)) ?? []
    }()

    /// The file the manifest of the firmware in `bounds` of `region` names, if
    /// `files` has it. `region` begins at 0.
    static func file(namedIn region: Data, bounds: Range<Int>, from files: [[UInt8]] = bundled) -> [UInt8]? {
        guard let manifest = manifest(in: region, bounds) else { return nil }
        return files.first { isNamed($0, by: manifest) }
    }

    /// File 6 of the volume in `region`, if it is CSME 11 to 14 and the manifest
    /// names the file: what the catalogue is collected from.
    public static func ownFile(in region: Data) -> [UInt8]? {
        let region = Data(region)
        guard let mfs = MERegionCleaner.locate(in: region)?.mfs,
              let volume = MFSParser.parse(in: region, offset: mfs.offset, size: mfs.size),
              let file = volume.files.first(where: { $0.index == 6 }), file.intact, !file.content.isEmpty,
              let major = MERegionCleaner.majorVersion(in: [UInt8](region[meRegion(of: region)])),
              (11...14).contains(major) else { return nil }
        let content = [UInt8](file.content)
        return isFirmwaresOwn(content, in: region, bounds: meRegion(of: region)) ? content : nil
    }

    // MARK: - The catalogue's file

    /// The same files give the same bytes, whatever order they come in.
    public static func encode(_ files: [[UInt8]]) throws -> [UInt8] {
        let sorted = Set(files).sorted { ($0.count, hex($0)) < ($1.count, hex($1)) }
        let joined = sorted.flatMap { little(UInt32($0.count), 4) + $0 }
        return tag + little(UInt32(format), 2) + little(UInt32(sorted.count), 2)
            + [UInt8](Digest.sha256(Data(joined))) + coded(try FirmwareCompression.compress(joined, as: .lzma, effort: .maximum))
    }

    public static func decode(_ bytes: [UInt8]) -> [[UInt8]]? {
        guard bytes.count > 40, Array(bytes[..<4]) == tag, value(bytes, 4, 2) == format,
              let joined = try? FirmwareDecompression.lzma(coded(Array(bytes[40...])), limit: limit).bytes,
              Digest.sha256(Data(joined)) == Data(bytes[8..<40])
        else { return nil }
        var files: [[UInt8]] = [], at = 0
        while at + 4 <= joined.count {
            let length = value(joined, at, 4)
            guard length > 0, length <= joined.count - at - 4 else { return nil }
            files.append(Array(joined[(at + 4)..<(at + 4 + length)]))
            at += 4 + length
        }
        return at == joined.count && files.count == value(bytes, 6, 2) ? files : nil
    }

    /// XOR with SHA-256(password, block number): the same call encodes and decodes.
    private static func coded(_ bytes: [UInt8]) -> [UInt8] {
        var out = bytes
        for start in stride(from: 0, to: bytes.count, by: 32) {
            let key = [UInt8](Digest.sha256(Data(Array(password.utf8) + little(UInt32(start / 32), 4))))
            for index in start..<min(start + 32, bytes.count) { out[index] ^= key[index - start] }
        }
        return out
    }

    // MARK: - The manifest

    /// Whether `file` is the file 6 of the firmware in `bounds` of `data`.
    static func isFirmwaresOwn(_ file: [UInt8], in data: Data, bounds: Range<Int>) -> Bool {
        manifest(in: data, bounds).map { isNamed(file, by: $0) } ?? false
    }

    /// Whether `file` is the file 6 of another build than the firmware in
    /// `region`. Nil where the firmware's manifest is not found, or cannot be
    /// told from one of an update in a BIOS around it.
    static func isForeign(_ file: [UInt8], in region: Data) -> Bool? {
        let region = Data(region)
        guard FlashDescriptor.meRegion(in: region) != nil || !MERegionCleaner.holdsBIOS([UInt8](region))
        else { return nil }
        return manifest(in: region, meRegion(of: region)).map { !isNamed(file, by: $0) }
    }

    /// The ME region where a descriptor names it: a BIOS can hold an update of
    /// another build, with an `FTPR` of its own.
    private static func meRegion(of data: Data) -> Range<Int> {
        guard let region = FlashDescriptor.meRegion(in: data) else { return 0..<data.count }
        return (region.base..<(region.base + region.size)).clamped(to: 0..<data.count)
    }

    /// The head of the `FTPR` code partition, where its manifest is. `data`
    /// begins at 0.
    private static func manifest(in data: Data, _ bounds: Range<Int>) -> Data? {
        var from = bounds.lowerBound
        while let found = data.range(of: Data("$CPD".utf8), in: from..<bounds.upperBound)?.lowerBound {
            let head = found..<min(found + 0x3000, bounds.upperBound)
            if head.count > 16, data[(found + 12)..<(found + 16)] == Data("FTPR".utf8),
               data.range(of: Data("$MN2".utf8), in: head) != nil {
                return Data(data[head])
            }
            from = found + 4
        }
        return nil
    }

    /// The manifest stores the digest in either byte order.
    private static func isNamed(_ file: [UInt8], by manifest: Data) -> Bool {
        [Digest.sha256(Data(file)), Digest.sha384(Data(file))].contains {
            manifest.range(of: $0) != nil || manifest.range(of: Data($0.reversed())) != nil
        }
    }

    private static func hex(_ file: [UInt8]) -> String { Digest.sha256Hex(Data(file)) }

    private static func little(_ value: UInt32, _ count: Int) -> [UInt8] {
        (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) }
    }

    private static func value(_ bytes: [UInt8], _ at: Int, _ count: Int) -> Int {
        (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
    }
}
