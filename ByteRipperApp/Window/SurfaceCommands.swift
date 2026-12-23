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
        #selector(updateInParent)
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
             #selector(saveDocument), #selector(saveDocumentAs):
            return pane.isOpen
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
