import AppKit
import ByteRipperCore

/// Where a tab's jumps have been, and the way Back and Forward through them
/// (§10.6), in any tab that shows a pane.
///
/// The tab's, not a pane's: a jump in a comparison moves both panes, and Back
/// puts both back; and a panel shares it with what it stands over, so Back goes
/// from the panel to the place before it.
@MainActor final class TabHistory {
    private weak var host: (any SurfaceHost)?

    private(set) var places = NavigationHistory<NavigationPlace>()
    /// Whether the place the tab stands on was come to by a step in a tool's
    /// table — a click on a row — or by Back or Forward to such a place. What
    /// the place is marked with when it is left (`NavigationPlace.isToolStep`).
    private var arrivedByToolStep = false
    /// The place the tab stands on as an end of a step that changed the tool
    /// (`NavigationPlace.ToolSwitch`).
    private var cameBy: NavigationPlace.ToolSwitch?
    private var leftBy: NavigationPlace.ToolSwitch?
    private var switches = 0
    /// True while Back or Forward puts a place back: the scrolls and
    /// selections that does record nothing.
    private var isWalking = false

    init(host: any SurfaceHost) {
        self.host = host
    }

    func removeAll() { places.removeAll() }

    /// View ▸ Back (⌘[): the place the last jump left.
    func goBack(from pane: PaneViewModel?) {
        // In a code screen Back walks the code's own jumps first — a call
        // followed, a caller chosen — and the tab's places after them.
        if let code = host?.focusedCodePane(), code.canGoBack {
            code.goBack()
            return
        }
        let current = leftPlace(of: pane)
        guard let place = places.goBack(
            from: current, isReachable: isReachable) else { return }
        if place.isNotes {
            guard let host else { return }
            NotesWindowController.instance.cameBack(from: host, leaving: current)
            return
        }
        go(to: place, over: (current.cameBy, place.leftBy))
    }

    /// View ▸ Forward (⌘]): the place Back left.
    func goForward(from pane: PaneViewModel?) {
        if let code = host?.focusedCodePane(), code.canGoForward {
            code.goForward()
            return
        }
        let current = leftPlace(of: pane)
        guard let place = places.goForward(
            from: current, isReachable: isReachable) else { return }
        if place.isNotes {
            guard let host else { return }
            NotesWindowController.instance.cameForward(from: host, leaving: current)
            return
        }
        go(to: place, over: (current.leftBy, place.cameBy))
    }

    func canGoBack(from pane: PaneViewModel?) -> Bool {
        if host?.focusedCodePane()?.canGoBack == true { return true }
        return pane?.isOpen != false && places.canGoBack(
            from: leftPlace(of: pane), isReachable: isReachable)
    }

    func canGoForward(from pane: PaneViewModel?) -> Bool {
        if host?.focusedCodePane()?.canGoForward == true { return true }
        return pane?.isOpen != false && places.canGoForward(
            from: leftPlace(of: pane), isReachable: isReachable)
    }

    /// A jump is about to move `pane`: the place it leaves goes into the
    /// history. Called by every jump the app makes on the user's behalf — and
    /// by nothing the caret does a row at a time. `byTool` for a step the
    /// tool's table made (`ToolHost.noteNavigationStep`): the place it leaves
    /// and the place it comes to are both the table's steps, so Back and
    /// Forward give the keyboard to the table there. `opening` for a step that
    /// opens that tool in place of the one the pane is read by now.
    func recordJump(in pane: PaneViewModel, byTool: Bool = false, top: UInt64? = nil, opening: String? = nil) {
        guard pane.isOpen, !isWalking else { return }
        var place = leftPlace(of: pane)
        if let top { place.top = top }
        place.isToolStep = byTool || arrivedByToolStep
        place.leftBy = nil
        var arriving: NavigationPlace.ToolSwitch?
        if let opening, let tool = tool(reading: pane) {
            switches += 1
            place.leftBy = .init(id: switches, tool: tool, paneID: ObjectIdentifier(pane))
            arriving = .init(id: switches, tool: opening, paneID: ObjectIdentifier(pane))
        }
        places.record(leaving: place)
        arrivedByToolStep = byTool
        (cameBy, leftBy) = (arriving, nil)
        host?.filePaneView(for: pane)?.forgetCaretOnScreen()
        host?.revalidateToolbar()
    }

    /// `navigationPlace`, with how the tab came to it.
    func leftPlace(of pane: PaneViewModel?) -> NavigationPlace {
        var place = navigationPlace(of: pane)
        place.isToolStep = arrivedByToolStep
        // Only while the step's tool still reads its pane: one the user has
        // changed or closed since is not the step's any more.
        func standing(_ end: NavigationPlace.ToolSwitch?) -> NavigationPlace.ToolSwitch? {
            guard let pane, let end, end.paneID == ObjectIdentifier(pane), end.tool == tool(reading: pane)
            else { return nil }
            return end
        }
        place.cameBy = standing(cameBy)
        place.leftBy = standing(leftBy)
        return place
    }

    private func tool(reading pane: PaneViewModel) -> String? {
        guard let tools = host?.tools(reading: pane), tools.boundPane === pane else { return nil }
        return tools.activeIdentifier
    }

    /// Where `pane` stands: its selection and the first byte on screen — and,
    /// in a comparison, the other pane's selection too, since a jump moves
    /// both — and what the tool reading it has chosen.
    ///
    /// Nil is a tab with no pane in front — every panel folded over a tab
    /// that has no files: a place that is never gone back to.
    func navigationPlace(of pane: PaneViewModel?) -> NavigationPlace {
        guard let pane else { return NavigationPlace(spots: [], top: 0) }
        let panes = [pane] + (host?.panesMoving(with: pane) ?? [])
        let spots = panes.compactMap { pane -> NavigationPlace.Spot? in
            guard let document = pane.document else { return nil }
            return NavigationPlace.Spot(pane: pane, document: document,
                                        selection: document.selection)
        }
        let top = host?.filePaneView(for: pane)?.firstVisibleOffset ?? pane.caretOffset
        guard let tools = host?.tools(reading: pane) else { return NavigationPlace(spots: spots, top: top) }
        var tool: NavigationPlace.ToolChoice?
        if tools.boundPane === pane, let module = tools.activeModule,
           let mark = tools.session?.navigationMark {
            tool = NavigationPlace.ToolChoice(module: module.identifier, mark: mark)
        } else if tools.session == nil, let closed = tools.closedChoice, closed.pane === pane {
            tool = NavigationPlace.ToolChoice(module: closed.module, mark: closed.mark)
        }
        return NavigationPlace(spots: spots, top: top, tool: tool)
    }

    /// A place can be gone back to while every pane it names is still in this
    /// tab and still holds the document it was in.
    ///
    /// Asked while `places` is being changed, so it must not read `places`:
    /// that would trap at run time.
    private func isReachable(_ place: NavigationPlace) -> Bool {
        if place.isNotes { return NotesWindowController.shared != nil }
        return !place.spots.isEmpty && place.spots.allSatisfy { spot in
            guard let pane = spot.pane, pane.isOpen,
                  pane.document.map(ObjectIdentifier.init) == spot.documentID else { return false }
            return host?.isShowing(pane) == true
        }
    }

    /// Puts the tab back on `place`: the panel it was in brought to the front
    /// — or put away, for a place in the tab's own panes — the selections as
    /// they were and the view scrolled where it was. `step` is what the place
    /// left and this one say of the way between them: a tool opens when both
    /// are ends of one step.
    private func go(to place: NavigationPlace,
                    over step: (left: NavigationPlace.ToolSwitch?, here: NavigationPlace.ToolSwitch?) = (nil, nil)) {
        guard let host, let first = place.spots.first?.pane else { return }
        // What putting the place back moves is not a step of its own.
        isWalking = true
        defer { isWalking = false }
        host.bringForward(first)
        // The tool's choice first: choosing it publishes its zones, and the
        // host may scroll to them — which the place's own view then replaces.
        // A place whose tool is no longer the one open on the pane gives back
        // the dump alone.
        guard let tools = host.tools(reading: first) else { return }
        (cameBy, leftBy) = (place.cameBy, place.leftBy)
        if let end = step.here, end.id == step.left?.id {
            tools.activate(end.tool, on: first, animated: false)
        }
        var choiceShown = false
        if let choice = place.tool, tools.boundPane === first,
           tools.activeModule?.identifier == choice.module {
            tools.session?.showNavigationMark(choice.mark)
            choiceShown = true
        } else if tools.session == nil {
            // No tool to choose it in: the choice is carried, so the place
            // Back or Forward leaves next still has it.
            tools.closedChoice = place.tool.map {
                ToolController.ClosedChoice(module: $0.module, pane: first, mark: $0.mark)
            }
        }
        for spot in place.spots {
            spot.pane?.select(range: spot.start..<spot.end)
        }
        let view = host.filePaneView(for: first)
        view?.scrollRowToTop(containing: place.top)
        // The keyboard goes to the tool's table for a step made in it, so the
        // arrow keys go on from the row it chose; to the dump otherwise.
        arrivedByToolStep = place.isToolStep
        if choiceShown, place.isToolStep {
            tools.session?.focusChoice()
        } else {
            view?.focusHexView()
        }
        host.placeWasPutBack()
        host.revalidateToolbar()
    }

    // MARK: - The Annotations window

    /// The Annotations window's Back or Forward come to this tab at `place`:
    /// the tab brought forward and put on it. Back came — so this tab's
    /// Forward goes to the window again; or Forward came — so its Back does.
    func arriveFromNotes(at place: NavigationPlace, back: Bool) {
        host?.view.window?.makeKeyAndOrderFront(nil)
        if back {
            places.pushForward(.notes)
        } else {
            places.record(leaving: .notes)
        }
        if isReachable(place) { go(to: place) }
        host?.revalidateToolbar()
    }

    /// A card of the Annotations window took this tab to its place: Back
    /// goes to the window again.
    func recordStepFromNotes() {
        places.record(leaving: .notes)
        host?.revalidateToolbar()
    }
}
