import AppKit
import ByteRipperCore
import CodeAnalysis
import CodeView
import Localization
import ToolModuleKit
import UEFIImage

/// The Analysis Server tab as a tab with a dock
/// (`Design/FRAGMENT_PANELS_PLAN.md`, DK7–DK10): the code of the catalogue's
/// modules opens in panels over the tree and the card. The tab has no files
/// and no marks of its own, so what is asked about those is answered "none".
extension AnalysisServerViewController: PanelDockTab {
    // MARK: Its own files, marks and code: none

    var filePanes: [PaneViewModel] { [] }
    var activeFilePaneModel: PaneViewModel? { nil }
    func openFiles(_ urls: [URL], replacing pane: PaneViewModel) {}
    func fileDragPresenceChanged(_ presence: FileDragPresence) {}
    func goToInFilePanes(offset: UInt64) {}
    var panelBookmarks: BookmarkStore? { nil }
    var findIsCaseSensitive: Bool { false }
    var ownCodeScreen: (pane: PaneViewModel, manifest: AnalysisManifest)? { nil }
    var ownCodePane: CodePaneView? { nil }
    func redrawOwnCode(with manifest: AnalysisManifest, for pane: PaneViewModel) {}
    func ownContentSlack() -> CGFloat { 0 }

    // MARK: The panes of its panels

    func filePaneView(for pane: PaneViewModel) -> FilePaneView? { fragments.paneView(holding: pane) }
    func surface(of pane: PaneViewModel) -> DocumentSurface? { fragments.surface(holding: pane) }
    func tools(reading pane: PaneViewModel) -> ToolController? { fragments.surface(holding: pane)?.tools }
    func isShowing(_ pane: PaneViewModel) -> Bool { fragments.panel(holding: pane) != nil }
    func panesMoving(with pane: PaneViewModel) -> [PaneViewModel] { [] }
    func activate(_ pane: PaneViewModel) { filePaneView(for: pane)?.focusHexView() }

    func close(_ pane: PaneViewModel) {
        if let panel = fragments.panel(holding: pane) { fragments.askAndClose(panel) }
    }

    func canMoveToNewTab(_ pane: PaneViewModel) -> Bool {
        makeSiblingTab != nil && pane.isOpen && isShowing(pane)
    }

    func moveToNewTab(_ pane: PaneViewModel) {
        if let panel = fragments.panel(holding: pane) { fragments.tearOff(panel) }
    }

    func bringForward(_ pane: PaneViewModel) {
        guard let panel = fragments.panel(holding: pane), fragments.expanded != panel else { return }
        fragments.expand(panel, animated: false)
    }

    func placeWasPutBack() {}

    func caretLeftView(of pane: PaneViewModel, top: UInt64) {
        guard pane === fragments.frontPane else { return }
        recordJump(in: pane, top: top)
    }

    // MARK: The window

    var offersNewTab: Bool { true }
    func revalidateToolbar() { viewIfLoaded?.window?.toolbar?.validateVisibleItems() }
    func toolZonesChanged(of surface: DocumentSurface?) { surface?.minimap.syncZones() }

    // MARK: The map of a panel: never a comparison's

    func minimapPairLayout() -> MinimapView.MapLayout { .single }
    func overviewSource(for pane: PaneViewModel) -> SurfaceMinimapController.OverviewSource {
        SurfaceMinimapController.OverviewSource(storage: pane.byteStorage, baseline: pane.modifiedBaseline,
                                                size: pane.fileSize, edited: pane.editedRanges, differences: nil)
    }
    var comparisonIndexBuild: Int { 0 }
    var comparisonIndexIsSettling: Bool { false }
    func activatePane(showingMapAt index: Int) {}
    func minimapWillJump(in pane: PaneViewModel) { recordJump(in: pane) }

    // MARK: Closing the tab

    /// The window is closing, however it is closed: it lives on, so its panels
    /// are let go here, and a module still being read opens nothing (DK10).
    func tabIsClosing() {
        openingTask?.cancel()
        openingTask = nil
        dropWaitingPanels()
        for id in fragments.dock.panels { fragments.close(id, animated: false) }
        history.removeAll()
    }
}

// MARK: - The commands (DK5)

/// The pane's commands go to the panel in front; with none up there is nothing
/// to forward them to, and they are disabled. Back and Forward are the tab's:
/// they raise a folded panel as they come to it.
extension AnalysisServerViewController: NSMenuItemValidation, NSToolbarItemValidation {
    private var frontCommands: SurfaceCommands? {
        isViewLoaded ? fragments.frontSurface?.commands : nil
    }

    override func responds(to selector: Selector!) -> Bool {
        if super.responds(to: selector) { return true }
        return SurfaceCommands.handles(selector) && frontCommands != nil
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        if SurfaceCommands.handles(selector), let frontCommands { return frontCommands }
        return super.forwardingTarget(for: selector)
    }

    @objc func navigateBack() { history.goBack(from: fragments.frontPane) }
    @objc func navigateForward() { history.goForward(from: fragments.frontPane) }

    private func canNavigate(_ action: Selector?) -> Bool? {
        switch action {
        case #selector(navigateBack): return history.canGoBack(from: fragments.frontPane)
        case #selector(navigateForward): return history.canGoForward(from: fragments.frontPane)
        default: return nil
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let can = canNavigate(menuItem.action) { return can }
        if SurfaceCommands.handles(menuItem.action) {
            return frontCommands?.validateMenuItem(menuItem) ?? false
        }
        return menuItem.action.map { responds(to: $0) } ?? true
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if let can = canNavigate(item.action) { return can }
        guard SurfaceCommands.handles(item.action) else { return false }
        return frontCommands?.validateToolbarItem(item) ?? false
    }

    /// File ▸ Close (⌘W): the panel in front, then the tab.
    @objc func closeDocument() {
        if fragments.closeFront() { return }
        view.window?.performClose(nil)
    }

    /// File ▸ Close Window (⇧⌘W): every tab of the window this one is in.
    @objc func closeWindow(_ sender: Any?) { AppTabWindow.closeEveryTab(with: view.window) }

    /// Esc: the panel's Find bar first, then the panel folds into its pill.
    override func cancelOperation(_ sender: Any?) {
        if let find = fragments.frontSurface?.find, find.isShown {
            find.hide()
        } else if fragments.expanded != nil {
            fragments.collapse()
        } else {
            nextResponder?.tryToPerform(#selector(cancelOperation(_:)), with: sender)
        }
    }
}
