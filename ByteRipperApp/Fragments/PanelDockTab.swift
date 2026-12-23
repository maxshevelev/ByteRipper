import Cocoa

/// What the dock asks of the tab it lies over (`Design/FRAGMENT_PANELS_PLAN.md`,
/// DK3): what is the tab's and not a panel's. Everything else a panel needs is
/// the dock's own, so a tab with no files and no marks is a full host.
@MainActor protocol PanelDockTab: SurfaceHost {
    // MARK: A tab beside this one

    /// Whether a panel can be put in a tab of its own from here.
    var canPutPanelsInTabs: Bool { get }
    /// Makes that tab and puts the panel in it. The panel is asked for only
    /// once there is a tab for it: a panel let go of with nowhere to go would
    /// be lost.
    func putPanelInNewTab(_ content: () -> PanelContent?)
    /// A panel is being dragged out by its header or its pill, or the drag is
    /// over (nil): every place it may land shows itself.
    func panelDragChanged(_ dragID: UUID?)

    // MARK: What the tab keeps

    /// The tab's list of marks, or nil in a tab that has none.
    var panelBookmarks: BookmarkStore? { get }
    /// The case rule a panel's Find bar starts with, from the tab's own bar.
    var findIsCaseSensitive: Bool { get }
    /// Follows the code store, once per tab: the tab's own code and its panels'.
    func followCodeStore()
    /// Hands every code pane of the tab the annotations on its code.
    func applyCodeNotes()
    /// The caret left the view of `pane` by a scroll: a step of the history.
    func caretLeftView(of pane: PaneViewModel, top: UInt64)

    // MARK: The parent of a part

    /// Shows the place the panel's bytes were taken from.
    func revealOrigin(of pane: PaneViewModel)
    /// Update in Parent; the task of an update still being worked out.
    @discardableResult
    func putBackInParent(from pane: PaneViewModel) -> Task<Void, Never>?

    // MARK: Saving

    func confirmSaveDiscardCancel() -> NSApplication.ModalResponse
    @discardableResult
    func savePane(_ pane: PaneViewModel, onSaved: @escaping () -> Void, onCancelled: (() -> Void)?) -> Bool

    // MARK: Focus

    /// No panel is up any more: the keyboard goes back to the tab's content.
    func takeKeyboardBack()
    func revalidateToolbar()

    // MARK: The pane's menus, until its commands are the surface's

    func makePaneMenu(for pane: PaneViewModel) -> NSMenu
    func makeOffsetMenu(for pane: PaneViewModel, offset: UInt64) -> NSMenu
    func wireBookmarkDoubleClick(_ paneView: FilePaneView, for pane: PaneViewModel)
    func wireStatusBar(_ paneView: FilePaneView, for pane: PaneViewModel)
}
