import Analytics
import AppKit
import Localization
import ByteRipperCore

/// The commands of one surface's pane — what the menu, the shortcuts and the
/// context menus do to the document it shows, and whether each is enabled
/// (`Design/FRAGMENT_PANELS_PLAN.md`, DK5).
///
/// A tab forwards the actions in `actions`, and the question whether they are
/// enabled, to the surface in front, its own or a dock panel's; so a command
/// reaches a panel in any tab the same way. What is not in the list goes on up
/// the responder chain.
@MainActor final class SurfaceCommands: NSObject {
    private weak var surface: DocumentSurface?

    init(surface: DocumentSurface) {
        self.surface = surface
    }

    /// The pane the commands act on.
    var pane: PaneViewModel? { surface?.commandPane }

    nonisolated static let actions: Set<Selector> = [
        #selector(undo(_:)),
        #selector(redo(_:)),
        #selector(selectAll(_:)),
        #selector(copy(_:)),
        #selector(paste(_:)),
        #selector(pasteWrite),
        #selector(pasteInsert),
        #selector(fillSelectionWithBytes),
        #selector(deleteBytes),
        #selector(toggleInsertMode(_:)),
        #selector(saveDocument),
        #selector(saveDocumentAs),
        #selector(revertDocument),
        #selector(updateInParent),
        #selector(findPattern),
        #selector(toggleFindBar),
        #selector(useSelectionForFind),
        #selector(findInFunctions),
        #selector(findNextMatch),
        #selector(findPreviousMatch),
        #selector(activateTool(_:)),
        #selector(toggleMinimap),
        #selector(toggleMinimapOverview),
        #selector(goToPosition),
        #selector(selectBlock),
        #selector(toggleBookmark),
        #selector(editBookmark),
        #selector(showSegments),
        #selector(addCut),
        #selector(removeSegment(_:)),
        #selector(navigateBack),
        #selector(navigateForward)
    ]

    nonisolated static func handles(_ selector: Selector?) -> Bool {
        selector.map(actions.contains) ?? false
    }

    // MARK: - Edit commands (§7, §12)

    /// Edit ▸ Undo (⌘Z), the standard `undo:`. The tab's controller sits in
    /// the chain ahead of the window, which is what answers `undo:` for text, so
    /// it reaches here for a field being typed in too: that field's typing is
    /// undone, through its own undo manager, and only otherwise the active
    /// pane's last edit.
    @objc func undo(_ sender: Any?) {
        if let text = editedText {
            text.undoManager?.undo()
            return
        }
        _ = try? pane?.undo()
    }

    /// Edit ▸ Redo (⇧⌘Z), the standard `redo:` — routed as Undo is.
    @objc func redo(_ sender: Any?) {
        if let text = editedText {
            text.undoManager?.redo()
            return
        }
        _ = try? pane?.redo()
    }

    /// The text being edited in this window — a field's editor, or any
    /// editable text view — when it has the focus, or nil when it does not.
    private var editedText: NSTextView? {
        guard let text = surface?.viewIfLoaded?.window?.firstResponder as? NSTextView,
              text.isEditable else { return nil }
        return text
    }

    /// Edit ▸ Select All (⌘A) with a dump in focus: every byte of the active
    /// pane. A text field in focus answers the same action itself first and
    /// selects its own text, so this is reached only when no field is edited.
    @objc func selectAll(_ sender: Any?) {
        guard let pane else { return }
        pane.selectAll()
        surface?.host?.filePaneView(for: pane)?.focusHexView()
    }

    /// Edit ▸ Copy (⌘C), the standard `copy:`, with the dump in focus: the
    /// ACTIVE pane's selection. Text in focus — a field, a tool panel's
    /// details rows — answers `copy:` itself first and copies its own text.
    @objc func copy(_ sender: Any?) {
        if let pane { Self.copySelection(of: pane) }
    }

    /// Copies `pane`'s selection to the clipboard: raw bytes (primary, §12.1)
    /// plus uppercase hex text.
    static func copySelection(of pane: PaneViewModel) {
        guard let doc = pane.document, !doc.selection.isEmpty else { return }
        let range = doc.selection.start..<doc.selection.end
        guard let bytes = try? doc.read(at: range.lowerBound, length: Int(range.count)) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(Data(bytes), forType: .rawBytes)  // raw bytes: primary (§12.1)
        pasteboard.setString(ClipboardCodec.hexText(from: bytes), forType: .string)
    }

    /// The standard "Paste" menu item (⌘V → `paste:`) dispatches through the
    /// responder chain (§11). A focused text field's editor implements
    /// `paste:` and pastes text, so the message only reaches this controller
    /// when the first responder has no text-paste of its own — i.e. the hex
    /// view. Paste-write into the dump therefore happens only while a hex
    /// pane holds focus; everywhere else ⌘V is the standard system paste.
    @objc func paste(_ sender: Any?) {
        guard surface?.viewIfLoaded?.window?.firstResponder is HexView, pane?.isOpen == true else { return }
        pasteWrite()
    }

    @objc func pasteWrite() {
        guard let pane, pane.isOpen else { return }
        do {
            let bytes = try pasteboardBytes()
            try pane.pasteWrite(bytes)
        } catch {
            AppAlert.error(L("Paste"), error)
        }
    }

    @objc func pasteInsert() {
        guard let pane, pane.isOpen else { return }
        let bytes: [UInt8]
        do {
            bytes = try pasteboardBytes()
        } catch {
            AppAlert.error(L("Paste Insert"), error)
            return
        }
        guard !bytes.isEmpty else { return }
        let offset = pane.caretOffset
        let response = AppAlert.confirm(
            title: L("Paste Insert?"),
            message: L("Insert %1$@ byte(s) at offset %2$@. Existing bytes from this offset on will shift.",
                       bytes.count, offset.hexNumber),
            confirmTitle: L("Insert"),
            destructive: true,
            suppressible: true
        )
        guard response == .alertFirstButtonReturn else { return }
        do {
            try pane.pasteInsert(bytes)
        } catch {
            AppAlert.error(L("Paste Insert failed."), error)
        }
    }

    /// Edit > Fill Selection with…: fills the ACTIVE pane's selection.
    @objc func fillSelectionWithBytes() {
        if let pane { presentFillSheet(for: pane) }
    }

    func presentFillSheet(for pane: PaneViewModel) {
        guard pane.isOpen, !pane.hexSelection().isEmpty else { return }
        let sheet = FillSheetController(selectionCount: pane.hexSelection().count) { pattern in
            pane.fillSelection(with: pattern)
        }
        surface?.presentAsSheet(sheet)
    }

    /// Edit > Delete Bytes…: deletes the ACTIVE pane's selection, or the caret
    /// byte when the selection is empty.
    @objc func deleteBytes() {
        if let pane { deleteSelectionOrCaret(in: pane) }
    }

    func deleteSelectionOrCaret(in pane: PaneViewModel) {
        guard pane.isOpen else { return }
        let selection = pane.hexSelection()
        let start = selection.start
        let count = selection.isEmpty ? 1 : selection.count
        let response = AppAlert.confirm(
            title: L("Delete %1$@ byte(s)?", count),
            message: L("Bytes from offset %1$@ will be removed. Subsequent offsets will shift — the file structure may be affected.",
                       start.hexNumber),
            confirmTitle: L("Delete"),
            destructive: true,
            suppressible: true
        )
        guard response == .alertFirstButtonReturn else { return }
        do {
            try pane.deleteBytes(in: start..<(start + count))
        } catch {
            AppAlert.error(L("Delete failed."), error)
        }
    }

    /// Edit > Insert Mode: flips the typing mode of the ACTIVE pane. The mode is
    /// per pane and never persisted — one file can be typed into while the other
    /// is being read, and each pane's status bar says which mode it is in (§7.6).
    ///
    /// When on, typing inserts a byte at the caret and shifts the tail right; the
    /// caret becomes a red vertical line at the byte boundary. The one-time
    /// "this shifts the file" warning is injected here rather than at pane
    /// creation, which guarantees the callback exists before any insert-mode
    /// keystroke; it is mode-independent, so re-enabling after a toggle-off never
    /// re-arms it within the same file.
    @objc func toggleInsertMode(_ sender: Any?) {
        pane?.flipInsertMode()
    }

    // MARK: - Save / Save As / Revert (§5)

    @objc func saveDocument() {
        if let pane { surface?.host?.saveDocument(of: pane) }
    }

    @objc func saveDocumentAs() {
        if let pane { surface?.host?.presentSaveAs(for: pane) }
    }

    @objc func revertDocument() {
        if let pane { surface?.host?.revertDocument(of: pane) }
    }

    /// File ▸ Update in Parent: the pane's bytes go back where they were taken
    /// from (`Design/UEFI/UPDATE_IN_PARENT.md` §3).
    @objc func updateInParent() {
        if let pane { surface?.host?.performUpdateInParent(of: pane) }
    }

    /// Revert to Saved for a file, Revert to Original for a part of another
    /// document — one item, titled for the pane it acts on.
    static func validateRevert(_ item: NSMenuItem, for pane: PaneViewModel?) -> Bool {
        guard let pane else { return false }
        if pane.canRevertToOriginal {
            item.title = L("Revert to Original")
            return true
        }
        item.title = L("Revert to Saved")
        // Nothing on disk to revert an untitled document to.
        return pane.isOpen && !pane.isUntitled
    }

    /// The Update in Parent items: named after the parent, enabled while there
    /// is something to put back into a parent that is still open.
    static func validateUpdateInParent(_ item: NSMenuItem, for pane: PaneViewModel?) -> Bool {
        guard let pane, let origin = pane.origin else {
            item.title = L("Update in Parent")
            return false
        }
        item.title = L("Update in “%1$@”", origin.parentName)
        return pane.isOpen && origin.state != .parentClosed && origin.hasChanges(in: pane)
    }

    // MARK: - Find (§11)

    private var find: SurfaceFindController? { surface?.find }

    /// Edit > Find (Cmd+F): shows the non-modal Find bar at the top of the
    /// window (§11).
    @objc func findPattern() {
        guard pane?.isOpen == true else { return }
        find?.show()
    }

    /// The longest selection that can become a find pattern (§11).
    ///
    /// A pattern is a thing to compare a file against, not a piece of the file:
    /// past a kilobyte the field holds three thousand characters of hex that
    /// nobody can read, correct or keep, and the command has stopped being
    /// "search for this". A Select All followed by ⌘E is the case this catches,
    /// and it is answered in words rather than by quietly searching for the
    /// first kilobyte of it — a truncated pattern would find places the user
    /// never asked about.
    static let maxSelectionFindBytes: UInt64 = 1024

    /// Edit > Use Selection for Find (⌘E): the selection becomes the pattern to
    /// search for, and that is all it does — the bar is deliberately **not**
    /// opened, no search is run, and the focus stays in the dump (§11).
    ///
    /// The column the selection was made in is the whole question. In the hex
    /// column the pattern is the bytes, written as a dump writes them; in the
    /// decoded-text column it is the text they read as — and where they read as
    /// no text at all, the bytes again, because a pattern of replacement
    /// characters finds nothing that is in the file. Both readings belong to
    /// `SelectionFindPattern`, which is pure and tested on its own.
    ///
    /// It says nothing while it works. The command is a preparation, run by a
    /// reader who is going on reading, and a plate over the dump for it would
    /// be the effect that ⌘E exists not to have — the field is where the answer
    /// is, for anyone who opens the bar to look.
    @objc func useSelectionForFind() {
        // Over a code pane the bar reads text: the selection in the C or the
        // description is what is taken, never the module's bytes (#41).
        if find?.searchedCode() != nil {
            _ = find?.stageCodeSelection()
            return
        }
        guard let pane, pane.isOpen, let doc = pane.document else { return }
        let selection = doc.selection
        guard !selection.isEmpty else { return }
        guard selection.count <= Self.maxSelectionFindBytes else {
            surface?.host?.showNotice(symbol: "exclamationmark.triangle", lines: [
                L("Selection too long to search for"),
                L("Up to %1$@ bytes can be used as a find pattern.", Self.maxSelectionFindBytes),
            ])
            return
        }
        guard let bytes = try? doc.read(at: selection.start, length: Int(selection.count)) else {
            return
        }
        // Where the caret was typing is where the selection was made (§7): the
        // hex column asks about bytes, the decoded-text column about text.
        let pattern = pane.inputRegion == .ascii
            ? SelectionFindPattern.forText(bytes)
            : SelectionFindPattern.forBytes(bytes)
        find?.bar.stage(pattern)
    }

    /// Edit ▸ Find in All Functions (⇧⌘F): the code pane's Search tab, its
    /// field ready to type in (#41).
    @objc func findInFunctions() {
        find?.showSearchInFunctions(window: surface?.viewIfLoaded?.window)
    }

    /// Edit ▸ Find Next (⌘G): the next match of what the Find bar holds — or
    /// of the find pasteboard's string, when another search put a new one
    /// there (`FindPasteboard`). A closed bar opens, so what is being looked
    /// for is on screen, and the keyboard stays where it was.
    @objc func findNextMatch() { findAgain(.forward) }

    /// Edit ▸ Find Previous (⇧⌘G).
    @objc func findPreviousMatch() { findAgain(.backward) }

    private func findAgain(_ direction: SearchDirection) {
        guard pane?.isOpen == true else { return }
        find?.findAgain(direction, window: surface?.viewIfLoaded?.window)
    }

    /// The toolbar's Find button, which is a switch rather than a command: it
    /// is a thing on screen that is either pressed or not, and pressing it
    /// again is Done.
    ///
    /// ⌘F deliberately does not do this. On an open bar it means "take me to
    /// the field" — the keystroke a reader presses to get back to a pattern
    /// they are editing — and a ⌘F that closed the bar instead would make the
    /// second press undo the first.
    @objc func toggleFindBar() {
        guard pane?.isOpen == true else { return }
        find?.toggle()
    }

    // MARK: - The tool-module and the map

    /// Whether a tool-module may be chosen here. A code screen is a fixed
    /// reader — its function list is the screen's own structure — so the Tools
    /// menu and the toolbar's tool popup are disabled over one.
    var toolSelectionAllowed: Bool { surface?.tools.allowsSelection == true }

    /// Whether the minimap may be shown here. A code screen is functions and
    /// code; the dump below is a reference strip, and a map of it would be a
    /// third view of the same bytes.
    var minimapAllowed: Bool { toolSelectionAllowed }

    /// Tools ▸ ⟨module⟩ and Tools ▸ None. The item carries the tool-module's
    /// identifier in `representedObject`, and None carries nothing, so one
    /// action serves every row.
    ///
    /// The keyboard goes with the choice: to the panel's table when a panel
    /// opens, so the arrow keys walk its rows at once, and back to the dump the
    /// panel read when None closes it.
    @objc func activateTool(_ sender: NSMenuItem) {
        guard toolSelectionAllowed, let tools = surface?.tools else { return }
        let reading = tools.boundPane
        tools.activate(sender.representedObject as? String)
        if let tool = sender.representedObject as? String {
            Analytics.shared.record(.toolOpened(tool: tool, via: UsageStatistics.toolRoute(of: sender)))
        }
        if tools.session != nil {
            tools.session?.focusChoice()
        } else if let reading {
            surface?.host?.filePaneView(for: reading)?.focusHexView()
        }
    }

    /// Toggles the right-hand minimap panel (the toolbar button). The panel is
    /// hidden by default and animated in/out; the split's divider keeps the
    /// user's chosen width between shows.
    @objc func toggleMinimap() {
        guard minimapAllowed, let surface else { return }
        surface.minimap.togglePanel(animated: true)
        surface.host?.revalidateToolbar()
    }

    /// Toggles between the whole-file overview and the detail window. The choice
    /// holds until the open files change, which decides afresh (§19.4). The map
    /// is the front surface's: a panel that is up covers the tab's.
    @objc func toggleMinimapOverview() {
        guard let surface, minimapAllowed,
              surface.minimapView.renderMode == .overview
                || surface.minimapView.overviewIsInformative()
        else { return }
        surface.minimap.setRenderMode(surface.minimapView.renderMode == .overview ? .detail : .overview)
    }

    // MARK: - Back and Forward (§10.6)

    private var history: TabHistory? { surface?.host?.history }

    /// View ▸ Back (⌘[): the place the last jump left.
    @objc func navigateBack() {
        if let pane { history?.goBack(from: pane) }
    }

    /// View ▸ Forward (⌘]): the place Back left.
    @objc func navigateForward() {
        if let pane { history?.goForward(from: pane) }
    }

    var canNavigateBack: Bool { pane.map { history?.canGoBack(from: $0) == true } ?? false }
    var canNavigateForward: Bool { pane.map { history?.canGoForward(from: $0) == true } ?? false }

    // MARK: - Places, bookmarks and segments (§10, §20, §21)

    private var dialogs: PaneDialogs? { surface?.host?.dialogs }

    /// ⌘L: the Go To / Bookmarks form with the offset field focused — the fast
    /// path is unchanged, ⌘L, type, Return (§10.1). Tab moves the keyboard to
    /// the bookmark list, the other half of the same window (§20.5).
    @objc func goToPosition() {
        if let pane { dialogs?.presentGoToForm(for: pane, focus: .offsetField) }
    }

    @objc func selectBlock() {
        guard let pane, pane.isOpen else { return }
        let sheet = SelectBlockSheetController(fileSize: pane.fileSize) { [weak self] selection in
            self?.surface?.host?.recordJump(in: pane, byTool: false, top: nil)
            pane.setSelection(selection)
            // §10.2: show the block's START mid-pane, the way the Find bar
            // centres a match — the block begins where the user looks.
            self?.surface?.host?.filePaneView(for: pane)?.revealOffsetCentered(selection.start)
        }
        surface?.host?.presentAsSheet(sheet)
    }

    /// ⌘D: the active pane's caret row.
    @objc func toggleBookmark() {
        if let pane { dialogs?.toggleBookmarkInPane(pane, rowContaining: pane.hexSelection().start) }
    }

    /// ⇧⌘D: edits the mark on the active pane's caret row — its address and its
    /// name. Enabled only when that row carries one: ⌘D is how a mark is made,
    /// and it opens the same popover, so this command only ever edits (§20.3).
    @objc func editBookmark() {
        if let pane { dialogs?.editBookmarkInPane(pane, rowContaining: pane.hexSelection().start) }
    }

    /// Segments…: the partition's own form — the pieces in a table with a row
    /// editor, a +/− footer, and the Save All button (§21.4). Presented like
    /// the Go To form: a modal window that follows the pane's store, so a cut
    /// made under it from the dump's own context menu is seen in the list.
    @objc func showSegments() {
        if let pane { dialogs?.presentSegmentsForm(pane: pane) }
    }

    /// Edit ▸ Add Cut…: the caret's offset, in a popover with a description —
    /// the cut for an offset you know as a number rather than as a position
    /// (§21.3). No key equivalent: a deliberate act reached from the menu. The
    /// popover is centred in the pane, not anchored to the caret: it is a dialog
    /// pre-filled with a number, not a pointer at a byte.
    @objc func addCut() {
        guard let pane else { return }
        dialogs?.presentCutEditPopover(in: pane, prefill: pane.caretOffset,
                                       anchoredToOffset: false, landsCaretOnTheCut: true)
    }

    /// Merge: merges the piece a position sits in into its neighbour (§21.3). It
    /// acts on a position *inside* a piece — the caret's, from the Edit menu; the
    /// right-clicked byte or address, from the context menu — not on a cut point.
    /// The bytes are untouched: merging a piece changes how the file is read, not
    /// the file. The menu title names the piece and the neighbour it merges into
    /// ("Merge S1 into S0"), so it is never confused with deleting data.
    @objc func removeSegment(_ sender: Any?) {
        let (pane, position): (PaneViewModel, UInt64)
        if let target = (sender as? NSMenuItem)?.representedObject as? OffsetContextTarget {
            (pane, position) = (target.pane, target.offset)
        } else {
            guard let front = self.pane else { return }
            pane = front
            position = pane.caretOffset
        }
        guard let piece = pane.segmentStore.segment(containing: position) else { return }
        pane.segmentStore.removePiece(at: piece.index)
    }
}

// MARK: - Validation

extension SurfaceCommands: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // Text being typed in has its own undo, whether a pane is there or not.
        switch menuItem.action {
        case #selector(undo(_:)) where editedText != nil:
            let undo = editedText?.undoManager
            menuItem.title = undo?.undoMenuItemTitle ?? L("Undo")
            return undo?.canUndo ?? false
        case #selector(redo(_:)) where editedText != nil:
            let undo = editedText?.undoManager
            menuItem.title = undo?.redoMenuItemTitle ?? L("Redo")
            return undo?.canRedo ?? false
        default:
            break
        }
        guard let pane else { return false }
        switch menuItem.action {
        case #selector(toggleInsertMode):
            // A checked toggle reading the ACTIVE pane's mode: the mode is per
            // pane (§7.6), so the checkmark follows the pane the keys go to.
            // Always enabled — it is a mode switch, meaningful even with no file
            // open.
            menuItem.state = pane.isInsertMode ? .on : .off
            return true
        case #selector(undo(_:)):
            // A step made on the user's behalf by something with a name of its
            // own says what it was — "Undo Add Microcode" (§26). Ordinary
            // editing has no name, and the item stays the bare verb.
            menuItem.title = pane.undoLabel.map { L("Undo %1$@", $0) } ?? L("Undo")
            return pane.isOpen
        case #selector(redo(_:)):
            menuItem.title = pane.redoLabel.map { L("Redo %1$@", $0) } ?? L("Redo")
            return pane.isOpen
        case #selector(pasteInsert), #selector(deleteBytes), #selector(selectAll(_:)),
             #selector(saveDocument), #selector(saveDocumentAs),
             #selector(findPattern), #selector(findNextMatch), #selector(findPreviousMatch),
             #selector(goToPosition), #selector(selectBlock):
            return pane.isOpen
        case #selector(toggleBookmark):
            // The title says what ⌘D will do to the caret's row: add a mark,
            // or delete the one that is there.
            let marked = pane.bookmarks?.bookmark(atRowContaining: pane.hexSelection().start) != nil
            menuItem.title = marked ? L("Delete Bookmark") : L("Add Bookmark")
            // Nothing to mark where the pane has no list: a decompressed body's
            // rows are at no address in the file the marks belong to (§20.7).
            return pane.isOpen && pane.bookmarks != nil
        case #selector(editBookmark):
            // There is nothing to edit on a row that carries no mark, and ⌘D is
            // what makes one (§20.3).
            return pane.isOpen
                && pane.bookmarks?
                    .bookmark(atRowContaining: pane.hexSelection().start) != nil
        case #selector(addCut):
            // A cut needs bytes to split: an empty pane has none (§21.3).
            return pane.isOpen && pane.fileSize > 0
        case #selector(removeSegment(_:)):
            // A piece can be removed only when there is a neighbour to merge it
            // into (§21.3) — the first piece into the one below, any other into
            // the one above. The position is the right-clicked one from the
            // context menu, or the caret from the Edit menu.
            let front = pane
            let (pane, position): (PaneViewModel, UInt64)
            if let target = menuItem.representedObject as? OffsetContextTarget {
                (pane, position) = (target.pane, target.offset)
            } else {
                pane = front
                position = pane.caretOffset
            }
            guard pane.isOpen else { return false }
            let piece = pane.segmentStore.segment(containing: position)
            // Name the piece and the neighbour it merges into, so the menu says
            // what it will do (§21.3) — "Merge S1 into S0", not a bare "Merge".
            menuItem.title = piece.map { $0.mergeTitle } ?? L("Merge")
            return piece != nil && pane.segmentStore.current.pieces.count > 1
        case #selector(activateTool(_:)):
            // A radio group: the active tool-module is checked, and a
            // tool-module needs a file to work on. None is always available —
            // it is how the panel is closed. Over a code screen there is no
            // choice at all: the screen is the tool.
            guard toolSelectionAllowed else {
                menuItem.state = .off
                return false
            }
            guard let tools = surface?.tools else { return false }
            let (enabled, state) = tools.menuState(for: menuItem.representedObject as? String,
                                                   fileIsOpen: pane.isOpen)
            menuItem.state = state
            return enabled
        case #selector(toggleMinimapOverview):
            // A check, because both modes are a minimap. Disabled with no file
            // open (nothing to overview), and for a file the overview could only
            // magnify — the same rule that greys out the header switch's Overview
            // half (§19.4).
            guard pane.isOpen, let frontMap = surface?.minimapView else { return false }
            menuItem.state = frontMap.renderMode == .overview ? .on : .off
            return minimapAllowed
                && (frontMap.renderMode == .overview || frontMap.overviewIsInformative())
        case #selector(toggleMinimap):
            // A Show/Hide item names what it will do, so the title flips with
            // the panel's state (§19). Disabled with no file open: the empty
            // window's panel is hidden and the item has nothing to toggle (§19).
            guard pane.isOpen, let surface else { return false }
            menuItem.title = surface.minimapPanelVisible ? L("Hide Minimap") : L("Show Minimap")
            return minimapAllowed
        case #selector(navigateBack):
            return canNavigateBack
        case #selector(navigateForward):
            return canNavigateForward
        case #selector(findInFunctions):
            // Only a code pane has functions to search.
            return find?.searchedCode() != nil
        case #selector(useSelectionForFind):
            // It acts on the selection, so it is dimmed without one: ⌘E with
            // nothing selected would have nothing to take (§11).
            if let code = find?.searchedCode() { return code.findSelection != nil }
            return pane.isOpen && !pane.hexSelection().isEmpty
        case #selector(revertDocument):
            return Self.validateRevert(menuItem, for: pane)
        case #selector(updateInParent):
            return Self.validateUpdateInParent(menuItem, for: pane)
        case #selector(copy(_:)), #selector(fillSelectionWithBytes):
            // Both act on the selection, so both are dimmed without one.
            return pane.isOpen && !pane.hexSelection().isEmpty
        case #selector(NSText.paste(_:)):
            // ⌘V pastes text into a focused field editor (standard system
            // paste) or, when the hex dump holds focus, writes bytes into
            // the active pane via HexView.paste(_:) (§11). Everywhere else
            // the item is disabled, so paste never fires on the wrong target.
            if surface?.viewIfLoaded?.window?.firstResponder is NSTextView { return true }
            if surface?.viewIfLoaded?.window?.firstResponder is HexView { return pane.isOpen }
            return false
        default:
            return true
        }
    }
}

extension PaneViewModel {
    /// Flips the typing mode of the pane — the Edit menu acts on the active one, a
    /// click on a pane's status-bar indicator on the pane that was clicked
    /// (§7.6). The mode is per pane either way, and the pane whose mode changed
    /// is the one that redraws its OVR/INS indicator.
    func flipInsertMode() {
        isInsertMode.toggle()
        confirmInsertModeWarning = { [weak self] in
            guard let self else { return true }
            let offset = self.caretOffset
            let response = AppAlert.confirm(
                title: L("Insert?"),
                message: L("Inserting at offset %1$@ shifts every byte from here on — the file structure may be affected.",
                           offset.hexNumber),
                // Typing, not pasting: English says "Insert" for both, and a
                // language that does not has somewhere to say so.
                confirmTitle: L("Insert", context: "typing"),
                destructive: true,
                suppressible: true
            )
            return response == .alertFirstButtonReturn
        }
    }
}

// MARK: - Clipboard

enum PasteError: LocalizedError {
    case noClipboardData

    var errorDescription: String? {
        switch self {
        case .noClipboardData:
            return L("The clipboard does not contain raw bytes or a valid hex byte sequence.")
        }
    }
}

/// Custom pasteboard type carrying raw bytes (§12.1). `public.data` is not a
/// defined PasteboardType member, and system types like `public.utf8-plain-text`
/// are interpreted by other apps as text, not bytes.
extension NSPasteboard.PasteboardType {
    static let rawBytes = NSPasteboard.PasteboardType("dev.maxik.ByteRipper.rawBytes")
}

private func pasteboardBytes() throws -> [UInt8] {
    let pasteboard = NSPasteboard.general
    if let data = pasteboard.data(forType: .rawBytes) {
        return [UInt8](data)
    }
    if let text = pasteboard.string(forType: .string) {
        return try ClipboardCodec.bytes(fromHexText: text)
    }
    throw PasteError.noClipboardData
}

extension SurfaceCommands: NSToolbarItemValidation {
    /// The toolbar's items for what is in front: whether each is enabled, and
    /// the state it shows. The tab's own validation hands these over.
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.action {
        case #selector(navigateBack):
            return canNavigateBack
        case #selector(navigateForward):
            return canNavigateForward
        case #selector(toggleFindBar), #selector(goToPosition), #selector(showSegments):
            // The document commands need a dump to act on, exactly like the menu
            // items they mirror (§24.1).
            return pane?.isOpen == true
        case #selector(activateTool(_:)):
            // The pull-down's first row is what it displays, so the name of the
            // tool-module in force is written there rather than selected
            // (Design/TOOL_MODULES_PLAN.md). Re-sized when it changes: the
            // toolbar lays a view-backed item out at the view's own width.
            if let button = item.view as? NSPopUpButton, let title = button.menu?.items.first {
                let name = surface?.tools.activeModule?.title ?? MainWindowController.noToolTitle
                if title.title != name {
                    title.title = name
                    button.sizeToFit()
                    button.invalidateIntrinsicContentSize()
                }
            }
            // A code screen has no room for a tool-module: its own function
            // list is the structure.
            return pane?.isOpen == true && toolSelectionAllowed
        case #selector(toggleMinimap):
            // The icon says whether the map in front is showing — the panel's
            // when one is up, the tab's otherwise — since that is the one the
            // click toggles. No file open, no map to show: the empty window's
            // panel is hidden and the toggle has nothing to switch (§19). A
            // code screen has no map at all.
            let shown = surface?.minimapPanelVisible == true
            item.image = NSImage(systemSymbolName: shown ? "rectangle.righthalf.inset.filled" : "sidebar.right",
                                 accessibilityDescription: shown ? L("Hide Minimap") : L("Show Minimap"))
            return pane?.isOpen == true && minimapAllowed
        default:
            return true
        }
    }
}
