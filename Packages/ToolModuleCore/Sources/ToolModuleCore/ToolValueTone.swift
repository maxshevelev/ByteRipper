/// How a labelled value is drawn — the colour intent the side that knows the
/// fact behind a value decides (e.g. a File System State's status). The view
/// resolves each tone into the app's palette; a value carries `.standard`
/// unless it says otherwise.
///
/// Lived with the ME Analyzer's Summary model, then with the shared
/// presentation over it. It is here because it is the same kind of thing as
/// `ToolRowMarks`: a vocabulary two panels draw by, belonging to neither.
/// `MEFirmware`'s engine has no opinion on a colour, and a pure tool-module
/// target may not reach the other's presentation package — this is the one
/// place both can.
public enum ToolValueTone: Sendable, Equatable, Hashable {
    /// The ordinary label-colour value most rows carry.
    case standard
    /// A settled state — drawn green.
    case good
    /// A state in the middle of its lifecycle — drawn brown.
    case caution
    /// A failed state — drawn red.
    case bad

    /// Whether the value carries a status at all. One that does is drawn bold as
    /// well as coloured: the weight is what makes a state read at a glance
    /// rather than as one more line of text.
    public var isStatus: Bool { self != .standard }
}
