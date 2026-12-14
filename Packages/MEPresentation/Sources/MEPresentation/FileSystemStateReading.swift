import Foundation
import MEFirmware
import ToolModuleCore

/// The File System State row, read once: its word, its colour and its
/// evidence come from here and nowhere else, so the Summary tab, the Full Info
/// tab and the agent can never say one state in another state's colour.
///
/// The colour belongs to the word: **Unconfigured** and **Configured** are
/// green, **Initialized** brown, **Error** red. Where a step that could have
/// raised the state could not be taken — an EFS volume that could not be
/// read, or whose files no table names — the state is not known, and the row
/// says **Undetermined** in the ordinary colour rather than a state it cannot
/// stand behind. The brackets then say what was found and what could not be
/// checked.
public struct FileSystemStateReading: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        case unconfigured, configured, initialized, error
        /// What the evidence reached is not enough to decide.
        case undetermined
    }

    public let verdict: Verdict
    /// The evidence, as `MEAText.fileSystemStateEvidence` words it; "" when
    /// there is none.
    public let evidence: String

    public init(_ state: MFSState, basis: MFSStateBasis?) {
        if state != .error, basis?.isIncomplete == true {
            verdict = .undetermined
        } else {
            switch state {
            case .unconfigured: verdict = .unconfigured
            case .configured: verdict = .configured
            case .initialized: verdict = .initialized
            case .error: verdict = .error
            }
        }
        evidence = basis.map { MEAText.fileSystemStateEvidence(state, $0) } ?? ""
    }

    /// The word on the row. English in every language, as upstream's states
    /// are.
    public var name: String {
        switch verdict {
        case .unconfigured: return "Unconfigured"
        case .configured: return "Configured"
        case .initialized: return "Initialized"
        case .error: return "Error"
        case .undetermined: return "Undetermined"
        }
    }

    /// The word's colour — the word's alone.
    public var tone: ToolValueTone {
        switch verdict {
        case .unconfigured, .configured: return .good
        case .initialized: return .caution
        case .error: return .bad
        case .undetermined: return .standard
        }
    }

    /// The row as one line: the word, then its evidence in brackets.
    public var line: String {
        evidence.isEmpty ? name : "\(name) (\(evidence))"
    }
}
