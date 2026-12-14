/// What a row's `?` opens: the identifier the row is about, and the words the
/// tool it came from has for it.
///
/// The identifier is here because the row does not show it. A panel shows the
/// tool's own name for a setting — "LAN Power Well" — while the identifier
/// (`MELanPowerWell`) is what a document, a report or another tool calls it: as
/// the help's heading it is where a reader looks for it, and in the row's first
/// column it read as the name.
///
/// The button's own words — what it is called and what a pointer resting on
/// it says — come with the help, from the panel that laid the row out: only
/// that panel knows whose words the button opens ("what Flash Image Tool
/// says"), and a list shared by every panel must not claim one tool for all
/// of them.
public struct FieldHelp: Sendable, Equatable {
    public var identifier: String
    public var text: String
    /// A line of the panel's own under the identifier — what placed the row,
    /// or what switches it off — for the facts a row's name has no room for.
    /// Nil for a row with nothing to add.
    public var note: String?
    /// The button's name, for VoiceOver (`ControlHelp`).
    public var buttonName: String
    /// What the button does, as its tooltip; nil where the name says it all.
    public var buttonTooltip: String?

    public init(identifier: String, text: String, note: String? = nil,
                buttonName: String, buttonTooltip: String? = nil) {
        self.identifier = identifier
        self.text = text
        self.note = note
        self.buttonName = buttonName
        self.buttonTooltip = buttonTooltip
    }
}
