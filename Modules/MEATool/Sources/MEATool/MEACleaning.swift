import Foundation
import LocalizedText
import MEFirmware
import MEReads
import ToolModuleCore

/// Clear ME: what `MERegionCleaner` works out, as one step to undo, and
/// what the reader is told before it is written or instead of it
/// (`Design/ME_CLEANING.md`). The panel's Clear ME and an agent's `me_clear`
/// both work from it.
public enum MEACleaning {
    public struct Plan: Sendable {
        public let writes: [ToolTransaction.Write]
        public let outcome: MERegionCleaner.Outcome
    }

    /// What the sheet lists while the changes are worked out, in this order.
    /// Worded as what they are, preparation: nothing is written to the file
    /// before the user agrees, and the steps stay in sight beside the question.
    public enum Step: Sendable {
        case reading, layoutTable, checking, erasing, buildingMFS, buildingEFS, comparing

        init(_ stage: MERegionCleaner.Stage) {
            switch stage {
            case .checking: self = .checking
            case .erasing: self = .erasing
            case .buildingMFS: self = .buildingMFS
            case .buildingEFS: self = .buildingEFS
            case .comparing: self = .comparing
            }
        }

        public var title: LocalizedText {
            switch self {
            case .reading: return L("Read the ME region")
            case .layoutTable: return L("Load the EFS layout table")
            case .checking: return L("Check the firmware version and the file system")
            case .erasing: return L("Find the ME's working data outside the file system")
            case .buildingMFS: return L("Prepare a clean MFS volume")
            case .buildingEFS: return L("Prepare a clean EFS volume")
            case .comparing: return L("Check that only the ME's working data changes")
            }
        }
    }

    /// Only CSME 15 and 16 need the EFS layout table, and it may be a download.
    private static func needsLayoutTable(_ major: Int) -> Bool { major == 15 || major == 16 }

    public static func steps(major: Int) -> [Step] {
        [.reading] + (needsLayoutTable(major) ? [.layoutTable] : [])
            + [.checking, .erasing, .buildingMFS] + (major >= 15 ? [.buildingEFS] : []) + [.comparing]
    }

    /// Off the main actor. Throws a `MERegionCleaner.Refusal`, an
    /// `OEMSettingsSource.Unfit` where `given` has nothing to give, or what
    /// reading the file threw. `major` is the analysis's version of the firmware.
    public static func plan(_ snapshot: any ToolContentReader, meRegion: Range<UInt64>?, major: Int,
                     source: any MEADataSource, given: OEMSettingsSource? = nil,
                     intelSource: OEMSettingsSource? = nil,
                     progress: @escaping @Sendable (Step) -> Void) async throws -> Plan {
        try await Task.detached(priority: .userInitiated) {
            progress(.reading)
            let region = try MEReads.regionBytes(snapshot, meRegion)
            let base = UInt64(MEReads.regionBase(meRegion))
            var table: FileTable?
            if needsLayoutTable(major) {
                progress(.layoutTable)
                table = try? await source.fileTable()
            }
            let outcome = try MERegionCleaner.clean(region, fileTable: table, source: given, intelSource: intelSource) { progress(Step($0)) }
            let writes = outcome.writes.map {
                ToolTransaction.Write(offset: base + UInt64($0.offset), bytes: [UInt8]($0.bytes))
            }
            return Plan(writes: writes, outcome: outcome)
        }.value
    }

    /// The version of the firmware, four numbers. Off the main actor.
    public static func version(_ snapshot: any ToolContentReader, meRegion: Range<UInt64>?) async -> String? {
        await Task.detached(priority: .userInitiated) {
            (try? MEReads.regionBytes(snapshot, meRegion)).flatMap(MERegionCleaner.version(of:))
        }.value
    }

    /// Whether the region holds nothing of a board. Off the main actor; false
    /// when it cannot be read, so that the button is there to say why.
    public static func isClean(_ snapshot: any ToolContentReader, meRegion: Range<UInt64>?) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            (try? MEReads.regionBytes(snapshot, meRegion)).map(MERegionCleaner.isClean) ?? false
        }.value
    }

    /// One line of the question Unlock FD asks.
    public struct Line: Sendable {
        public let text: LocalizedText
        public var isWarning = false
    }

    // MARK: - What the question says

    static func areas(_ outcome: MERegionCleaner.Outcome) -> LocalizedText {
        L("Areas to be cleaned: %1$@.", outcome.areas.joined(separator: ", "))
    }

    /// `file` and `intelFile` are the names of the files the reader chose.
    static func changes(_ outcome: MERegionCleaner.Outcome, file: String, intelFile: String) -> [LocalizedText] {
        let configuration = outcome.configuration, given = configuration.source
        var lines = [areas(outcome)]
        if given?.isOEMTaken == true {
            lines.append(L("The OEM settings will be taken from %1$@.", file))
        } else if !configuration.isOEMRebuilt {
            lines.append(L("The OEM settings will be kept."))
        } else if given?.settings.isEmpty == false {
            lines.append(L("The OEM settings will be restored from the MFS working files, the missing ones taken from %1$@.", file))
        } else {
            lines.append(configuration.unread.isEmpty
                ? L("The OEM settings will be restored from the MFS working files.")
                : L("The OEM settings will be restored from the MFS working files, the missing ones get Intel's defaults."))
        }
        if given?.isIntelTaken == true {
            lines.append(L("Intel's default settings (intel.cfg) will be taken from %1$@.", intelFile))
        } else if configuration.isIntelReplaced {
            lines.append(L("Intel's default settings (intel.cfg) are from another build of the ME and will be replaced with those for this version."))
        }
        return lines
    }

    static func warnings(_ outcome: MERegionCleaner.Outcome, manufacturing: ManufacturingState?) -> [LocalizedText] {
        let configuration = outcome.configuration
        var lines: [LocalizedText] = []
        if !configuration.dropped.isEmpty {
            lines.append(L("The OEM had changed these settings, and this version of the ME no longer has them: %1$@.",
                           names(configuration.dropped)))
        }
        if configuration.isAMTUsed {
            lines.append(L("AMT (Active Management Technology, Intel's remote management) may have been in use on this board: its settings can differ from the factory's."))
        }
        lines.append(L("The fTPM keys are lost: BitLocker will ask for its recovery key."))
        switch manufacturing {
        case _ where configuration.source?.closesManufacturing == true, .willClose, .unexpectedCombination:
            lines.append(L("The first boot closes End of Manufacturing. This cannot be undone."))
        case .willNotClose, .noSwitch:
            break
        case .unknown, nil:
            lines.append(L("The first boot may close End of Manufacturing. This cannot be undone."))
        }
        return lines + [L("Keep the original dump.")]
    }

    /// The settings the cleaned region has otherwise than the board had them,
    /// for a reader no page has listed them to.
    static func losses(_ outcome: MERegionCleaner.Outcome) -> [LocalizedText] {
        let configuration = outcome.configuration
        return (configuration.unread.isEmpty ? []
                : [L("These files are encrypted or damaged and get Intel's defaults: %1$@.", names(configuration.unread))])
            + (configuration.uncertain.isEmpty ? []
                : [L("These settings may differ from the original fitc.cfg: %1$@.", names(configuration.uncertain))])
    }

    static func noOEMFile(isDamaged: Bool) -> LocalizedText {
        isDamaged ? L("The file with the OEM settings in the MFS (fitc.cfg) is damaged.")
            : L("The MFS has no file with the OEM settings (fitc.cfg).")
    }

    static var foreignIntel: LocalizedText {
        L("The file with Intel's default settings in the MFS (intel.cfg) is from another build of the ME.")
    }

    /// By the file's name, as the Configuration tab heads it, or by the number
    /// a file goes by from CSME 13 on.
    static func name(_ path: String) -> String {
        path.contains("/") ? String(path.split(separator: "/").last ?? "") : "0x" + path
    }

    static func names(_ paths: [String]) -> String {
        var seen: Set<String> = []
        return paths.map(name).filter { seen.insert($0).inserted }.joined(separator: ", ")
    }

    /// In the words of Flash Image Tool's own help, cut short; `arben` from
    /// CSME 13, `hdcp_ports` from CSME 11 and 16. `mphytbl` is told by its name.
    static func purpose(ofSetting name: String) -> LocalizedText {
        switch name {
        case "hdcp_ports": return L("Ports of the internal 5K display, for HDCP")
        case "lspcon_port": return L("Port with an LSPCON converter: HDMI 4K with HDCP 2.2")
        case "arben": return L("Protection of ME modules against a return to an old version")
        case "sysintid1": return L("ODM ID for Intel Services")
        case "sysintid2": return L("System Integrator ID for Intel Services")
        case "sysintid3": return L("Reserved ID, not used")
        case "cfg_rules": return L("ME features: AMT, the MEBx menu and others")
        case "mphytbl": return L("Parameters of the PCH's high-speed lanes")
        case "eom": return L("Whether the first boot closes End of Manufacturing")
        default: return L("Purpose unknown")
        }
    }

    // MARK: - Why not

    static func explanation(_ cause: MERegionCleaner.Refusal.Cause) -> LocalizedText {
        switch cause {
        case .generation(let major):
            return L("For CSME %1$@, restoring it from the MFS working files is not supported.", String(major))
        case .unreadable:
            return L("It cannot be restored from the MFS working files: they cannot be read.")
        case .missing(let paths):
            // More than a few say no more than that the folder is not whole.
            return L("It cannot be restored from the MFS working files; missing: %1$@.",
                     names(Array(paths.prefix(6))) + (paths.count > 6 ? ", …" : ""))
        }
    }

    /// Why nothing can be taken from the file the reader chose.
    static func explanation(ofFile error: any Error, version: String, dump: String) -> LocalizedText {
        switch error {
        case OEMSettingsSource.Unfit.noRegion:
            return L("No ME region with a readable MFS in this file")
        case OEMSettingsSource.Unfit.unknownBounds:
            return explanation(.unknownBounds)
        case OEMSettingsSource.Unfit.otherVariant:
            return L("The settings are for another variant of the ME (Corporate or Consumer)")
        case OEMSettingsSource.Unfit.biosGuard:
            return L("A BIOS update packed for BIOS Guard: ByteRipper cannot take the ME region out of it")
        case OEMSettingsSource.Unfit.otherGeneration:
            return L("ME version %1$@, the dump has %2$@: a file of the same generation is needed", version, dump)
        case OEMSettingsSource.Unfit.otherBuild:
            return L("ME version %1$@: its intel.cfg does not suit version %2$@", version, dump)
        case OEMSettingsSource.Unfit.noSettings(isStock: true):
            return L("No fitc.cfg: this is Intel's universal ME region")
        case OEMSettingsSource.Unfit.noSettings(isStock: false):
            return L("No fitc.cfg: it was lost after the board had run")
        case OEMSettingsSource.Unfit.damaged:
            return L("The configuration files in its MFS are damaged")
        case let refusal as MERegionCleaner.Refusal:
            return explanation(refusal)
        default:
            return L("Could not read the file: %1$@", error.localizedDescription)
        }
    }

    /// Why the region is left as it is.
    public static func explanation(_ refusal: MERegionCleaner.Refusal) -> LocalizedText {
        switch refusal {
        case .noFileSystem:
            return L("No readable MFS file system was found in the ME region.")
        case .damagedPartitionTable:
            return L("The partition table of the ME region is damaged: its entries contradict the region. Use a clean ME region of the same version.")
        case .unknownBounds:
            return L("The bounds of the ME region are not known: the file has a BIOS and no readable flash descriptor.")
        case .unsupported(let major?):
            return L("Cleaning is not supported for this firmware (version %1$@). It is available for CSME 11 to 16, 18 and 19.",
                     String(major))
        case .unsupported(nil):
            return L("The version of the ME firmware could not be read.")
        case .unknownVariant(let major):
            return L("This variant of CSME %1$@ is laid out differently from those the cleaning is known for.",
                     String(major))
        case .changedUEP:
            return L("The UEP partition is not as the factory left it. For CSME 14.5 it is not known what a board writes there.")
        case .alreadyClean:
            return L("The region is already clean: it holds no data of a board.")
        case .damagedFileSystem:
            return L("The MFS file system is damaged: the configuration files cannot be read whole. Use a clean ME region of the same version.")
        case .noOEMConfiguration(let isDamaged, _):
            return noOEMFile(isDamaged: isDamaged)
        case .foreignIntelConfiguration:
            return foreignIntel
        case .noFileTable:
            return L("The layout of the EFS volume is not known. The table is downloaded: check the internet connection and try again.")
        case .damagedEFS:
            return L("The EFS volume is damaged. Use a clean ME region of the same version.")
        }
    }
}
