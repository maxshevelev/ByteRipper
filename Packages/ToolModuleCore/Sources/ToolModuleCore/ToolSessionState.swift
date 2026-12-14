import Foundation

/// A tool-module's own state, kept by the host while that tool-module is not
/// the one on screen (`ToolSession.parkedState`).
///
/// Deliberately empty: the host stores it, hands it back, and never looks
/// inside — the same rule as everywhere else on this seam, where the
/// tool-module decides what crosses it. `Sendable` because what belongs here is
/// a value; a live object with a view or a host in it is a session, and a
/// session is what just ended.
public protocol ToolSessionState: Sendable {}

/// A parked state that can outlive the app: written into the workspace at quit
/// and handed back to a session started at the next launch
/// (`Design/WORKSPACE_PLAN.md`, "Tools").
///
/// Opt-in, and still opaque to the host: it encodes what a session parks and
/// asks the tool-module to decode it again (`ToolModule.restoredState`). What
/// belongs here is a choice — a node, a row, a tab — never what the file holds:
/// the session reads the file again when it starts.
public protocol PersistableToolSessionState: ToolSessionState, Codable {}

extension PersistableToolSessionState {
    /// The state as the workspace keeps it.
    public var encoded: Data? { try? JSONEncoder().encode(self) }

    /// A state of this type written by `encoded`, or nil for anything else.
    public static func decoded(from data: Data) -> Self? {
        try? JSONDecoder().decode(Self.self, from: data)
    }
}
