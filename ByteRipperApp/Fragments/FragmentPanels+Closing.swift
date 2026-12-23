import Cocoa
import Localization

/// The questions closing a panel asks — of its own bytes, and of the panels
/// taken out of it — in whatever tab the dock is.
extension FragmentPanels {
    /// Closes a fragment panel, asking first if there is anything to lose.
    ///
    /// Two different questions, because there are two different losses. A part
    /// that holds an edit its parent has not got back is offered the thing it
    /// was opened for — Update in Parent — rather than a save panel for a file
    /// nobody wants on disk. A part with nowhere to put its bytes back gets the
    /// ordinary save/discard question.
    ///
    /// A close is one act however it is asked for — the header's ✕, ⌘W, the
    /// header's Close, the pill's — and none of them animates: a close takes
    /// the panel's pill with it, so the flight has nowhere to land — the panel
    /// would fly at a pill that is leaving with it. The fold the collapse
    /// button asks for is another thing: there the pill stays, and watching
    /// the panel fall into it is what says where the panel went.
    func askAndClose(_ id: FragmentDock.PanelID, animated: Bool = false) {
        guard let pane = pane(id) else { return }
        // Parts taken out of this one lose their way back when it goes, and a
        // link that dies without a word is a link the reader meets later, when
        // Update in Parent refuses.
        //
        // One question at a time, in the order the consequences arrive: what
        // closing does to other panels, then what it does to this one's bytes.
        // Folded into one dialog they read as a single warning and the second
        // half goes unread — which is the same as not asking.
        let stranded = panelsLinked(to: pane).count
        if stranded > 0, !confirmStranding(stranded, closing: pane.status.fileName) { return }
        askAndClose(id, pane: pane, animated: animated)
    }

    /// Everything after the question about links: what closing does to this
    /// panel's own bytes, and then the closing.
    ///
    /// `done` says whether the panel really went — false where the reader
    /// cancelled, or backed out of the Save As sheet the answer went to.
    ///
    /// Asked separately from the links question because closing the whole
    /// window asks this of every panel and asks the other of none: nothing is
    /// stranded when everything goes at once.
    private func askAndClose(_ id: FragmentDock.PanelID, pane: PaneViewModel,
                               animated: Bool = false,
                               then done: ((Bool) -> Void)? = nil) {
        if let origin = pane.origin, origin.hasChanges(in: pane) {
            switch confirmClosingUnreturnedPart(origin) {
            case .alertFirstButtonReturn:  // Update in Parent
                if let task = tab?.performUpdateInParent(of: pane) {
                    Task { [weak self] in
                        await task.value
                        self?.closeIfPutBack(id, pane: pane, origin: origin,
                                                     animated: animated, then: done)
                    }
                    return
                }
                closeIfPutBack(id, pane: pane, origin: origin,
                                       animated: animated, then: done)
                return
            case .alertSecondButtonReturn:  // Close Anyway
                break
            default:  // Cancel
                done?(false)
                return
            }
        }
        if pane.status.isDirty, pane.origin == nil {
            switch tab?.confirmSaveDiscardCancel() ?? .alertThirdButtonReturn {
            case .alertFirstButtonReturn:  // Save
                tab?.savePane(pane, onSaved: { [weak self] in
                    self?.close(id, animated: animated)
                    done?(true)
                }, onCancelled: { done?(false) })
                return
            case .alertSecondButtonReturn:  // Don't Save
                break
            default:  // Cancel
                done?(false)
                return
            }
        }
        close(id, animated: animated)
        done?(true)
    }

    /// Close (⌘W) for the panel in front, with the questions a close asks;
    /// false with none in front, and the tab closes what it has.
    func closeFront() -> Bool {
        guard let expanded else { return false }
        askAndClose(expanded, animated: false)
        return true
    }

    /// Closes the panel only if the bytes really did go back. An update can be
    /// refused — a parent that is read-only, a part whose length changed — and
    /// it says so in an alert of its own; closing anyway would throw away the
    /// bytes the reader has just been told could not be put back.
    private func closeIfPutBack(_ id: FragmentDock.PanelID,
                                        pane: PaneViewModel, origin: DocumentOrigin,
                                        animated: Bool = false,
                                        then done: ((Bool) -> Void)? = nil) {
        guard !origin.hasChanges(in: pane) else {
            refreshDock()
            done?(false)
            return
        }
        close(id, animated: animated)
        done?(true)
    }

    /// Every panel of the tab, parts before the panels they came out of.
    ///
    /// The order is what makes Update in Parent mean anything while the window
    /// is closing: a part put back into another panel has to find that panel
    /// still open, and the panel it lands in is then asked about the bytes it
    /// has just been handed.
    private var innermostFirst: [FragmentDock.PanelID] {
        let panels = dock.panels
        func depth(_ id: FragmentDock.PanelID, seen: Int = 0) -> Int {
            guard seen < panels.count, let parent = pane(id)?.origin?.parent,
                  let above = panel(holding: parent)
            else { return seen }
            return depth(above, seen: seen + 1)
        }
        return panels.sorted { depth($0) > depth($1) }
    }

    /// Whether closing `id` without a word would lose something: bytes its
    /// parent has not got back, or an edit to a part with nowhere to put it.
    /// Exactly the two cases closing a panel asks about.
    func hasSomethingToLose(_ id: FragmentDock.PanelID) -> Bool {
        guard let pane = pane(id) else { return false }
        if let origin = pane.origin { return origin.hasChanges(in: pane) }
        return pane.status.isDirty
    }

    /// How many panels closing the tab would ask about, but for those `kept`
    /// says come back as they are.
    func unsavedCount(keeping kept: (PaneViewModel) -> Bool) -> Int {
        dock.panels.filter { hasSomethingToLose($0) && !(pane($0).map(kept) ?? false) }.count
    }

    /// Asks about every panel holding something a close would lose, innermost
    /// first, and answers `true` once none is left. A cancelled question stops
    /// the run and answers `false`, with everything still open left open: a
    /// quit waits for the answer, whichever it is.
    ///
    /// The next panel is picked after each one goes rather than listed up
    /// front, because a panel put back into another hands that one bytes it did
    /// not have — and the panel that has just been handed them is then asked
    /// about them in its turn.
    ///
    /// Panels with nothing to lose are left where they are. They go with the
    /// window, and closing them here would throw them away for nothing if the
    /// question about the files is then cancelled.
    func closeHoldingSomething(keeping kept: @escaping (PaneViewModel) -> Bool = { _ in false },
                                                then done: @escaping (Bool) -> Void) {
        guard let id = innermostFirst.first(where: { id in
                  hasSomethingToLose(id) && !(pane(id).map(kept) ?? false)
              }),
              let pane = pane(id)
        else {
            done(true)
            return
        }
        askAndClose(id, pane: pane) { [weak self] closed in
            guard closed, let self else { return done(false) }
            self.closeHoldingSomething(keeping: kept, then: done)
        }
    }

    private func confirmClosingUnreturnedPart(_ origin: DocumentOrigin) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = L("Put “%1$@” back into %2$@?", origin.partName, origin.parentName)
        alert.informativeText = L("It has changes that are not in %1$@. If you close this panel without writing them back, they will be lost.", origin.parentName)
        alert.addButton(withTitle: L("Update in Parent"))
        alert.addButton(withTitle: L("Close Anyway"))
        alert.addButton(withTitle: L("Cancel"))
        if let closeConfirm {
            return closeConfirm(alert)
        }
        // Cancel in tests.
        return AppModal.present(alert, defaultInTest: .alertThirdButtonReturn)
    }

    /// What the reader is told about the parts that were taken out of a panel
    /// being closed.
    static func strandingSentence(_ count: Int) -> String {
        count == 1
            ? L("One panel was opened from it and will lose the link to its source. Its bytes stay as they are; they can no longer be written back.")
            : L("%1$@ panels were opened from it and will lose the link to their source. Their bytes stay as they are; they can no longer be written back.", count)
    }

    /// What the button that goes ahead with it says. Not "Close": the button
    /// has to say what closing does that the reader would not have expected,
    /// and what it does is break the way back for something else.
    static func strandingCloseButton(_ count: Int) -> String {
        count == 1 ? L("Close and Break Link") : L("Close and Break Links")
    }

    /// Asked before a panel that other panels came out of is closed. Their link
    /// does not follow it anywhere: it simply stops leading somewhere, and
    /// Update in Parent stops being on offer for them.
    func confirmStranding(_ count: Int, closing name: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("Close “%1$@”?", name)
        alert.informativeText = Self.strandingSentence(count)
        alert.addButton(withTitle: Self.strandingCloseButton(count))
        alert.addButton(withTitle: L("Cancel"))
        if let closeConfirm {
            return closeConfirm(alert) == .alertFirstButtonReturn
        }
        // Cancel in tests.
        return AppModal.present(alert, defaultInTest: .alertSecondButtonReturn)
            == .alertFirstButtonReturn
    }
}
