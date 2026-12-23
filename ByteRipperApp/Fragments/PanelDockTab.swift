import Cocoa
import CodeAnalysis
import CodeView

/// What the dock asks of the tab it lies over (`Design/FRAGMENT_PANELS_PLAN.md`,
/// DK3): what is the tab's and not a panel's. Everything else a panel needs is
/// the dock's own, so a tab with no files and no marks is a full host.
@MainActor protocol PanelDockTab: SurfaceHost {
    /// How many documents closing the tab would ask about, and the questions
    /// themselves, answered either way. By default the panels'; a tab with
    /// files of its own adds those.
    func unsavedDocumentCount(keeping kept: (PaneViewModel) -> Bool) -> Int
    func confirmClose(keeping kept: @escaping (PaneViewModel) -> Bool, then done: @escaping (Bool) -> Void)

    /// The code screen `pane` is drawn as, in a panel or as the tab's own, and
    /// the view that draws it. By default a panel's.
    func codeScreen(for pane: PaneViewModel) -> CodeScreen?
    func codePaneView(for pane: PaneViewModel) -> CodePaneView?

    // MARK: A tab beside this one

    /// Makes a tab beside this one and hands back its controller. Nil in a tab
    /// built on its own, where there is no window to put a tab beside and the
    /// command that needs one is disabled.
    var makeSiblingTab: (() -> MainViewController?)? { get }
    /// Whether the New Tab strip comes up over this tab during a drag: never
    /// over an empty tab, which has nothing to send elsewhere.
    var offersNewTab: Bool { get }
    /// Where the dump pane being dragged is.
    func paneLocation(ofPaneWith dragID: UUID) -> (controller: MainViewController, paneIndex: Int)?
    /// The tab's own zones for a dragged pane: up for `dragID`, down for nil,
    /// and re-captioned for the Option key.
    func showPaneDropZones(_ dragID: UUID?)
    func setPaneDragCopying(_ copying: Bool)

    // MARK: What the tab keeps

    /// The tab's list of marks, or nil in a tab that has none.
    var panelBookmarks: BookmarkStore? { get }
    /// The case rule a panel's Find bar starts with, from the tab's own bar.
    var findIsCaseSensitive: Bool { get }
    /// The tab's own code screen, apart from its panels': what it is drawn
    /// from, and the view. Nil in a tab that is none.
    var ownCodeScreen: (pane: PaneViewModel, manifest: AnalysisManifest)? { get }
    var ownCodePane: CodePaneView? { get }
    /// Draws that screen again from `manifest`, published over the one shown.
    func redrawOwnCode(with manifest: AnalysisManifest, for pane: PaneViewModel)
    /// The caret left the view of `pane` by a scroll: a step of the history.
    func caretLeftView(of pane: PaneViewModel, top: UInt64)

    /// How much wider the tab's own content is than it needs: a side panel
    /// opens into that room before it costs the window anything.
    func ownContentSlack() -> CGFloat

    // MARK: The app around it

    /// The dock over this tab.
    var fragments: FragmentPanels { get }
    /// Every tab with files and every dock of the app; nil in a tab made on
    /// its own, which is then the whole app.
    var openDocuments: OpenDocumentRegistry? { get }

    // MARK: Where a tool-module's file panels go

    /// A modal panel has nobody to click it under XCTest.
    var toolOpenPanel: ((NSOpenPanel) -> URL?)? { get }
    var toolSavePanel: ((NSSavePanel) -> URL?)? { get }

    // MARK: Focus

    /// No panel is up any more: the keyboard goes back to the tab's content.
    func takeKeyboardBack()
}
