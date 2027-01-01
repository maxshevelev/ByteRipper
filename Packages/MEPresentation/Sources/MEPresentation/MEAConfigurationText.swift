import Foundation
import HexText
import Localization
import MEFirmware

/// The «Configuration» tab's words: the value of one configuration setting in
/// one of the two copies, and the heading of the file they belong to. Ours —
/// MFIT's panel is the only other place a setting is shown this way — and the
/// value is written the way MFIT writes it: the label its database gives a
/// number where it has one, the number itself where it does not.
extension MEAText {
    /// The two copies of a configuration file, as the tab's column headings
    /// name them: the OEM Configuration partition's record, and the ME file
    /// system's own file. Both are the trade's words — the same in every
    /// language, as `$FPT` and `MFS` are — and they are the names MFIT's own
    /// panel uses, which is what a reader looking from one tool to the other
    /// has to go by.
    public static func configurationFITC(in language: AppLanguage) -> String {
        L("FITC", in: language)
    }

    public static func configurationMFS(in language: AppLanguage) -> String {
        L("MFS", in: language)
    }

    /// The first column where the image holds no OEM settings: what is in it
    /// then is Intel's defaults, not the OEM's.
    public static func configurationIntel(in language: AppLanguage) -> String {
        L("Intel", in: language)
    }

    /// What each column holds, in a few words under its name.
    public static func configurationFITCDetail(in language: AppLanguage) -> String {
        L("OEM settings", in: language)
    }

    public static func configurationMFSDetail(in language: AppLanguage) -> String {
        L("working settings", in: language)
    }

    public static func configurationIntelDetail(in language: AppLanguage) -> String {
        L("defaults", in: language)
    }

    /// The heading over the settings' names.
    public static func configurationParameter(in language: AppLanguage) -> String {
        L("Parameter", in: language)
    }

    /// What the tab says above its rows where the OEM's settings are missing; the second sentence only
    /// where there is an Intel column to speak of.
    public static func configurationOEMMissing(hasIntelColumn: Bool, in language: AppLanguage) -> String {
        let missing = L("This dump has no readable OEM settings (fitc.cfg).", in: language)
        guard hasIntelColumn else { return missing }
        return missing + " " + L("The Intel column shows Intel's defaults.", in: language)
    }

    /// What the tab says where Intel's defaults are another build's.
    public static func configurationIntelForeign(in language: AppLanguage) -> String {
        L("Intel's default settings (intel.cfg) are from another version of the ME. The likely cause is a BIOS or ME update.", in: language)
    }

    /// What the tab says where the generation's map has not met a dump yet.
    public static func configurationUntried(major: Int, in language: AppLanguage) -> String {
        L("The layout of the CSME %1$@ settings is taken from Flash Image Tool and has not been checked against a dump. Values may be wrong.", in: language, String(major))
    }

    /// What the MFS column shows for a file the engine keeps encrypted.
    public static func configurationEncrypted(in language: AppLanguage) -> String {
        L("encrypted", in: language)
    }

    /// What a column shows where that copy of the file is not there at all: an
    /// image that has never completed a first boot has no file system copy, and
    /// one whose OEM Configuration partition is empty has no build copy. A dash
    /// rather than a zero — zero is a value, and this is its absence.
    public static let configurationAbsent = "—"

    /// One setting's value as one column reads it, or nil where that copy of
    /// the file does not carry the setting at all. `layout` is the setting as
    /// the generation's map lays it out, which decides how the number reads: a
    /// bitfield or a single byte as a number, a wider field in hex, and a
    /// number the map enumerates by its label. A setting whose layout the map
    /// does not have — a file of another shape — reads as its number and claims
    /// nothing more.
    public static func configurationValue(_ setting: ConfigurationSetting?,
                                          layout: MEConfigurationMap.Setting?,
                                          in language: AppLanguage) -> String? {
        guard let setting else { return nil }
        if layout?.text == true, let text = text(of: setting) { return text }
        guard let number = setting.number else {
            // Wider than eight bytes: the bytes themselves, in hex.
            return setting.bytes
        }
        if let label = layout?.options?[number] { return label }
        // Written the way MFIT writes it: a number of its own in hex (`0x02` is
        // how its byte fields read in its own panel), everything else as it is.
        let hex = layout?.hex ?? (setting.bytes != nil)
        return hex ? number.hexNumber : String(number)
    }

    /// A text field's characters: the bytes as they stand, cut at the first
    /// null. MFIT stores these as a null-terminated `String`, and what follows
    /// the terminator is the rest of the field, not text.
    ///
    /// Nil where the value did not come as bytes at all — a field of eight
    /// bytes or fewer, which no text setting of any of these platforms is —
    /// which leaves the number to be read as one.
    private static func text(of setting: ConfigurationSetting) -> String? {
        guard let hex = setting.bytes else { return nil }
        var characters: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            guard let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex),
                  let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            if byte == 0 { break }
            characters.append(byte)
            index = next
        }
        return String(decoding: characters, as: UTF8.self)
    }

    /// The quiet half of a configuration file's heading: where the file lives,
    /// without the `/home` every one of these paths begins with, and how long
    /// it is. The length is the number alone, in decimal — two copies of a file
    /// are the same length, and the bytes are not what the row is read for.
    ///
    /// The other half is the file's own name (`ConfigurationFile.alias`), which
    /// the tab draws in bold against this.
    public static func configurationFileDetail(_ file: ConfigurationFile,
                                               in language: AppLanguage) -> String {
        let path = file.path.hasPrefix("/home/")
            ? String(file.path.dropFirst("/home".count))
            : file.path
        let size = file.mfs?.size ?? file.fitc?.size ?? 0
        return L("%1$@, %2$@ bytes", in: language, path, size)
    }

    /// The mark MFIT puts on a setting it fills in itself rather than taking
    /// from a build (`process_type: Auto`). A property of the setting rather
    /// than of either copy of it, so it stands beside the setting's name.
    public static func configurationAuto(_ auto: Bool, in language: AppLanguage) -> String {
        auto ? L("auto", in: language) : ""
    }

    /// What placed a setting the tool places conditionally — `eSpiEnabled = No`
    /// — and `, assumed` where the branch was told from the files the image
    /// carries rather than from the condition's own value. The identifier and
    /// the option word are the tool's, as every other word in these rows is.
    public static func configurationCondition(_ condition: ConfigurationCondition,
                                              in map: MEConfigurationMap,
                                              language: AppLanguage) -> String {
        var text = L("%1$@ = %2$@", in: language, condition.name,
                     conditionWord(condition, in: map))
        if condition.assumed { text = L("%1$@, assumed", in: language, text) }
        return text
    }

    /// What switches a setting off in this image: `disabled by eSpiEnabled = Yes`.
    public static func configurationDisabled(_ condition: ConfigurationCondition,
                                             in map: MEConfigurationMap,
                                             language: AppLanguage) -> String {
        L("disabled by %1$@", in: language,
          configurationCondition(condition, in: map, language: language))
    }

    /// The word a condition's number stands for, where the tool's own value
    /// class says — `NoYesValues`' `No` for 0 — and the number otherwise.
    private static func conditionWord(_ condition: ConfigurationCondition,
                                      in map: MEConfigurationMap) -> String {
        let setting = map.files.flatMap(\.settings).first { $0.name == condition.name }
        return setting?.options?[condition.value] ?? String(condition.value)
    }
}
