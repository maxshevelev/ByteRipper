import AppKit
import CodeAnalysis

/// How one place in the code was on screen when the reader left it: where
/// the listing and the C were scrolled, and in the C the call they followed
/// or the name they asked about — never a selection made by hand: a function
/// arrived at starts with no text selected. Back puts it back as it was.
struct CodeViewPosition: Equatable {
    var listing: NSPoint?
    var c: NSPoint?
    /// The range in the C flashed on the way back.
    var cMark: NSRange?
    /// The function's C the mark is in; a mark into other text is dropped.
    var cText: String?
    /// Where the module's description was scrolled, when it was on screen:
    /// a place left from the description is returned to in it.
    var description: NSPoint?
    /// The link in the description the reader followed, flashed on the way back.
    var descriptionMark: NSRange?
    /// The language it was in: in another one that range is other words.
    var descriptionLanguage: String?
}

/// Back and Forward, carried from one Code panel to another drawing the same
/// module — a republished review, another recipe: each place by address,
/// which one is current, and how each was on screen.
public struct CodeHistory {
    public let places: [CodeLocation]
    public let index: Int
    let views: [CodeViewPosition]
    /// The node each place showed, as `kind:name`: indices of another
    /// artifact's nodes mean nothing here.
    var nodes: [String?] = []
}
