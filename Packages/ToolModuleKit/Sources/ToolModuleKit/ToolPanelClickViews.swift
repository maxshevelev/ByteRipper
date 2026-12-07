import AppKit

/// A panel's table that knows whether the selection moving now is the
/// reader's click — which is a step in the window's navigation history
/// (`ToolHost.noteNavigationStep`) — or an arrow key, which is not.
///
/// The selection-changed notification says nothing about what changed it, and
/// `NSApp.currentEvent` is not the event a test hands `mouseDown(with:)`, so
/// the table says it of itself.
open class ToolPanelTableView: NSTableView {
    /// True while a mouse down is being handled, which is when a click moves
    /// the selection.
    public private(set) var isHandlingClick = false

    open override func mouseDown(with event: NSEvent) {
        handlingClick { super.mouseDown(with: event) }
    }

    /// Runs `body` as the handling of a click. What `mouseDown` does — and
    /// what a test does, since a test host's window is never key and a
    /// synthetic click there selects nothing.
    public func handlingClick(_ body: () -> Void) {
        isHandlingClick = true
        defer { isHandlingClick = false }
        body()
    }
}

/// `ToolPanelTableView` for a tree. How it moves — a row opening, folding,
/// a key pressed mid-change — is `ToolOutlineMotion`'s, the same in every
/// panel.
open class ToolPanelOutlineView: NSOutlineView {
    public private(set) var isHandlingClick = false

    /// The least height the table keeps, whatever its rows: held while a row
    /// folds, so the rows going away do not pull the table's end up past the
    /// view mid-fold. Let go, the table is sized to its rows again.
    public var heldHeight: CGFloat = 0 {
        didSet { if heldHeight < oldValue { tile() } }
    }

    /// Asked first of every key press: true when the key has been taken to
    /// press again later — the table is still changing, and the row it would
    /// move from is not where it will be (`ToolOutlineMotion`).
    public var holdsKey: ((NSEvent) -> Bool)?

    open override func keyDown(with event: NSEvent) {
        if holdsKey?(event) == true { return }
        super.keyDown(with: event)
    }

    open override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(NSSize(width: newSize.width, height: max(newSize.height, heldHeight)))
    }

    open override func mouseDown(with event: NSEvent) {
        handlingClick { super.mouseDown(with: event) }
    }

    /// Runs `body` as the handling of a click. What `mouseDown` does — and
    /// what a test does, since a test host's window is never key and a
    /// synthetic click there selects nothing.
    public func handlingClick(_ body: () -> Void) {
        isHandlingClick = true
        defer { isHandlingClick = false }
        body()
    }
}
