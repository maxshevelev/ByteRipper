import ByteRipperCore
import Cocoa
import Localization

/// Append File… and Insert File at Start… (§22): a file's bytes, or another
/// pane's, joined into a pane of any tab.
extension SurfaceHost {
    /// The join command, shared by the File-menu and pane-menu items (§22).
    /// Opens the one file, then joins it.
    func joinFile(at position: JoinPosition, in pane: PaneViewModel) {
        guard pane.isOpen else { return }
        let verb = (position == .start) ? L("Insert") : L("Append")

        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = verb
        panel.message = position == .start
            ? L("Choose the file to insert at the start of the pane's content.")
            : L("Choose the file to append to the pane's content.")
        let url: URL?
        if let joinOpenPanel {
            url = joinOpenPanel(panel)
        } else {
            url = panel.runModal() == .OK ? panel.url : nil
        }
        guard let url else { return }
        join(url: url, at: position, in: pane)
    }

    /// Joins the file at `url` into `pane`: the dirty-pane warning (Cancel and
    /// the operation's verb — §22.2), the join, and the transient status line.
    /// Shared by the menu commands (after the open panel) and the drop bands
    /// (§22.4), which already have the URL. An untitled dirty pane is joined
    /// without a warning: there is no saved state to diverge from.
    func join(url: URL, at position: JoinPosition, in pane: PaneViewModel) {
        guard pane.isOpen else { return }
        let verb = (position == .start) ? L("Insert") : L("Append")

        // Asked before anything else, because it is the question of whether the
        // join was meant at all; the unsaved-changes prompt below is about the
        // consequences of one already decided on.
        guard confirmSelfJoin(url: url, into: pane, verb: verb) else { return }
        guard confirmJoinWithUnsavedChanges(pane, verb: verb) else { return }

        // The name the pane's content carries now, remembered before the join
        // detaches the document — the status line names both sources (§22.2).
        let originalName = pane.status.fileName
        // What the detached image will be called (§22.2). Derived here, where
        // the names in use across the app can be seen, and only for a pane that
        // still has a file: one that is already untitled keeps its name.
        let joinedName = pane.isUntitled ? nil : unsavedName(for: pane)

        do {
            try pane.join(contentsOf: url, at: position, becoming: joinedName)
        } catch let error as JoinError {
            switch error {
            case .emptySource:
                presentAlert(title: L("File is empty"),
                             message: L("“%1$@” has no bytes to join.", url.lastPathComponent))
            }
            return
        } catch {
            presentFileError(L("Could not join file."), error, url: url)
            return
        }

        // The seam (the caret, at the start of the added part) is centred in the
        // pane by the join's own `notify(centerCaret: true)` (§10.4, §22.5).

        // §22.2: the transient status line names both sources and the total
        // size, the way the app reports a search result, then yields back.
        let total = pane.fileSize
        let size = ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
        activate(pane)

        let message = (position == .start)
            ? L("Inserted %1$@ before %2$@. Total: %3$@.", url.lastPathComponent, originalName, size)
            : L("Appended %1$@ after %2$@. Total: %3$@.", url.lastPathComponent, originalName, size)
        filePaneView(for: pane)?.showTransientMessage(message)
    }

    /// Joins one open pane's bytes into another, at one end or the other — the
    /// same operation `join(url:at:in:)` performs, sourced from a pane instead
    /// of a file (`Design/PANE_DRAG_PLAN.md`).
    ///
    /// The source pane is left exactly as it was. A join **copies**: dropping a
    /// file to append it does not consume the file, and dropping a pane does not
    /// consume the pane. Its unsaved edits travel, because the bytes are read
    /// from the pane's live storage rather than from the disk underneath it.
    func join(pane source: PaneViewModel, at position: JoinPosition,
                      into pane: PaneViewModel) {
        guard pane.isOpen, source.isOpen,
              let sourceStorage = source.byteStorage else { return }
        let verb = (position == .start) ? L("Insert") : L("Append")
        // A pane joined to itself is allowed, and asked about: the document
        // streams from its own storage, which `BinaryDocument.join` handles by
        // taking the source's size once and following the bytes as an insert at
        // the start moves them.
        if source === pane {
            guard confirmJoinToItself(named: pane.status.fileName, verb: verb) else { return }
        }
        guard confirmJoinWithUnsavedChanges(pane, verb: verb) else { return }

        let originalName = pane.status.fileName
        let sourceName = source.status.fileName
        // The detached image's name, for the reason the file join gives.
        let joinedName = pane.isUntitled ? nil : unsavedName(for: pane)
        do {
            try pane.join(contentsOf: sourceStorage, named: sourceName,
                          at: position, becoming: joinedName)
        } catch let error as JoinError {
            switch error {
            case .emptySource:
                presentAlert(title: L("Pane is empty"),
                             message: L("“%1$@” has no bytes to join.", sourceName))
            }
            return
        } catch {
            AppAlert.error(L("Could not join the pane."), error)
            return
        }

        activate(pane)

        let size = ByteCountFormatter.string(fromByteCount: Int64(pane.fileSize), countStyle: .file)
        let message = (position == .start)
            ? L("Inserted %1$@ before %2$@. Total: %3$@.", sourceName, originalName, size)
            : L("Appended %1$@ after %2$@. Total: %3$@.", sourceName, originalName, size)
        filePaneView(for: pane)?.showTransientMessage(message)
    }

    /// A file joined into the pane that already holds it doubles its content.
    ///
    /// Not refused: a join copies bytes, so none of the hazards §4.1 rule 6
    /// guards against apply — there is no second live document, no second
    /// watcher, and no piece table whose base moves underneath it. The result is
    /// one document that happens to be the dump twice, which is a thing someone
    /// could mean.
    ///
    /// But on a bench it is far more often a slip: the file was dragged onto the
    /// pane it is already open in. So it asks, and the default is to do nothing.
    private func confirmSelfJoin(url: URL, into pane: PaneViewModel, verb: String) -> Bool {
        guard let identity = pane.document?.identity, identity == FileIdentity(url: url) else {
            return true
        }
        return confirmJoinToItself(named: url.lastPathComponent, verb: verb)
    }

    /// The question itself, asked of a file dropped on the pane that already
    /// holds it and of a pane dropped on its own bands alike — it is the same
    /// act and deserves the same words.
    private func confirmJoinToItself(named name: String, verb: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("Join “%1$@” to itself?", name)
        alert.informativeText = L("This doubles the content: the same bytes twice, one copy after the other.")
        alert.addButton(withTitle: verb)
        alert.addButton(withTitle: L("Cancel"))
        // Cancel in tests, and Cancel is where the Escape key lands.
        return MainViewController.presentModal(alert, defaultInTest: .alertSecondButtonReturn)
            == .alertFirstButtonReturn
    }

    /// §22.2: a dirty pane is warned about before a join, with two buttons —
    /// Cancel and the operation's verb. An untitled dirty pane gets no alert:
    /// there is no saved state for the join to diverge from.
    private func confirmJoinWithUnsavedChanges(_ pane: PaneViewModel, verb: String) -> Bool {
        guard pane.status.isDirty, !pane.isUntitled else { return true }
        let alert = NSAlert()
        alert.messageText = L("Join with unsaved changes?")
        alert.informativeText = L("“%1$@” has unsaved changes. They will be included in the joined image; the file on disk keeps its saved bytes.", pane.status.fileName)
        alert.addButton(withTitle: verb)
        alert.addButton(withTitle: L("Cancel"))
        if let joinConfirm {
            return joinConfirm(alert) == .alertFirstButtonReturn
        }
        // Cancel in tests.
        return MainViewController.presentModal(alert, defaultInTest: .alertSecondButtonReturn)
            == .alertFirstButtonReturn
    }
}
