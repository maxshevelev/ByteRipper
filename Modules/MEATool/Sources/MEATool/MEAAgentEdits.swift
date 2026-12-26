import AgentKit
import LocalizedText
import MEFirmware
import MEReads
import ToolModuleCore

/// The change the ME Analyzer works out for an agent (`Design/AGENT_PLAN.md`,
/// "Edits"): the panel's Clear ME, by the same code. The module only computes
/// the writes; the app applies them, if the person's edit switch allows it.
@MainActor
public enum MEAAgentEdits {
    nonisolated public static var all: [ToolAgentEdit] { [clear] }

    nonisolated static let clear = ToolAgentEdit(
        name: "me_clear",
        title: "Clear the ME region",
        description: """
            Returns an initialized ME region to its factory state from the dump alone, as the ME Analyzer's \
            Clear ME does, as one undo step: the data the engine wrote for one PCH is removed, the firmware \
            and the OEM settings are kept, and the engine creates its data again on the first boot. For \
            CSME 11 to 16, 18 and 19. Use it only when the person asked for a clean ME region, for a board \
            whose PCH was replaced for example. The answer names the `areas` that changed and `warnings`: \
            tell the person every one of them before the chip is programmed, and that the original dump has \
            to be kept. On CSME 11 to 14 files 6 and 7 of the MFS stay, as in a factory image. Refused, with \
            the reason and nothing written, when the region is already clean, when the OEM settings are no \
            longer in it, when `intel.cfg` is another version's, for other generations, and without the \
            person's permission to edit.
            """,
        undoName: L("Clear ME")
    ) { host, _ in
        let analysis = try await MEAAgentQueries.analysis(host)
        guard analysis.family == .csme else {
            throw AgentToolError("The firmware here is not a CSME; Clear ME is for CSME 11 to 16, 18 and 19.")
        }
        let region = await MEAAgentQueries.region(host)
        let plan: MEACleaning.Plan
        do {
            plan = try await MEACleaning.plan(try host.snapshot(), meRegion: region, major: analysis.version.major,
                                              source: MEReads.dataSource) { _ in }
        } catch let refusal as MERegionCleaner.Refusal {
            throw AgentToolError(MEACleaning.explanation(refusal).text(in: .english) + " Nothing was written.")
        }
        return ToolAgentEdit.Change(ToolTransaction(name: "Clear ME", writes: plan.writes),
                                    report: report(plan.outcome, manufacturing: analysis.manufacturingState))
    }

    /// What the answer adds to the writes: the sheet's lines, in English.
    nonisolated static func report(_ outcome: MERegionCleaner.Outcome,
                                   manufacturing: ManufacturingState?) -> [String: JSONValue] {
        let warnings = MEACleaning.confirmation(outcome, manufacturing: manufacturing).filter(\.isWarning)
        return [
            "areas": .array(outcome.areas.map { .string($0) }),
            "warnings": .array(warnings.map { .string($0.text.text(in: .english)) }),
        ]
    }
}
