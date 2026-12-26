import Foundation
import Localization
import MEFirmware
import MEReads
import ToolModuleCore

/// Clean ME Region: what `MERegionCleaner` works out, as one step to undo, and
/// what the user is told before it is written or instead of it
/// (`Design/ME_CLEANING.md`).
enum MEACleaning {
    struct Plan: Sendable {
        let transaction: ToolTransaction
        let outcome: MERegionCleaner.Outcome
    }

    /// Off the main actor. Throws a `MERegionCleaner.Refusal`, or what reading
    /// the file threw.
    static func plan(_ snapshot: any ToolContentReader, meRegion: Range<UInt64>?,
                            source: any MEADataSource) async throws -> Plan {
        try await Task.detached(priority: .userInitiated) {
            let region = try MEReads.regionBytes(snapshot, meRegion)
            let base = UInt64(MEReads.regionBase(meRegion))
            let outcome: MERegionCleaner.Outcome
            do {
                outcome = try MERegionCleaner.clean(region, fileTable: nil)
            } catch MERegionCleaner.Refusal.noFileTable {
                // Only CSME 15 and 16 need the table, and it may be a download.
                outcome = try MERegionCleaner.clean(region, fileTable: try? await source.fileTable())
            }
            let writes = outcome.writes.map {
                ToolTransaction.Write(offset: base + UInt64($0.offset), bytes: [UInt8]($0.bytes))
            }
            return Plan(transaction: ToolTransaction(name: L("Clean ME Region"), writes: writes),
                        outcome: outcome)
        }.value
    }

    /// The body of the question asked before anything is written.
    static func confirmation(_ outcome: MERegionCleaner.Outcome,
                                    manufacturing: ManufacturingState?) -> String {
        var parts = [
            L("The data of the board this image was read from is removed. The firmware and the OEM settings are kept. Areas that change: %1$@.",
              outcome.areas.joined(separator: ", ")),
        ]
        switch manufacturing {
        case .willClose, .unexpectedCombination:
            parts.append(L("This image closes End of Manufacturing on the first boot. On a new PCH that cannot be undone: check the settings and the descriptor before programming the chip."))
        case .willNotClose, .noSwitch:
            break
        case .unknown, nil:
            parts.append(L("Whether this image closes End of Manufacturing on the first boot could not be determined. On a new PCH that cannot be undone."))
        }
        parts.append(L("The keys of the firmware TPM (Intel PTT) are lost: BitLocker will ask for its recovery key. Keep the original dump."))
        if outcome.isUnproven {
            parts.append(L("For CSME %1$@ the result has not been compared with a factory image of the same build.",
                           String(outcome.major)))
        }
        return parts.joined(separator: "\n\n")
    }

    /// Why the region is left as it is.
    static func explanation(_ refusal: MERegionCleaner.Refusal) -> String {
        switch refusal {
        case .noFileSystem:
            return L("No readable MFS file system was found in the ME region.")
        case .unsupported(let major?):
            return L("Cleaning is not supported for this firmware (version %1$@). It is available for CSME 11 to 16, 18 and 19.",
                     String(major))
        case .unsupported(nil):
            return L("The version of the ME firmware could not be read.")
        case .unknownVariant(let major):
            return L("This variant of CSME %1$@ is laid out differently from those the cleaning is known for.",
                     String(major))
        case .alreadyClean:
            return L("The region is already clean: it holds no data of a board.")
        case .damagedFileSystem:
            return L("The MFS file system is damaged: the configuration files cannot be read whole. Use a clean ME region of the same version.")
        case .noOEMConfiguration:
            return L("The OEM settings (file 7, fitc.cfg) are no longer in the file system. Cleaning would lose them. Use a clean ME region of the same version and Flash Image Tool.")
        case .foreignIntelConfiguration:
            return L("File 6 (intel.cfg) belongs to another version of the firmware, as it does after an ME update. Use a clean ME region of the same version and Flash Image Tool.")
        case .noFileTable:
            return L("The layout of the EFS volume is not known. The table is downloaded: check the internet connection and try again.")
        case .damagedEFS:
            return L("The EFS volume is damaged. Use a clean ME region of the same version.")
        }
    }
}
