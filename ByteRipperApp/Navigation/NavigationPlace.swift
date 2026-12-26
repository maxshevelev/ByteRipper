import ByteRipperCore
import Foundation

/// A place in the navigation history (§10.6): the selection in each pane a
/// jump moved, the first byte on screen in the pane it was made in, and the
/// row the tool panel had chosen.
///
/// A pane is held weakly and named with the document it held: a pane outlives
/// the file in it, and a place in a file since closed, or replaced by another
/// one, is not a place to go back to.
struct NavigationPlace: Equatable {
    struct Spot: Equatable {
        weak var pane: PaneViewModel?
        let paneID: ObjectIdentifier
        let documentID: ObjectIdentifier
        let start: UInt64
        let end: UInt64

        init(pane: PaneViewModel, document: BinaryDocument, selection: SelectionModel) {
            self.pane = pane
            paneID = ObjectIdentifier(pane)
            documentID = ObjectIdentifier(document)
            start = selection.start
            end = selection.end
        }

        static func == (lhs: Spot, rhs: Spot) -> Bool {
            lhs.paneID == rhs.paneID && lhs.documentID == rhs.documentID
                && lhs.start == rhs.start && lhs.end == rhs.end
        }
    }

    /// What the tool reading the pane had chosen — a row, a node — so Back
    /// chooses it again, zones and all.
    struct ToolChoice: Equatable {
        let module: String
        let mark: AnyHashable
    }

    /// The pane the jump was made in first; in a comparison, the other one
    /// after it.
    var spots: [Spot]
    var top: UInt64
    var tool: ToolChoice? = nil
    /// A step of the tool's table: the place was come to, or left, by a
    /// click on a row. Going back to it gives the keyboard to that table
    /// rather than to the dump. Not part of what makes two places the same:
    /// how a place was reached does not make another place of it.
    var isToolStep = false
    /// One end of a step that opened a tool-module in place of another
    /// (`ToolHost.showInStructure`): the tool of this end. Back and Forward
    /// over that very step, `id` at both ends, open it again. A tool changed
    /// from the menu makes no step.
    struct ToolSwitch: Equatable {
        let id: Int
        let tool: String
        let paneID: ObjectIdentifier
    }
    /// The step that came here, and the one that left from here.
    var cameBy: ToolSwitch? = nil
    var leftBy: ToolSwitch? = nil
    /// The Annotations window: a step out of the tab into it — a note made,
    /// a card double-clicked — is one Back and Forward take too.
    var isNotes = false

    /// Two ends with different tools are two places, though neither tool has a
    /// row chosen. Which step an end is of does not make another place of it.
    private func isOtherEnd(than other: NavigationPlace) -> Bool {
        guard let mine = (cameBy ?? leftBy)?.tool, let its = (other.cameBy ?? other.leftBy)?.tool else { return false }
        return mine != its
    }

    /// The Annotations window as a place in a tab's history.
    static let notes = NavigationPlace(spots: [], top: 0, isNotes: true)

    static func == (lhs: NavigationPlace, rhs: NavigationPlace) -> Bool {
        lhs.spots == rhs.spots && lhs.top == rhs.top && lhs.tool == rhs.tool && lhs.isNotes == rhs.isNotes
            && !lhs.isOtherEnd(than: rhs)
    }
}
