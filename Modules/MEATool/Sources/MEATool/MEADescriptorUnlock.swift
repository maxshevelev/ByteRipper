import Foundation
import LocalizedText
import MEFirmware
import MEReads
import ToolModuleCore

/// Unlock FD: what `DescriptorUnlocker` works out, as one step to undo, and what
/// the reader is told before it is written or instead of it. The panel's button
/// and an agent's `me_unlock_descriptor` both work from it.
public enum MEADescriptorUnlock {
    public struct Plan: Sendable {
        public let writes: [ToolTransaction.Write]
        public let outcome: DescriptorUnlocker.Outcome
    }

    /// What the button is to look like for the file.
    public enum Availability: Sendable {
        case available, alreadyUnlocked
        /// No descriptor in the file, or a generation it is not for.
        case none
    }

    /// Off the main actor. Throws a `DescriptorUnlocker.Refusal`, or what reading
    /// the file threw.
    public static func plan(_ snapshot: any ToolContentReader, meRegion: Range<UInt64>?) async throws -> Plan {
        try await Task.detached(priority: .userInitiated) {
            let length = min(UInt64(DescriptorUnlocker.descriptorLength), snapshot.size)
            let descriptor = try MEReads.readRange(snapshot, 0..<length)
            let outcome = try DescriptorUnlocker.unlock(
                descriptor: descriptor, region: try MEReads.regionBytes(snapshot, meRegion))
            let base = UInt64(MEReads.regionBase(meRegion))
            func writes(_ list: [MERegionCleaner.Write], from base: UInt64) -> [ToolTransaction.Write] {
                list.map { ToolTransaction.Write(offset: base + UInt64($0.offset), bytes: [UInt8]($0.bytes)) }
            }
            return Plan(writes: writes(outcome.descriptorWrites, from: 0) + writes(outcome.regionWrites, from: base),
                        outcome: outcome)
        }.value
    }

    public static func availability(_ snapshot: any ToolContentReader, meRegion: Range<UInt64>?) async -> Availability {
        do {
            _ = try await plan(snapshot, meRegion: meRegion)
            return .available
        } catch {
            return error as? DescriptorUnlocker.Refusal == .alreadyUnlocked ? .alreadyUnlocked : .none
        }
    }

    public static func confirmation(_ outcome: DescriptorUnlocker.Outcome,
                                    analysis: FirmwareAnalysis?) -> [MEACleaning.Line] {
        var lines: [MEACleaning.Line] = []
        if outcome.opensRights {
            lines.append(.init(text: L("All flash regions become readable and writable.")))
        }
        switch outcome.eom {
        case .cleared:
            lines.append(.init(text: L("EOM on First Boot is turned off in the ME configuration.")))
        case .alreadyOff:
            lines.append(.init(text: L("EOM on First Boot is already off in the ME configuration.")))
        case .notFound:
            lines.append(.init(text: L("The EOM setting was not found in the ME configuration and is not changed."),
                               isWarning: true))
        }
        if outcome.isInitialized {
            lines.append(.init(text: L("The ME region holds a board's data with its own copy of the EOM setting. For a new PCH, use Clear ME as well."),
                               isWarning: true))
        }
        if verifiesDescriptor(analysis) {
            lines.append(.init(text: L("Flash descriptor verification is on: the board may not accept a changed descriptor."),
                               isWarning: true))
        }
        return lines
    }

    /// What the unlocking has done to the ME configuration.
    public static func changes(_ outcome: DescriptorUnlocker.Outcome) -> [MEACleaning.Line] {
        var lines: [MEACleaning.Line] = []
        switch outcome.eom {
        case .cleared:
            lines.append(.init(text: L("EOM on First Boot: Enabled → Disabled")))
        case .alreadyOff:
            lines.append(.init(text: L("No changes: EOM on First Boot was already off.")))
        case .notFound:
            lines.append(.init(text: L("No changes: the EOM setting was not found."), isWarning: true))
        }
        if outcome.isInitialized {
            lines.append(.init(text: L("The copy of the setting in the ME's working data is not changed."), isWarning: true))
        }
        return lines
    }

    /// The build's `FdvEnabled`: four bits up to CSME 14, one from 15.
    static func verifiesDescriptor(_ analysis: FirmwareAnalysis?) -> Bool {
        analysis?.uepSettings?.contains {
            ["FdvEnabled", "fdv_en", "FDV_EN"].contains($0.name) && ($0.value == 15 || $0.value == 1)
        } ?? false
    }

    public static func explanation(_ refusal: DescriptorUnlocker.Refusal) -> LocalizedText {
        switch refusal {
        case .noDescriptor:
            return L("The file does not begin with a flash descriptor.")
        case .damagedDescriptor:
            return L("The flash descriptor is damaged: its sections are not where they should be.")
        case .unsupported(let major?):
            return L("Unlocking is not supported for this firmware (version %1$@). It is available for CSME 11 to 16 and 18 to 20.",
                     String(major))
        case .unsupported(nil):
            return L("The version of the ME firmware could not be read.")
        case .alreadyUnlocked:
            return L("Access to all flash regions is already open, and the ME configuration does not set EOM on First Boot.")
        }
    }
}
