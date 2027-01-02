import AgentKit
import LocalizedText
import MEFirmware
import MEReads
import ToolModuleCore

/// The changes the ME Analyzer works out for an agent (`Design/AGENT_PLAN.md`,
/// "Edits"): the panel's Clear ME and Unlock FD, by the same code. The module only computes
/// the writes; the app applies them, if the person's edit switch allows it.
@MainActor
public enum MEAAgentEdits {
    nonisolated public static var all: [ToolAgentEdit] { [clear, unlock] }

    nonisolated static let clear = ToolAgentEdit(
        name: "me_clear",
        title: "Clear the ME region",
        description: """
            Returns an initialized ME region to its factory state from the dump alone, as the ME Analyzer's \
            Clear ME does, as one undo step: the data the engine wrote for one PCH is removed, the firmware \
            and the OEM settings are kept, and the engine creates its data again on the first boot. For \
            CSME 11 to 16 and 18 to 20. Use it only when the person asked for a clean ME region, for a board whose \
            PCH was replaced for example. The answer names the `areas` that changed and `warnings`: tell the \
            person every one of them before the chip is programmed, and that the original dump has to be kept. \
            On CSME 11 to 14 files 6 and 7 of the MFS stay, as in a factory image: `intel_cfg` says whether \
            another version's file 6 was `replaced`, `oem_settings` whether a lost or damaged file 7 was `rebuilt` from \
            the running files, `unread` lists what then holds Intel's default, `uncertain` what is known to \
            differ on some boards, and `dropped` what the OEM had changed and this version of the ME no longer \
            has. The person can take `unread` and `uncertain` settings from another file instead, a vendor's \
            BIOS for example, with Clear ME in the ME Analyzer: say so before you clean without them. Refused, \
            with the reason and nothing written, when the region is already clean, when the OEM settings are \
            gone and cannot be rebuilt, when the right `intel.cfg` is not at hand, for other generations, and \
            without the person's permission to edit.
            """,
        undoName: L("Clear ME")
    ) { host, _ in
        let analysis = try await MEAAgentQueries.analysis(host)
        guard analysis.family == .csme else {
            throw AgentToolError("The firmware here is not a CSME; Clear ME is for CSME 11 to 16 and 18 to 20.")
        }
        let region = await MEAAgentQueries.region(host)
        let plan: MEACleaning.Plan
        do {
            plan = try await MEACleaning.plan(try host.snapshot(), meRegion: region, major: analysis.version.major,
                                              source: MEReads.dataSource) { _ in }
        } catch let refusal as MERegionCleaner.Refusal {
            throw AgentToolError(reason(refusal) + " Nothing was written.")
        }
        return ToolAgentEdit.Change(ToolTransaction(name: "Clear ME", writes: plan.writes),
                                    report: report(plan.outcome, manufacturing: analysis.manufacturingState))
    }

    /// Two of the refusals a person can answer with a file.
    nonisolated static func reason(_ refusal: MERegionCleaner.Refusal) -> String {
        let text = MEACleaning.explanation(refusal).text(in: .english)
        switch refusal {
        case .noOEMConfiguration(_, let cause):
            return text + " " + MEACleaning.explanation(cause).text(in: .english) + " The settings can be taken from "
                + "the vendor's BIOS or a dump of the same board with fitc.cfg in its MFS: the person chooses the "
                + "file with Clear ME in the ME Analyzer."
        case .foreignIntelConfiguration:
            return text + " ByteRipper does not have the right one. It can be taken from an ME region of exactly the "
                + "same version, Intel's universal one too: the person chooses the file with Clear ME in the ME Analyzer."
        default:
            return text
        }
    }

    nonisolated static let unlock = ToolAgentEdit(
        name: "me_unlock_descriptor",
        title: "Unlock the flash descriptor",
        description: """
            Opens the region access rights in the flash descriptor for every master it has, as Flash Image \
            Tool's unlocked images have them, and turns EOM on first boot off in the ME configuration, as one \
            undo step: the ME Analyzer's Unlock FD. For a whole image of CSME 11 to 16 and 18 to 20. Use it only \
            when the person asked for it: before the first boot on a new PCH, for example, so that End of \
            Manufacturing stays open. The answer says whether the `rights` changed, what became of the setting \
            (`eom`: `cleared`, `already_off`, `not_found`) and `warnings`: tell the person every one of them \
            before the chip is programmed. Refused, with the reason and nothing written, when the file does \
            not begin with a descriptor, when both are done already, for other generations, and without the \
            person's permission to edit.
            """,
        undoName: L("Unlock FD")
    ) { host, _ in
        let analysis = try await MEAAgentQueries.analysis(host)
        let plan: MEADescriptorUnlock.Plan
        do {
            plan = try await MEADescriptorUnlock.plan(try host.snapshot(), meRegion: await MEAAgentQueries.region(host))
        } catch let refusal as DescriptorUnlocker.Refusal {
            throw AgentToolError(MEADescriptorUnlock.explanation(refusal).text(in: .english) + " Nothing was written.")
        }
        return ToolAgentEdit.Change(ToolTransaction(name: "Unlock FD", writes: plan.writes),
                                    report: report(plan.outcome, analysis: analysis))
    }

    nonisolated static func report(_ outcome: DescriptorUnlocker.Outcome,
                                   analysis: FirmwareAnalysis?) -> [String: JSONValue] {
        let eom: String
        switch outcome.eom {
        case .cleared: eom = "cleared"
        case .alreadyOff: eom = "already_off"
        case .notFound: eom = "not_found"
        }
        return [
            "rights": .bool(outcome.opensRights),
            "eom": .string(eom),
            "warnings": .array(MEADescriptorUnlock.confirmation(outcome, analysis: analysis)
                .filter(\.isWarning).map { .string($0.text.text(in: .english)) }),
        ]
    }

    /// What the answer adds to the writes: the dialog's warnings, in English.
    nonisolated static func report(_ outcome: MERegionCleaner.Outcome,
                                   manufacturing: ManufacturingState?) -> [String: JSONValue] {
        let warnings = MEACleaning.losses(outcome) + MEACleaning.warnings(outcome, manufacturing: manufacturing)
        return [
            "areas": .array(outcome.areas.map { .string($0) }),
            "intel_cfg": .string(outcome.configuration.isIntelReplaced ? "replaced" : "kept"),
            "oem_settings": .string(outcome.configuration.isOEMRebuilt ? "rebuilt" : "kept"),
            "dropped": .array(outcome.configuration.dropped.map { .string($0) }),
            "unread": .array(outcome.configuration.unread.map { .string($0) }),
            "uncertain": .array(outcome.configuration.uncertain.map { .string($0) }),
            "warnings": .array(warnings.map { .string($0.text(in: .english)) }),
        ]
    }
}
