import Cocoa

/// What a panel's pane view and its map are joined to: the panel itself, its
/// surface, and the tab for what is the tab's (`PanelDockTab`).
extension FragmentPanels {
    /// Gives a panel's pane view the wiring the dump tab gives its own panes:
    /// the header's ✕ and its link to the parent, the two context menus, the
    /// status bar, and what a tool-module and the search have to hear about an
    /// edit.
    ///
    /// Written out here rather than shared with the dump tab's because every
    /// target differs: the ✕ closes a panel rather than a pane, the tool that
    /// hears about an edit is the panel's own, and the pill in the dock has to
    /// be re-read for the dot that says the parent has not got these bytes.
    func wirePaneView(_ view: FilePaneView, for pane: PaneViewModel,
                      panel: FragmentDock.PanelID, surface: DocumentSurface, tab: any PanelDockTab) {
        view.paneMenu = tab.menus.makePaneMenu(for: pane)
        view.offsetMenuProvider = { [weak self] offset in
            self?.tab?.menus.makeOffsetMenu(for: pane, offset: offset) ?? NSMenu()
        }
        tab.menus.wireBookmarkDoubleClick(view, for: pane)
        tab.menus.wireStatusBar(view, for: pane)
        // Instant, where the fold beside it is not: a close takes the pill with
        // it, so there is nothing for the panel to fly into. The fold keeps its
        // flight — the pill stays, and watching the panel fall into it is what
        // says where the panel went.
        view.onClose = { [weak self] in self?.askAndClose(panel, animated: false) }
        // What the pull-down gesture does, as a button. The gesture is better
        // and stays; a button beside the ✕ is what says the panel can be put
        // away at all — and the web edition has no gesture to offer.
        view.onCollapse = { [weak self] in self?.collapse() }
        // The pill's Open in New Tab, on the panel that is up: a window that
        // cannot make a tab beside itself gets no button.
        if tab.canPutPanelsInTabs {
            view.onOpenInTab = { [weak self] in self?.tearOff(panel) }
        }
        // The header is also the panel's handle: pulled down it moves the panel
        // rather than carrying the pane off to a tab.
        view.onHeaderPulledDown = { [weak self] event in
            self?.beginPullDown(panel, from: event)
        }
        view.onRevealOrigin = { [weak self] in self?.tab?.revealOrigin(of: pane) }
        view.onUpdateInParent = { [weak self] in self?.tab?.performUpdateInParent(of: pane) }
        view.onSearchResultsClose = { [weak surface] _ in surface?.find.sync() }
        view.onWillJump = { [weak self] in self?.tab?.recordJump(in: pane, byTool: false, top: nil) }
        view.onCaretLeftView = { [weak self] top in self?.tab?.caretLeftView(of: pane, top: top) }
        view.onMatchesChanged = { [weak surface] in surface?.find.appearanceChanged() }
        // The pane is captured weakly by the closures it holds itself: a
        // strong one is a ring the pane can never get out of, and a panel
        // closed but never freed goes on being somebody's parent.
        pane.onEdit = { [weak self, weak surface, weak pane] edit in
            guard let surface, let pane else { return }
            // An offset found before the edit is a guess after it (§11).
            pane.clearMatches()
            surface.tools.paneEdited(pane, edit)
            surface.minimap.repaint(after: edit, mapIndex: 0)
            // The pill's dot is "the parent has not got this", which an edit is
            // exactly what changes.
            self?.refreshDock()
        }
        pane.onFullInvalidation = { [weak self, weak surface, weak pane] in
            guard let surface, let pane else { return }
            surface.tools.paneReloaded(pane)
            pane.clearMatches()
            surface.minimapView.invalidateCells()
            surface.minimap.refreshMaps()
            self?.refreshDock()
        }
        pane.onSavedStateChanged = { [weak self, weak surface] in
            if let surface {
                surface.minimapView.invalidateCells()
                surface.minimap.refreshMaps()
            }
            self?.refreshDock()
        }
        pane.onCaretChanged = { [weak surface] in
            guard let surface else { return }
            surface.minimap.updateSelections()
        }
        pane.onSegmentsChanged = { [weak surface] in
            surface?.minimap.syncSegments()
        }
    }

    /// Gives a fragment panel's surface a map of its own: what it maps, what it
    /// scrolls, and the state it opens in (`Design/FRAGMENT_PANELS_PLAN.md`).
    ///
    /// The panel opens with its map hidden, whatever the tab's is. Opening a
    /// part must not move the window: a map shown on the way in takes its
    /// width from the window whenever the panel's dump has none to spare, and
    /// the window grew by a minimap nobody asked for. The toolbar button shows
    /// and hides the map of the panel in front.
    func prepareMinimap(of surface: DocumentSurface, pane: PaneViewModel,
                                paneView: FilePaneView) {
        surface.panesInMapOrder = { [pane] }
        surface.paneViewsInMapOrder = { [paneView] }
        surface.minimap.wire()
        surface.minimap.track(paneView)
        surface.minimap.refreshMaps()
        surface.minimap.updateLayout()
        surface.minimap.updateViewports()
        surface.minimap.syncBookmarks()
        surface.minimap.syncSegments()
        surface.minimap.syncZones()
    }
}
