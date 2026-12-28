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

    /// Off the main actor. Throws a `MERegionCleaner.Refusal`, or what reading
    /// the file threw. `major` is the analysis's version of the firmware.
    public static func plan(_ snapshot: any ToolContentReader, meRegion: Range<UInt64>?, major: Int,
                     source: any MEADataSource,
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
            let outcome = try MERegionCleaner.clean(region, fileTable: table) { progress(Step($0)) }
            let writes = outcome.writes.map {
                ToolTransaction.Write(offset: base + UInt64($0.offset), bytes: [UInt8]($0.bytes))
            }
            return Plan(writes: writes, outcome: outcome)
        }.value
    }

    /// Whether the region holds nothing of a board. Off the main actor; false
    /// when it cannot be read, so that the button is there to say why.
    public static func isClean(_ snapshot: any ToolContentReader, meRegion: Range<UInt64>?) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            (try? MEReads.regionBytes(snapshot, meRegion)).map(MERegionCleaner.isClean) ?? false
        }.value
    }

    /// One line of the question asked before anything is written.
    public struct Line: Sendable {
        public let text: LocalizedText
        public var isWarning = false
    }

    public static func confirmation(_ outcome: MERegionCleaner.Outcome,
                                    manufacturing: ManufacturingState?) -> [Line] {
        var lines = [
            Line(text: L("Areas that change: %1$@.", outcome.areas.joined(separator: ", "))),
            Line(text: outcome.configuration.isOEMRebuilt
                ? L("The firmware is kept. The OEM settings (file 7, fitc.cfg) are gone from the region and are rebuilt from the ME's working files.")
                : L("The firmware and the OEM settings are kept.")),
        ]
        if outcome.configuration.isIntelReplaced {
            lines.append(Line(text: L("File 6 (intel.cfg, Intel's default ME settings) is from another build of the ME and is replaced with the one for this version.")))
        }
        if !outcome.configuration.dropped.isEmpty {
            lines.append(Line(text: L("The OEM had changed these settings, and this version of the ME no longer has them: %1$@.",
                                      names(outcome.configuration.dropped)), isWarning: true))
        }
        if outcome.configuration.isOEMRebuilt {
            if !outcome.configuration.unread.isEmpty {
                lines.append(Line(text: L("These files are encrypted or damaged and get Intel's defaults: %1$@.", names(outcome.configuration.unread)),
                                  isWarning: true))
            }
            let uncertain = outcome.configuration.uncertain
            lines.append(Line(text: uncertain.isEmpty
                ? L("The rebuilt settings can differ from the factory's. The vendor's BIOS image for this board is more exact if it has a clean ME region.")
                : L("The rebuilt settings can differ from the factory's, most often in %1$@. The vendor's BIOS image for this board is more exact if it has a clean ME region.",
                    names(uncertain)), isWarning: true))
            if outcome.configuration.isAMTUsed {
                lines.append(Line(text: L("AMT (Active Management Technology, Intel's remote management) may have been in use on this board: its settings can differ from the factory's."),
                                  isWarning: true))
            }
        }
        switch manufacturing {
        case .willClose, .unexpectedCombination:
            lines.append(Line(text: L("The first boot closes End of Manufacturing. This cannot be undone."),
                              isWarning: true))
        case .willNotClose, .noSwitch:
            break
        case .unknown, nil:
            lines.append(Line(text: L("The first boot may close End of Manufacturing. This cannot be undone."),
                              isWarning: true))
        }
        lines.append(Line(text: L("The fTPM keys are lost: BitLocker will ask for its recovery key."),
                          isWarning: true))
        lines.append(Line(text: L("A cleaned region has not been tested on a board with another PCH. Keep the original dump."),
                          isWarning: true))
        if outcome.isUnproven {
            lines.append(Line(text: L("CSME %1$@: not compared with a factory image.", outcome.version),
                              isWarning: true))
        }
        return lines
    }

    /// By the files' names, as the Configuration tab heads them, or by the
    /// number a file goes by from CSME 13 on.
    private static func names(_ paths: [String]) -> String {
        paths.map { $0.contains("/") ? String($0.split(separator: "/").last ?? "") : "0x" + $0 }.joined(separator: ", ")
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
        case .noOEMConfiguration:
            return L("The OEM settings (file 7, fitc.cfg) are no longer in the file system and cannot be rebuilt from the ME's working files. Cleaning would lose them. Rebuild the region in Flash Image Tool from a clean ME region of the same version.")
        case .foreignIntelConfiguration:
            return L("File 6 (intel.cfg, Intel's default ME settings) is from another build of the ME than its code. The likely cause is a BIOS or ME update: it replaces the code and leaves the file system as it was. The code may also have been replaced by hand. The board works, because the ME has already created its working files. After cleaning it would create them again, from a file that does not belong to this code. ByteRipper does not have the right file for this version. Rebuild the region in Flash Image Tool from a clean ME region of the same version.")
        case .noFileTable:
            return L("The layout of the EFS volume is not known. The table is downloaded: check the internet connection and try again.")
        case .damagedEFS:
            return L("The EFS volume is damaged. Use a clean ME region of the same version.")
        }
    }
}
