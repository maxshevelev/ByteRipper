import Foundation

/// The sensor hub's configuration, `/home/ish_srv/INTC_pdt`: the one file whose
/// running copy goes back into a file 7 the dump still has
/// (`Design/ME_CLEANING.md` §4; one that is gone is `OEMSettingsFile`'s).
///
/// It is stored unencrypted, and on boards with sensors it differs from one
/// board to the next of a model. Flash Image Tool keeps the running copy too.
enum SensorConfiguration {
    /// The file's number on the generations that name files by number.
    private static let fileID = 0x1000_2100, fileIndex = 257
    private static let folder = "ish_srv", name = "INTC_pdt"
    /// What identifies the form of the content: a tag, the length, a second tag.
    private static let headerLength = 8

    /// `oem` (file 7) with the running copy in place of the built one. `oem`
    /// itself where there is no running copy, or it is not of the same form and
    /// length: no build shows what the tool does with such a one.
    static func carried(into oem: [UInt8], from files: [MFSLowLevelFile],
                        major: Int, platform: Int) -> [UInt8] {
        guard let place = place(in: Data(oem), major: major),
              place.count >= headerLength, place.upperBound <= oem.count,
              let running = running(in: files, major: major, platform: platform),
              // Behind the content comes the engine's own integrity table.
              running.count >= place.count,
              running.prefix(headerLength).elementsEqual(oem[place].prefix(headerLength)),
              Int(oem[place.lowerBound + 2]) | Int(oem[place.lowerBound + 3]) << 8 == place.count
        else { return oem }
        var out = oem
        out.replaceSubrange(place, with: running.prefix(place.count))
        return out
    }

    /// Where the built copy lies in file 7.
    private static func place(in oem: Data, major: Int) -> Range<Int>? {
        if major >= 13 {
            return MFSParser.decodeConfigIDRecords(oem)?.first { $0.fileID == fileID }
                .map { $0.offset..<($0.offset + $0.size) }
        }
        var path: [String] = []
        for record in MFSParser.decodeConfigRecords(oem) ?? [] {
            if record.isFolder {
                if record.name == ".." { _ = path.popLast() } else { path.append(record.name) }
            } else if record.name == name, path == ["home", folder], !record.encryption {
                return record.offset..<(record.offset + record.size)
            }
        }
        return nil
    }

    private static func running(in files: [MFSLowLevelFile], major: Int, platform: Int) -> Data? {
        var index: Int? = fileIndex
        if major < 13 {
            let home = MFSHomeDecoder.homeDirectory(files: files, variant: "CSME", major: major,
                                                    minor: 0, hotfix: 0, platform: platform)
            index = home?.entries.first { $0.isFolder && $0.name == folder }?
                .children.first { !$0.isFolder && $0.name == name && !$0.encryptionProtection }?.fileIndex
        }
        return files.first { $0.index == index && $0.intact }?.content
    }
}
