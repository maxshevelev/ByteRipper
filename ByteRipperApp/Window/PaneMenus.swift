import Analytics
import ByteRipperCore
import Cocoa
import KeyBindings
import Localization
import PartCodec
import ToolModuleKit
import UEFIContentSource
import UEFIImage

/// The context menus of a pane: the header's, the dump's, the status bar's and
/// the map's, and
/// what their items do.
///
/// One per tab, for the panes of the tab and of the panels over it: each menu
/// is told its pane when it is built, and its items carry it, so an item acts
/// where the pointer was, whichever pane is in front.
@MainActor final class PaneMenus: NSObject, NSMenuItemValidation {
    private weak var host: (any SurfaceHost)?

    /// Where the context menu's Save Selection as… panel goes; the same shape
    /// as the tool save panel's, for the right-clicked pane's selected bytes.
    var selectionSavePanel: ((NSSavePanel) -> URL?)?

    init(host: any SurfaceHost) {
        self.host = host
    }

    // MARK: - What an item carries

    /// The piece a segment-menu item acts on, carried in the item's
    /// `representedObject` — the way the offset menu carries its target. The
    /// pane is the one the menu was built for — the strip's, the dump's own —
    /// resolved when the menu is built rather than looked up again in the
    /// action: a fragment panel's pane is not on the minimap at all, so a map
    /// index would not reach it.
    /// Internal so a test can verify the piece an item carries.
    final class SegmentMenuTarget: NSObject {
        let pane: PaneViewModel
        let pieceIndex: Int
        /// Where the item's Edit popover hangs off: the view that anchors it and
        /// the rect within that view — the pointer's own spot on the strip for
        /// the strip's menu, the right-clicked byte's cell in the hex view for
        /// the dump's own — so the popover opens where the menu did rather than
        /// at the piece's whole block (§21.4).
        let anchor: SegmentMenuAnchor
        init(pane: PaneViewModel, pieceIndex: Int, anchor: SegmentMenuAnchor) {
            self.pane = pane
            self.pieceIndex = pieceIndex
            self.anchor = anchor
        }
    }

    /// The anchor a segment Edit popover hangs off (§21.4): the view to show it
    /// from and the rect in that view's coordinates to point it at.
    struct SegmentMenuAnchor {
        let view: NSView
        let rect: NSRect
    }

    /// The zone a gutter-menu item acts on, carried in the item's
    /// `representedObject` — the way the strip's menu carries its piece.
    ///
    /// The *id* rather than the zone: a tool-module can republish between the
    /// menu opening and the item being picked, and the id is what survives that
    /// (a tool-module keeps its ids across a rebuild, `Zone.id`). The action
    /// looks the zone up again, so it acts on the file as it is now or on
    /// nothing at all.
    ///
    /// The pane is resolved when the menu is built, from the map that was
    /// clicked, as the strip's menu resolves its piece's: a fragment panel's
    /// map is not the tab's, and an index into the tab's maps would find the
    /// dump behind the panel instead of the part.
    final class ZoneMenuTarget: NSObject {
        weak var pane: PaneViewModel?
        let zoneID: Zone.ID
        init(pane: PaneViewModel, zoneID: Zone.ID) {
            self.pane = pane
            self.zoneID = zoneID
        }
    }

    // MARK: - What a view is given

    /// Wires a pane view's Offset-column double click to the bookmark gesture, so
    /// it resolves THIS pane even when it is not the active one (§20.3).
    func wireBookmarkDoubleClick(_ paneView: FilePaneView, for pane: PaneViewModel) {
        paneView.onOffsetDoubleClick = { [weak self] offset in
            self?.host?.dialogs.handleOffsetDoubleClick(in: pane, rowContaining: offset)
        }
    }

    /// Wires a pane view's status-bar controls, each of which acts on THIS pane
    /// rather than on the active one: the file size's and the offset's copy
    /// menus (§3.4), and the OVR/INS indicator's click, which flips the mode of
    /// the pane it is drawn in (§7.6).
    func wireStatusBar(_ paneView: FilePaneView, for pane: PaneViewModel) {
        paneView.statusSizeMenuProvider = { [weak self] size, form in
            self?.makeSizeMenu(size: size, form: form) ?? NSMenu()
        }
        paneView.statusOffsetMenuProvider = { [weak self] digits in
            self?.makeStatusOffsetMenu(digits: digits) ?? NSMenu()
        }
        paneView.onTypingModeToggle = {
            pane.flipInsertMode()
        }
    }

    // MARK: - The header's menu

    /// Builds the right-click menu for a pane's header. It carries the same
    /// items as the menu bar's File submenu (plus the header-only Copy File
    /// Name / Copy Full Path and Show in Finder), and every item's action
    /// resolves the pane captured here (via `representedObject`) — so New,
    /// Open, Save and Close always act on the header that was right-clicked,
    /// even when another pane is active or only one pane is open. A final
    /// separate block holds Swap Panels, which is mode-scoped (comparison only)
    /// and so carries no `representedObject`.
    func makePaneMenu(for pane: PaneViewModel) -> NSMenu {
        let menu = NSMenu(title: L("File"))
        // An item that is also a File command shows that command's shortcut,
        // as the chosen profile has it (`KeyboardShortcuts`): the menu is the
        // File menu's twin, and must not teach a key the bar has given away.
        // New, Open, Duplicate and Swap are about the tab's own panes, so they are
        // the tab's: one that has no such command shows them disabled.
        func add(_ title: String, _ action: Selector, _ command: String? = nil, ofTab: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = ofTab ? host : self
            item.representedObject = pane
            if let command { KeyboardShortcuts.showShortcut(of: command, on: item) }
        }
        add(L("New File"), #selector(MainViewController.newDocumentInPane(_:)), MenuCommandID.newFile, ofTab: true)
        add(L("Open…"), #selector(MainViewController.openInPane(_:)), MenuCommandID.open, ofTab: true)
        menu.addItem(.separator())
        add(L("Save"), #selector(savePaneDocument(_:)), MenuCommandID.save)
        add(L("Save As…"), #selector(savePaneDocumentAs(_:)), MenuCommandID.saveAs)
        // Rename (§23) sits with the two Saves because it is the third thing
        // that decides what this document is called — and the only one of them
        // that writes nothing. Enabled for an unsaved document alone; a file's
        // name is its file's.
        add(L("Rename"), #selector(renamePaneDocument(_:)))
        add(L("Revert to Saved"), #selector(revertPaneDocument(_:)), MenuCommandID.revert)
        // Update in Parent (`Design/UEFI/UPDATE_IN_PARENT.md` §3): with the
        // Saves, for a tab opened from a part of another document.
        add(L("Update in Parent"), #selector(updatePaneInParent(_:)), MenuCommandID.updateInParent)
        menu.addItem(.separator())
        // The join twins (§22.1): beside the file-scoped commands, acting on
        // THIS pane (the menu's representedObject) rather than the active one.
        // Insert (at the start) is grouped with the edit commands above;
        // Append (at the end) sits in its own block — the menu bar's File
        // submenu's order, mirrored here.
        add(L("Insert File at Start…"), #selector(insertFileAtStartInPane(_:)), MenuCommandID.insertAtStart)
        add(L("Append File…"), #selector(appendFileInPane(_:)), MenuCommandID.append)
        menu.addItem(.separator())
        // Duplicate (§23): the other direction from the joins — this pane's
        // content goes out into the free pane, rather than a file coming in. Its
        // own block, because it is the only item here that is about the window's
        // second pane.
        add(L("Duplicate"), #selector(MainViewController.duplicatePaneDocument(_:)), MenuCommandID.duplicate, ofTab: true)
        // Open in New Tab: the same subject as Duplicate — where this document
        // lives — pointing the other way. Duplicate sends a copy into the free
        // pane; this sends the document itself out to a tab of its own, leaving
        // the comparison behind as a single file (`Design/TABS_PLAN.md`).
        add(L("Open in New Tab"), #selector(openPaneInNewTab(_:)))
        menu.addItem(.separator())
        // Copy File Name / Copy Full Path are header-only, like Show in Finder
        // below: they put THIS pane's file's name (or its whole path) on the
        // clipboard, which is a per-pane act, so the menu bar's File submenu
        // (active-pane) doesn't duplicate them. They need a real file to copy —
        // nothing for an empty pane, no name or path for an untitled document —
        // so validation disables them there, the same rule as Show in Finder.
        add(L("Copy File Name"), #selector(copyPaneFileName(_:)))
        add(L("Copy Full Path"), #selector(copyPaneFullPath(_:)))
        menu.addItem(.separator())
        // Show in Finder is header-only: it reveals THIS pane's file in the
        // Finder, which is a per-pane act, so the menu bar's File submenu
        // (active-pane) doesn't duplicate it. It keeps its own block between
        // the two join commands.
        add(L("Show in Finder"), #selector(showPaneInFinder(_:)))
        add(L("Close"), #selector(closePaneDocument(_:)), MenuCommandID.close)
        // Swap Panels is a comparison-mode command, not a per-pane File action,
        // so it gets its own block and targets `swapPanes` directly.
        menu.addItem(.separator())
        let swapItem = menu.addItem(withTitle: L("Swap Panels"),
                                    action: #selector(MainViewController.swapPanes),
                                    keyEquivalent: "")
        swapItem.target = host
        return menu
    }

    private func pane(from sender: Any?) -> PaneViewModel? {
        (sender as? NSMenuItem)?.representedObject as? PaneViewModel
    }

    /// Saves the pane that owns the menu item — the header context menu's Save
    /// routes here so it always targets its own pane, never the active one
    /// (§4/§5). Both the menu bar and the context menu share
    /// `host?.saveDocument(of:)`.
    @objc func savePaneDocument(_ sender: Any?) {
        guard let pane = pane(from: sender) else { return }
        host?.saveDocument(of: pane)
    }

    @objc func savePaneDocumentAs(_ sender: Any?) {
        guard let pane = pane(from: sender) else { return }
        host?.presentSaveAs(for: pane)
    }

    /// Rename from the pane's header menu (§23): the title turns into a field in
    /// the header, so the name is typed where it is read rather than in a sheet
    /// raised to hold one short string.
    ///
    /// Only an unsaved document has a name to change this way — the item is
    /// disabled otherwise — and the pane view owns the editing, since the field
    /// belongs to the header it stands in.
    @objc func renamePaneDocument(_ sender: Any?) {
        guard let pane = pane(from: sender), pane.canRename else { return }
        host?.filePaneView(for: pane)?.beginRenaming()
    }

    /// Reverts the pane that owns the menu item — the header context menu's
    /// Revert routes here so it always targets its own pane (§4/§5). Both the
    /// menu bar and the context menu share `host?.revertDocument(of:)`.
    @objc func revertPaneDocument(_ sender: Any?) {
        guard let pane = pane(from: sender) else { return }
        host?.revertDocument(of: pane)
    }

    /// The pane header's Update in Parent: the same, for that pane.
    @objc func updatePaneInParent(_ sender: Any?) {
        guard let pane = pane(from: sender) else { return }
        host?.performUpdateInParent(of: pane)
    }

    @objc func insertFileAtStartInPane(_ sender: Any?) {
        guard let pane = pane(from: sender) else { return }
        host?.joinFile(at: .start, in: pane)
    }

    /// The pane-menu twins: the same join, acting on the pane the menu was built
    /// for (§22.1) rather than the active one.
    @objc func appendFileInPane(_ sender: Any?) {
        guard let pane = pane(from: sender) else { return }
        host?.joinFile(at: .end, in: pane)
    }

    /// Pane menu ▸ Open in New Tab: this pane's document leaves for a tab of its
    /// own, and the window it left keeps the other file on its own.
    ///
    /// The document is **moved**, not opened again: re-opening the URL would put
    /// two live documents over one file, which is exactly what §4.1 rule 6
    /// exists to prevent, and the unsaved edits, the undo history, the segments
    /// and the change watcher would all be left behind. Moving the pane object
    /// takes every one of them along by construction.
    @objc func openPaneInNewTab(_ sender: Any?) {
        guard let pane = pane(from: sender) else { return }
        host?.moveToNewTab(pane)
    }

    /// The on-disk URL behind the pane a header context-menu item was built for,
    /// when there is one to copy. Empty panes have nothing, and an untitled
    /// document's only URL is a placeholder with no file behind it — both need
    /// the menu item to stay disabled (validation), so nil here is unreachable
    /// for an enabled item and merely makes the action a no-op.
    private func copyableURL(from sender: Any?) -> URL? {
        guard let pane = pane(from: sender), pane.isOpen, !pane.isUntitled else { return nil }
        return pane.document?.url
    }

    /// Header context menu > Copy File Name: copies just the right-clicked
    /// pane's file name ("bios.bin", no directory) to the clipboard. Resolves
    /// the pane the item was built for, so it copies that pane's file even when
    /// another pane is active.
    @objc func copyPaneFileName(_ sender: Any?) {
        guard let url = copyableURL(from: sender) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.lastPathComponent, forType: .string)
    }

    /// Header context menu > Copy Full Path: copies the right-clicked pane's
    /// file's full POSIX path ("/Users/…/bios.bin") to the clipboard. Like Copy
    /// File Name it resolves the item's own pane, never the active pane.
    @objc func copyPaneFullPath(_ sender: Any?) {
        guard let url = copyableURL(from: sender) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.path, forType: .string)
    }

    /// Reveals the right-clicked pane's file in the Finder (header context
    /// menu). Resolves the pane the menu item was built for — so it shows the
    /// file even when another pane is active — and needs a real file on disk:
    /// an empty pane has nothing, and an untitled document has no URL to reveal.
    @objc func showPaneInFinder(_ sender: Any?) {
        guard let pane = pane(from: sender),
              pane.isOpen,
              !pane.isUntitled,
              let url = pane.document?.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Header context menu > Close: closes THIS pane (the active-pane Close in
    /// the menu bar keeps its own behavior).
    @objc func closePaneDocument(_ sender: Any?) {
        guard let pane = pane(from: sender), pane.isOpen else { return }
        host?.close(pane)
    }

    // MARK: - The dump's menu

    /// Builds the context menu for a right-clicked address in the Offset column:
    /// "Copy offset" (copies the hex offset to the clipboard), then "Select Block
    /// from Here at «address»", both resolving THIS pane (the header-menu pattern of
    /// §4/§5) and the clicked offset (§10.2). When the clicked byte lies inside
    /// the pane's current selection, the menu instead leads with selection-scoped
    /// actions — Copy, Fill Selection with…, Delete Bytes — that act on the
    /// right-clicked pane's selection, never the active pane's (§10.2). Between
    /// them and the bookmark block sits the segment block (§21.3): Split Here
    /// for the position, and — once the pane is cut into more than one piece —
    /// the piece's own Save/Replace/Select/Edit beside it, the same items the
    /// strip's menu offers for the piece under the pointer.
    func makeOffsetMenu(for pane: PaneViewModel, offset: UInt64) -> NSMenu {
        let menu = NSMenu(title: L("Offset"))
        let selection = pane.hexSelection()
        // The annotations' items stand with Add Annotation…, at the end of
        // the selection's block — or, with no selection under the pointer,
        // where that block would be.
        if !selection.isEmpty, offset >= selection.start, offset < selection.end {
            addSelectionMenuItems(to: menu, for: pane, offset: offset)
            addNoteMenuItems(to: menu, for: pane, offset: offset)
            menu.addItem(.separator())
        } else if addNoteMenuItems(to: menu, for: pane, offset: offset) {
            menu.addItem(.separator())
        }
        let copy = menu.addItem(withTitle: L("Copy offset"),
                                action: #selector(copyOffset(_:)),
                                keyEquivalent: "")
        copy.target = self
        copy.representedObject = OffsetContextTarget(pane: pane, offset: offset)
        menu.addItem(.separator())
        let select = menu.addItem(withTitle: L("Select Block from Here at %1$@", offset.bareAddress),
                                  action: #selector(selectBlockFromHere(_:)),
                                  keyEquivalent: "")
        select.target = self
        select.representedObject = OffsetContextTarget(pane: pane, offset: offset)
        addZoneMenuItems(to: menu, for: pane, offset: offset)
        addToolMenuItems(to: menu, for: pane, offset: offset)
        // The segment block (§21.3): the commands that shape the file's
        // partition, set off from the address-scoped commands above and the
        // bookmark commands below by their own separators.
        menu.addItem(.separator())
        addSegmentMenuItems(to: menu, for: pane, offset: offset)
        // No bookmark block at all where the pane has no list (§20.7): a
        // decompressed body's offsets reach nothing in the file's list, so
        // there is no row here to mark.
        if pane.bookmarks != nil {
            menu.addItem(.separator())
            addBookmarkMenuItems(to: menu, for: pane, offset: offset)
        }
        return menu
    }

    /// The selection-scoped context-menu items (§10.2). Each carries the
    /// right-clicked pane (plus offset) so its action resolves THIS pane's
    /// selection, exactly as the offset items below resolve the pane.
    private func addSelectionMenuItems(to menu: NSMenu, for pane: PaneViewModel, offset: UInt64) {
        let target = OffsetContextTarget(pane: pane, offset: offset)
        let copy = menu.addItem(withTitle: L("Copy"),
                                action: #selector(copyPaneSelection(_:)),
                                keyEquivalent: "")
        copy.target = self
        copy.representedObject = target
        // Only where there is another pane to copy into: a comparison, and a
        // pane of the tab's own rather than a fragment panel's.
        if host?.panesMoving(with: pane).isEmpty == false {
            // help: menu.edit.copy-to-other-pane
            let copyTo = menu.addItem(withTitle: L("Copy to Other Pane"),
                                      action: #selector(MainViewController.copyPaneSelectionToOtherPane(_:)),
                                      keyEquivalent: "")
            copyTo.target = host
            copyTo.representedObject = target
        }
        let save = menu.addItem(withTitle: L("Save Selection as…"),
                                action: #selector(savePaneSelectionAs(_:)),
                                keyEquivalent: "")
        save.target = self
        save.representedObject = target
        let fill = menu.addItem(withTitle: L("Fill Selection with…"),
                                action: #selector(fillPaneSelection(_:)),
                                keyEquivalent: "")
        fill.target = self
        fill.representedObject = target
        let delete = menu.addItem(withTitle: L("Delete Bytes…"),
                                  action: #selector(deletePaneSelection(_:)),
                                  keyEquivalent: "")
        delete.target = self
        delete.representedObject = target
        // A note of the person's own on the selected bytes.
        if AgentAnnotationTools.current != nil, pane.document != nil {
            menu.addItem(.separator())
            let note = menu.addItem(withTitle: L("Add Annotation…"),
                                    action: #selector(addNoteToSelection(_:)),
                                    keyEquivalent: "")
            note.target = self
            note.representedObject = pane
        }
    }

    /// The zone block: a right-click inside a zone a tool-module published
    /// offers that zone by name (`Design/TOOL_MODULES_PLAN.md`). Nothing at all
    /// where there are no zones — which is most files, most of the time.
    ///
    /// Zones nest, so a byte is often inside several: the FIT table, the row in
    /// it, the microcode a row points at. All of them are offered, innermost
    /// first, because the smallest zone under the pointer is the one being
    /// aimed at.
    private func addZoneMenuItems(to menu: NSMenu, for pane: PaneViewModel, offset: UInt64) {
        let zones = pane.zones.zones(containing: offset).reversed().map { $0 }
        guard !zones.isEmpty else { return }
        menu.addItem(.separator())

        func item(_ title: String, _ action: Selector, _ zone: Zone) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = ZoneContextTarget(pane: pane, zone: zone, offset: offset)
            return item
        }
        // One zone is a single named item — there is nothing to choose between —
        // and several become a submenu, innermost first, listing every zone.
        if zones.count > 1 {
            let parent = menu.addItem(withTitle: L("Select Zone"), action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: L("Select Zone"))
            for zone in zones { submenu.addItem(item(zone.name, #selector(selectZone(_:)), zone)) }
            parent.submenu = submenu
        } else {
            menu.addItem(item(L("Select Zone “%1$@”", zones[0].name), #selector(selectZone(_:)), zones[0]))
        }
        // Open Zone mirrors the choice, taking the picked zone's bytes
        // out into a document of their own.
        if zones.count > 1 {
            let parent = menu.addItem(withTitle: L("Open Zone"),
                                      action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: L("Open Zone"))
            for zone in zones {
                submenu.addItem(item(zone.name, #selector(openZoneInPanel(_:)), zone))
            }
            parent.submenu = submenu
        } else {
            menu.addItem(item(L("Open Zone “%1$@”", zones[0].name),
                              #selector(openZoneInPanel(_:)), zones[0]))
        }
        // Save Zone as… mirrors the choice, writing the picked zone's bytes out.
        if zones.count > 1 {
            let parent = menu.addItem(withTitle: L("Save Zone as…"), action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: L("Save Zone as…"))
            for zone in zones { submenu.addItem(item(zone.name, #selector(saveZone(_:)), zone)) }
            parent.submenu = submenu
        } else {
            menu.addItem(item(L("Save Zone “%1$@” as…", zones[0].name), #selector(saveZone(_:)), zones[0]))
        }
    }

    /// The tool block: what the open tool-module offers for the right-clicked
    /// byte (`ToolDumpAction`), as one item named after the tool-module with
    /// its commands in a submenu — **UEFI Structure ▸ Show in Tree** — so it is
    /// clear whose they are. Nothing at all without a tool-module, in a pane
    /// it is not reading, or when it offers nothing here.
    // help: menu.offset.tool
    private func addToolMenuItems(to menu: NSMenu, for pane: PaneViewModel, offset: UInt64) {
        guard let tools = host?.tools(reading: pane), let offered = tools.dumpActions(at: offset, in: pane) else { return }
        menu.addItem(.separator())
        let parent = menu.addItem(withTitle: offered.title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: offered.title)
        for action in offered.actions {
            let item = NSMenuItem(title: action.title, action: #selector(performToolDumpAction(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = ToolDumpActionTarget(tools: tools, action: action)
            submenu.addItem(item)
        }
        parent.submenu = submenu
    }

    /// The segment block of the offset context menu (§21.3): *Split Here at «address»* opens
    /// the Add Cut popover pre-filled with the right-clicked byte or address,
    /// and *Merge* merges the piece that position sits into its neighbour. Both
    /// act on the right-clicked position — the thing the menu was opened on.
    /// The Merge item's title is renamed by validation to name the piece and its
    /// neighbour ("Merge S1 into S0").
    ///
    /// Between them, the block offers what the strip's menu offers for a piece
    /// (§21.3) — Save Segment…, Replace Segment from File…, Select Segment and
    /// Edit Segment — the same items and the same actions, acting on the piece
    /// the right-clicked byte sits in rather than the piece under the pointer.
    /// Those items and Merge work on a partition, so they appear only when the
    /// pane is cut into more than one piece: with no cuts the block is Split
    /// Here alone (Revert Segment, the source file's item, excepted).
    private func addSegmentMenuItems(to menu: NSMenu, for pane: PaneViewModel, offset: UInt64) {
        let target = OffsetContextTarget(pane: pane, offset: offset)
        func add(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = target
        }
        add(L("Split Here at %1$@", offset.bareAddress), #selector(splitHere(_:)))
        // The rest of the block works on a partition: with no cuts there is one
        // whole-file piece and nothing to save out, swap, select, rename or
        // merge, so the block stays Split Here alone (§21.3).
        if pane.segmentStore.segments.count > 1 {
            // The piece the right-clicked byte sits in: a pane without bytes
            // has none, and the block stays the position's own pair.
            if let piece = pane.segmentStore.segment(containing: offset) {
                let pieceTarget = SegmentMenuTarget(
                    pane: pane, pieceIndex: piece.index,
                    anchor: segmentEditAnchor(for: offset, in: pane))
                func pieceItem(_ title: String, _ action: Selector) {
                    let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                    item.target = self
                    item.representedObject = pieceTarget
                }
                menu.addItem(.separator())
                pieceItem(L("Save Segment %1$@…", piece.label),
                          #selector(segmentMenuSaveSegment(_:)))
                pieceItem(L("Replace Segment %1$@ from File…", piece.label),
                          #selector(segmentMenuReplaceSegment(_:)))
                menu.addItem(.separator())
                // Select/Edit/Merge grouped as the strip's menu has them: the
                // selection- and partition-shaping acts after the file I/O.
                pieceItem(L("Select Segment %1$@", piece.label),
                          #selector(segmentMenuSelectSegment(_:)))
                pieceItem(L("Edit Segment %1$@", piece.label),
                          #selector(segmentMenuEditSegment(_:)))
            }
            // The surface's own command, the one the Edit menu has.
            add(L("Merge"), #selector(SurfaceCommands.removeSegment(_:)))
            menu.items.last?.target = host?.surface(of: pane)?.commands
        }
        // Revert Segment to «file» (§21.7): only where the piece under the
        // click came from one, and named for it, the way the strip's menu is.
        // It is the source file's item, not the partition's, so it shows even
        // with no cuts — a whole-file piece can have been replaced from one.
        if let piece = pane.segmentStore.segment(containing: offset),
           let source = pane.segmentSource(of: piece) {
            let item = menu.addItem(withTitle: L("Revert Segment %1$@ to “%2$@”", piece.label, source.name),
                                    action: #selector(revertSegmentAtOffset(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = target
            item.isEnabled = pane.canRevertSegment(piece)
        }
    }

    /// Where the dump's own Edit Segment popover hangs off (§21.4): the
    /// right-clicked byte's own cell in its hex view — the byte the menu was
    /// opened on. Without a pane view (a menu built off-screen, as in a test)
    /// it falls back to the controller's view with a degenerate rect, where the
    /// popover simply has nothing particular to point at.
    private func segmentEditAnchor(for offset: UInt64, in pane: PaneViewModel) -> SegmentMenuAnchor {
        if let paneView = host?.filePaneView(for: pane) {
            let (view, rect) = paneView.byteCellAnchor(for: offset)
            return SegmentMenuAnchor(view: view, rect: rect)
        }
        return SegmentMenuAnchor(view: host?.viewIfLoaded ?? NSView(), rect: .zero)
    }

    /// The bookmark block of the offset context menu (§20.3): what can be done
    /// to the clicked row, said outright — *Add Bookmark at «address»* on a row
    /// with no mark, *Delete Bookmark at «address»* and *Edit Bookmark…* on one
    /// that has. The address is the ROW's, not the clicked byte's: a right-click
    /// on a byte marks its row (§20.1), and the title is what says so.
    private func addBookmarkMenuItems(to menu: NSMenu, for pane: PaneViewModel, offset: UInt64) {
        let target = OffsetContextTarget(pane: pane, offset: offset)
        let address = BookmarkStore.row(containing: offset).bareAddress
        func add(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = target
        }
        if pane.bookmarks?.bookmark(atRowContaining: offset) != nil {
            add(L("Delete Bookmark at %1$@", address), #selector(deleteBookmarkAtOffset(_:)))
            add(L("Edit Bookmark…"), #selector(editBookmarkAtOffset(_:)))
        } else {
            add(L("Add Bookmark at %1$@", address), #selector(addBookmarkAtOffset(_:)))
        }
    }

    /// The offset-context target carried by a right-click menu item, or nil.
    private func offsetContextTarget(from sender: Any?) -> OffsetContextTarget? {
        (sender as? NSMenuItem)?.representedObject as? OffsetContextTarget
    }

    /// Context menu > Copy: copies the RIGHT-CLICKED pane's selection (§10.2).
    @objc func copyPaneSelection(_ sender: Any?) {
        guard let target = offsetContextTarget(from: sender), target.pane.isOpen else { return }
        SurfaceCommands.copySelection(of: target.pane)
    }

    /// Context menu > Save Selection as…: writes the RIGHT-CLICKED pane's
    /// selected bytes to a file the user names (§10.2). A read of the selection
    /// only — the source file is never written by this command, so it is offered
    /// whether or not the pane is writable, and what is saved is what is shown,
    /// edits and all.
    @objc func savePaneSelectionAs(_ sender: Any?) {
        guard let target = offsetContextTarget(from: sender), target.pane.isOpen else { return }
        guard let doc = target.pane.document, !doc.selection.isEmpty else { return }
        let range = doc.selection.start..<doc.selection.end
        saveRange(range, of: target.pane,
                  suggestedName: exportName(fileName: target.pane.status.fileName, range: range),
                  purpose: L("the selection"))
    }

    /// Context menu > Fill Selection with…: fills the RIGHT-CLICKED pane's
    /// selection (§10.2). The sheet's completion captures that pane directly, so
    /// a selection in a non-active pane is still the one that gets filled.
    @objc func fillPaneSelection(_ sender: Any?) {
        guard let target = offsetContextTarget(from: sender), target.pane.isOpen else { return }
        host?.surface(of: target.pane)?.commands.presentFillSheet(for: target.pane)
    }

    /// Context menu > Delete Bytes…: deletes the RIGHT-CLICKED pane's selection
    /// (§10.2). Only offered when the selection is non-empty, so the single-byte
    /// caret fallback never applies here.
    @objc func deletePaneSelection(_ sender: Any?) {
        guard let target = offsetContextTarget(from: sender), target.pane.isOpen else { return }
        host?.surface(of: target.pane)?.commands.deleteSelectionOrCaret(in: target.pane)
    }

    /// Offset context menu > Copy offset: copies the right-clicked offset to
    /// the clipboard as bare hex digits ("10", not "0x10"). The offset fields
    /// already carry a "0x" prefix with the caret right after it, so pasting a
    /// prefixed value would double it ("0x0x10"); bare digits paste straight
    /// into Go To Position / Select Block / Find (§10.2).
    @objc func copyOffset(_ sender: Any?) {
        guard let target = (sender as? NSMenuItem)?.representedObject as? OffsetContextTarget else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(target.offset.bareHexNumber, forType: .string)
    }

    /// Offset context menu > Select Block from Here at «address»: opens the Select Block
    /// sheet for the pane that was right-clicked — Start pre-filled with the
    /// clicked address, the Length option active, and the cursor in the Length
    /// field (§10.2).
    @objc func selectBlockFromHere(_ sender: Any?) {
        guard let target = (sender as? NSMenuItem)?.representedObject as? OffsetContextTarget,
              target.pane.isOpen else { return }
        let pane = target.pane
        let sheet = SelectBlockSheetController(fileSize: pane.fileSize, presetStart: target.offset) { [weak self] selection in
            self?.host?.recordJump(in: pane)
            pane.setSelection(selection)
            // §10.2: show the block's START mid-pane — in the pane that was
            // right-clicked, not the active one.
            self?.host?.filePaneView(for: pane)?.revealOffsetCentered(selection.start)
        }
        host?.presentAsSheet(sheet)
    }

    /// Offset context menu > Add Bookmark at…: marks the row that was
    /// right-clicked, in the pane that was, and opens the naming popover on it
    /// as ⌘D does.
    @objc func addBookmarkAtOffset(_ sender: Any?) {
        guard let target = offsetContextTarget(from: sender), target.pane.isOpen,
              let marks = target.pane.bookmarks,
              marks.bookmark(atRowContaining: target.offset) == nil else { return }
        host?.dialogs.markAndNameBookmark(in: target.pane, rowContaining: target.offset)
    }

    /// Offset context menu > Delete Bookmark at…: removes the right-clicked
    /// row's mark.
    @objc func deleteBookmarkAtOffset(_ sender: Any?) {
        guard let target = offsetContextTarget(from: sender), target.pane.isOpen else { return }
        _ = target.pane.bookmarks?.remove(rowContaining: target.offset)
    }

    /// Offset context menu > Edit Bookmark…: the edit popover for the
    /// right-clicked row's existing mark.
    @objc func editBookmarkAtOffset(_ sender: Any?) {
        guard let target = offsetContextTarget(from: sender) else { return }
        host?.dialogs.editBookmarkInPane(target.pane, rowContaining: target.offset)
    }

    /// Offset context menu ▸ Split Here at «address»: the Add Cut popover, opened on the
    /// right-clicked byte or address and pre-filled with it (§21.3) — the same
    /// dialog as Edit ▸ Add Cut…, so a cut made from the menu and one made from
    /// the bar are the same act. This is how a cut normally gets made.
    @objc func splitHere(_ sender: Any?) {
        guard let target = offsetContextTarget(from: sender) else { return }
        host?.dialogs.presentCutEditPopover(in: target.pane, prefill: target.offset)
    }

    /// Offset context menu ▸ Revert Segment to «file» (§21.7): the piece the
    /// right-clicked byte sits in goes back to the bytes of the file it came
    /// from.
    @objc func revertSegmentAtOffset(_ sender: Any?) {
        guard let target = (sender as? NSMenuItem)?.representedObject as? OffsetContextTarget,
              let piece = target.pane.segmentStore.segment(containing: target.offset) else { return }
        host?.dialogs.revertPiece(piece, of: target.pane)
    }

    /// Offset context menu ▸ «tool-module» ▸ «command».
    @objc func performToolDumpAction(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? ToolDumpActionTarget else { return }
        target.tools?.perform(target.action)
    }

    // MARK: - Zones

    /// Selects a zone's bytes, and tells the tool-module that published it —
    /// the panel is where the zone means something, and the row it stands for
    /// should come to the front there. A selection is one stretch, so for a
    /// scattered zone it is the stretch the menu was opened on.
    @objc func selectZone(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? ZoneContextTarget else { return }
        target.pane.select(range: target.zone.stretch(containing: target.offset) ?? target.zone.ranges[0])
        host?.tools(reading: target.pane)?.zoneSelected(target.zone.id, in: target.pane)
    }

    /// Takes a zone's bytes out into a panel of their own.
    ///
    /// A zone is a structure somebody found in the file — a volume, a FIT table,
    /// a microcode — and the way to study one is often to look at it as a file
    /// rather than at its offsets inside a bigger one. The panel holds a copy:
    /// it is untitled and unsaved, so editing it cannot reach back into the
    /// dump it was taken from, and Save routes through Save As. What does reach
    /// back is Update in Parent, which is why the panel opens over the parent
    /// rather than beside it (`Design/FRAGMENT_PANELS_PLAN.md`).
    @objc func openZoneInPanel(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? ZoneContextTarget else { return }
        openZone(target.zone, of: target.pane)
    }

    /// Context menu > Save Zone as…: writes a zone a tool-module published to a
    /// file the user names. The same read-only export as Save Selection as…: the
    /// pane's source is never written, and the bytes saved are what is on
    /// screen, edits and all. The name leads with the zone's own name — that is
    /// what the user is looking for — over the offsets. A scattered zone is
    /// saved as its stretches one after another, in the owner's order — for a
    /// file, its content — never as the span with the bytes between them.
    @objc func saveZone(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? ZoneContextTarget, target.pane.isOpen else { return }
        let zone = target.zone
        saveRanges(zone.ranges, of: target.pane,
                   suggestedName: zoneExportName(fileName: target.pane.status.fileName,
                                                 zoneName: zone.name, range: zone.range),
                   purpose: L("the zone"))
    }

    /// The act both zone menus perform — the dump's and the minimap gutter's.
    /// One reading of the bytes, one panel, one set of rules about what the
    /// copy is, wherever the reader asked from.
    private func openZone(_ zone: Zone, of pane: PaneViewModel) {
        guard pane.isOpen, pane.document != nil else { return }
        // A scattered zone opens as its stretches gathered in the owner's
        // order — for a file, its content — and goes back to the same places.
        // It is nothing the UEFI tree lays out, so it goes back as it is.
        if zone.isScattered {
            let name = zone.name.isEmpty
                ? "\(zone.start.bareAddress)-\(zone.range.upperBound.bareAddress)"
                : zone.name
            host?.openPart(named: name, from: pane, source: zone.range, layout: .image,
                     codec: GatherPartCodec(stretches: zone.ranges), tool: nil, selecting: nil, focusing: nil)
            return
        }
        // Linked back to the zone, and told what the bytes are when the file's
        // UEFI tree knows (`Design/UEFI/UPDATE_IN_PARENT.md` §2.1). A zone that
        // is a volume, a file or a section goes back through the rebuild
        // planner (§6); any other, as it is.
        let image = pane.uefiState.tree?.image()
        let layout = image.map { UEFIRootLayout.forFileRange(zone.range, in: $0) } ?? .image
        let codec: any PartCodec = image
            .flatMap { UEFIRebuild.target(forFileRange: zone.range, in: $0) }
            .map { UEFIPartCodec(target: $0) }
            ?? CopyPartCodec()
        // Named as every fragment is: what was opened, not the dump it is in.
        let name = zone.name.isEmpty
            ? "\(zone.range.lowerBound.bareAddress)-\(zone.range.upperBound.bareAddress)"
            : zone.name
        host?.openPart(named: name, from: pane, source: zone.range, layout: layout, codec: codec,
                       tool: nil, selecting: nil, focusing: nil)
    }

    // MARK: - Annotations

    /// The offset menu's *Open Annotation “title”* for every annotation whose
    /// place holds the clicked byte, the innermost — the shortest — first,
    /// under Add Annotation… where that is. Whether there were any.
    // help: menu.offset.open-note
    @discardableResult
    func addNoteMenuItems(to menu: NSMenu, for pane: PaneViewModel, offset: UInt64) -> Bool {
        let here = pane.agentAnnotations
            .filter { $0.range?.contains(offset) == true }
            .sorted { ($0.range?.count ?? 0) < ($1.range?.count ?? 0) }
        guard !here.isEmpty else { return false }
        for annotation in here {
            let item = menu.addItem(withTitle: L("Open Annotation “%1$@”", annotation.title),
                                    action: #selector(openNoteFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NoteMenuTarget(pane: pane, id: annotation.id)
        }
        return true
    }

    /// Offset menu ▸ Open Annotation “title”: the Annotations window, its card
    /// selected — a step its Back returns from to the bytes clicked.
    @objc func openNoteFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? NoteMenuTarget else { return }
        host?.showNotesWindow(leaving: target.pane)
        NotesWindowController.instance.cards.select(target.id)
    }

    /// Offset menu ▸ Add Annotation…: asks for a title and a note and puts them on
    /// the pane's selection.
    // help: menu.offset.note
    @objc func addNoteToSelection(_ sender: NSMenuItem) {
        guard let pane = sender.representedObject as? PaneViewModel else { return }
        let selection = pane.hexSelection()
        guard !selection.isEmpty else { return }
        let range = selection.start..<selection.end
        NoteForm.ask(L("Add Annotation"),
                     L("The annotation is drawn over the selected bytes and listed in the Annotations window."),
                     button: L("Add"), in: host?.view.window) { title, note in
            Task { @MainActor [weak self] in
                guard (try? await AgentAnnotationTools.current?.addNote(title: title, note: note, on: range,
                                                                       of: pane)) != nil else { return }
                Analytics.shared.record(.noteAction(action: .add))
                // The note is seen made: the Annotations window comes up, a
                // step its Back returns from to the bytes it was made on.
                self?.host?.showNotesWindow(leaving: pane)
            }
        }
    }

    // MARK: - Writing bytes out

    /// The tail shared by Save Selection as… and Save Zone as…: reads `range`
    /// out of `pane`'s document and offers the bytes as a file to save. `purpose`
    /// names the range in the error strings ("the selection", "the zone").
    private func saveRange(_ range: Range<UInt64>, of pane: PaneViewModel,
                           suggestedName: String, purpose: String) {
        saveRanges([range], of: pane, suggestedName: suggestedName, purpose: purpose)
    }

    /// `saveRange` for the stretches of a scattered zone: their bytes one after
    /// another, in the order given.
    private func saveRanges(_ ranges: [Range<UInt64>], of pane: PaneViewModel,
                            suggestedName: String, purpose: String) {
        guard let doc = pane.document else { return }
        var bytes: [UInt8] = []
        do {
            for range in ranges {
                bytes += try doc.read(at: range.lowerBound, length: Int(range.count))
            }
        } catch {
            host?.presentFileError(L("Could not read %1$@.", purpose), error, url: doc.url)
            return
        }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        let url: URL?
        if let selectionSavePanel {
            url = selectionSavePanel(panel)
        } else {
            url = panel.runModal() == .OK ? panel.url : nil
        }
        guard let url else { return }
        do {
            try Data(bytes).write(to: url, options: .atomic)
        } catch {
            host?.presentFileError(L("Could not save %1$@.", purpose), error, url: url)
        }
    }

    /// The name the Save panel suggests for a saved selection: the source file's
    /// name with the exported range appended, so a save of even the whole file
    /// cannot silently land on the file that is open.
    private func exportName(fileName: String, range: Range<UInt64>) -> String {
        let stem = (fileName as NSString).deletingPathExtension
        let bounds = "\(range.lowerBound.bareAddress)-\(range.upperBound.bareAddress)"
        return "\(stem)_\(bounds).bin"
    }

    /// The name the Save panel suggests for a saved zone: the source file's name
    /// with the zone's own name appended. A nameless zone falls back to its
    /// range, so the export still cannot silently land on the file that is open.
    private func zoneExportName(fileName: String, zoneName: String,
                                range: Range<UInt64>) -> String {
        guard !zoneName.isEmpty else { return exportName(fileName: fileName, range: range) }
        let stem = (fileName as NSString).deletingPathExtension
        return "\(stem)_\(zoneName).bin"
    }

    // MARK: - The status bar's menus

    /// The status bar's right-click menu on a pane's file size: copying the
    /// half of the size that was clicked on, in that half's own format.
    ///
    /// The bar abbreviates ("2 MB"), which is what a glance wants and not what
    /// a clipboard wants — an offset, a tool panel's address, or a size typed
    /// into another tool has to be exact. So putting the pointer on the size
    /// turns the bar into the Details view's exact form — `0x200000 (2097152
    /// bytes)` — and the two halves of that form are separately copyable: the
    /// hex address as hex, the decimal count as decimal.
    ///
    /// Each item names the form it copies and then the value, "Copy hex size
    /// 200000" and "Copy size 2097152", so what lands on the pasteboard is
    /// readable in the menu that offered it, the way "Copy offset" is (§3.4) —
    /// and the names are there because the two values are the same file size:
    /// one number, two readings of it, and the menu has to say which is which.
    /// The hex one is bare, without the prefix the readout above it wears.
    func makeSizeMenu(size: UInt64, form: StatusLabel.SizeForm) -> NSMenu {
        let menu = NSMenu(title: L("File Size"))
        let named = form == .hex ? L("Copy hex size") : L("Copy size")
        let copy = menu.addItem(withTitle: L("%1$@ %2$@", named, StatusLabel.copyText(size, as: form)),
                                action: #selector(copyStatusValue(_:)),
                                keyEquivalent: "")
        copy.target = self
        copy.representedObject = StatusLabel.copyText(size, as: form)
        return menu
    }

    /// The status bar's right-click menu on the caret's offset: copying the
    /// address as the bar draws it (§3.4).
    ///
    /// The bar pads the address to the width of the file's largest address so
    /// that the offsets in the line read as aligned columns (§21.3), and what
    /// it copies is those digits — the ones the user read — rather than a second
    /// formatting of the same number. The padding is harmless where the value
    /// goes next: an offset field takes `0x` followed by hex, and leading zeros
    /// are hex.
    func makeStatusOffsetMenu(digits: String) -> NSMenu {
        let menu = NSMenu(title: L("Offset"))
        let copy = menu.addItem(withTitle: L("Copy offset %1$@", digits),
                                action: #selector(copyStatusValue(_:)),
                                keyEquivalent: "")
        copy.target = self
        copy.representedObject = digits
        return menu
    }

    /// Status bar menu > Copy …: puts the value the item was titled with on the
    /// clipboard — the value read when the menu was opened, rather than the
    /// pane's read again at click time, which the bar may have changed under the
    /// open menu (§3.4). One action for both of the bar's copyable parts: what
    /// reaches the pasteboard is the item's own payload either way.
    @objc func copyStatusValue(_ sender: Any?) {
        guard let text = (sender as? NSMenuItem)?.representedObject as? String else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - The map's menus

    /// The right-click menu the segment strip offers for a piece: what acts on
    /// the piece under the pointer (§21.3) — the form's row menu with the strip's
    /// own Select. Each item carries the piece it acts on in its
    /// `representedObject`, the way the offset menu carries its target.
    ///
    /// `surface` is the one whose map was clicked — the tab's, or a fragment
    /// panel's — and the piece is looked up in the pane that map shows.
    func makeMinimapSegmentMenu(on surface: DocumentSurface, mapIndex: Int,
                                        pieceIndex: Int, point: NSPoint) -> NSMenu? {
        guard let pane = surface.mappedPane(at: mapIndex), pane.isOpen,
              pieceIndex < pane.segmentStore.segments.count else { return nil }
        // The pane is resolved here, at build time — the action only carries it
        // out. The anchor is the pointer's own spot on the strip: the Edit
        // popover opens where the menu did (§21.4).
        let target = SegmentMenuTarget(
            pane: pane, pieceIndex: pieceIndex,
            anchor: SegmentMenuAnchor(
                view: surface.minimapView,
                rect: NSRect(origin: point, size: NSSize(width: 0.1, height: 0.1))))
        // The piece's label names it in every item, so the menu says what it will
        // act on — "Select Segment S1", not a bare "Select Segment" (§21.3).
        let label = pane.segmentStore.segments[pieceIndex].label
        let menu = NSMenu()

        // Save Segment… writes one piece to a file (§21.5).
        let save = menu.addItem(withTitle: L("Save Segment %1$@…", label),
                                action: #selector(segmentMenuSaveSegment(_:)), keyEquivalent: "")
        save.target = self
        save.representedObject = target

        // Replace Segment from File… reads one piece from a file (§21.6): the
        // donor-region swap, the inverse of Save Segment.
        let replace = menu.addItem(withTitle: L("Replace Segment %1$@ from File…", label),
                                   action: #selector(segmentMenuReplaceSegment(_:)), keyEquivalent: "")
        replace.target = self
        replace.representedObject = target

        // Revert Segment to «file» (§21.7): only for a piece that came from a
        // file — most do not, and an item that is always there and almost
        // always disabled says nothing. It names the file, because that is the
        // whole of what it will do.
        let piece = pane.segmentStore.segments[pieceIndex]
        if let source = pane.segmentSource(of: piece) {
            let revert = menu.addItem(withTitle: L("Revert Segment %1$@ to “%2$@”", label, source.name),
                                      action: #selector(segmentMenuRevertSegment(_:)), keyEquivalent: "")
            revert.target = self
            revert.representedObject = target
            revert.isEnabled = pane.canRevertSegment(piece)
        }

        menu.addItem(.separator())

        // Select Segment: the whole piece is selected — its full range, not a
        // caret at its start (§21.3).
        let select = menu.addItem(withTitle: L("Select Segment %1$@", label),
                                  action: #selector(segmentMenuSelectSegment(_:)), keyEquivalent: "")
        select.target = self
        select.representedObject = target

        // Edit Segment: the popover that edits this piece — its offset and its
        // name — anchored where the menu opened, not the form with the table of
        // all segments (§21.4).
        let edit = menu.addItem(withTitle: L("Edit Segment %1$@", label),
                                action: #selector(segmentMenuEditSegment(_:)), keyEquivalent: "")
        edit.target = self
        edit.representedObject = target

        // Merge: the piece's bytes merge into a neighbour that keeps its name
        // (§21.3) — the same act as the form's row menu. The title names both
        // the piece and the neighbour it merges into, so the menu says what it
        // will do without a second look.
        let remove = menu.addItem(withTitle: Segment.mergeTitle(for: pieceIndex),
                                  action: #selector(segmentMenuRemoveSegment(_:)), keyEquivalent: "")
        remove.target = self
        remove.representedObject = target
        return menu
    }

    /// The right-click menu the zone gutter offers for a bracket: what acts on
    /// the zone under the pointer (§19.4.5).
    ///
    /// The same two things the dump's own zone menu offers, because the reader
    /// asking from the gutter is asking about the same zone: select it, or take
    /// it out into a tab of its own. What is left of `Design/ZONES_IDEA.md` —
    /// replacing a zone from a file, and the rest — belongs to the tool-module
    /// that knows what the zone *is*, and wants a tool-module with something to
    /// say first (`Zone.kind`).
    func makeMinimapZoneMenu(on surface: DocumentSurface, mapIndex: Int,
                                     zoneID: Zone.ID) -> NSMenu? {
        guard let pane = surface.mappedPane(at: mapIndex), pane.isOpen,
              let zone = pane.zones.zones.first(where: { $0.id == zoneID }) else { return nil }
        let menu = NSMenu()
        // The zone's name is in each title, so the menu says what it will act on
        // — the same rule the strip's items follow with their labels (§21.3). An
        // unnamed zone is named by where it starts, which is all there is.
        let named = zone.name.isEmpty
            ? L("at %1$@", zone.start.bareAddress)
            : "“\(zone.name)”"

        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = ZoneMenuTarget(pane: pane, zoneID: zoneID)
            return item
        }
        _ = item(L("Select Zone %1$@", named), #selector(minimapMenuSelectZone(_:)))
        _ = item(L("Open Zone %1$@", named), #selector(minimapMenuOpenZone(_:)))
        return menu
    }

    /// Open Zone from the gutter's menu: the same act the dump's own menu
    /// performs, on the zone looked up again — a tool-module may have
    /// republished between the menu opening and the item being picked.
    @objc private func minimapMenuOpenZone(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? ZoneMenuTarget,
              let pane = target.pane, pane.isOpen,
              let zone = pane.zones.zones.first(where: { $0.id == target.zoneID })
        else { return }
        openZone(zone, of: pane)
    }

    /// Select from the gutter's menu: the zone's whole range is selected and the
    /// tool-module that published it is told, which is the same pair of acts the
    /// dump's own zone menu performs (`selectZone`) — the bytes are the pane's
    /// to select, and what the zone *stands for* only the tool-module knows.
    /// A scattered zone's first stretch: a selection is one stretch.
    @objc private func minimapMenuSelectZone(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? ZoneMenuTarget,
              let pane = target.pane, pane.isOpen,
              let zone = pane.zones.zones.first(where: { $0.id == target.zoneID }) else { return }
        host?.recordJump(in: pane)
        pane.select(range: zone.ranges[0])
        host?.filePaneView(for: pane)?.revealOffsetCentered(zone.start)
        host?.tools(reading: pane)?.zoneSelected(zone.id, in: pane)
    }

    /// Save Segment… from the strip's or the dump's own menu: the piece the item
    /// carries, written to a file (§21.5) — the same act as the form's row menu.
    @objc private func segmentMenuSaveSegment(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? SegmentMenuTarget,
              target.pane.isOpen,
              target.pieceIndex < target.pane.segmentStore.segments.count else { return }
        // The Bool says whether the write actually started — the Segments form
        // reads it to decide whether to close itself (§21.5). A context menu has
        // nothing to close, so it is deliberately dropped.
        _ = host?.dialogs.savePiece(target.pane.segmentStore.segments[target.pieceIndex], of: target.pane)
    }

    /// Revert Segment to «file» from the strip's or the dump's own menu (§21.7):
    /// the piece the item carries goes back to the bytes of the file it came
    /// from — present only where that piece has a source.
    @objc private func segmentMenuRevertSegment(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? SegmentMenuTarget,
              target.pane.isOpen,
              target.pieceIndex < target.pane.segmentStore.segments.count else { return }
        host?.dialogs.revertPiece(target.pane.segmentStore.segments[target.pieceIndex], of: target.pane)
    }

    /// Replace Segment from File… from the strip's or the dump's own menu
    /// (§21.6): the piece the item carries, its bytes replaced from a file — the
    /// same act as the form's row menu.
    @objc private func segmentMenuReplaceSegment(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? SegmentMenuTarget,
              target.pane.isOpen,
              target.pieceIndex < target.pane.segmentStore.segments.count else { return }
        // Dropped for the same reason as in `segmentMenuSaveSegment`.
        _ = host?.dialogs.replacePiece(target.pane.segmentStore.segments[target.pieceIndex], of: target.pane)
    }

    /// Select Segment from the strip's menu: the whole piece is selected — its
    /// full range, not a caret at its start (§21.3). The reveal puts the
    /// selection's start in view so the selection is seen to begin.
    @objc private func segmentMenuSelectSegment(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? SegmentMenuTarget,
              target.pane.isOpen,
              target.pieceIndex < target.pane.segmentStore.segments.count else { return }
        let pane = target.pane
        let piece = pane.segmentStore.segments[target.pieceIndex]
        host?.recordJump(in: pane)
        pane.select(range: piece.range)
        host?.filePaneView(for: pane)?.revealOffsetCentered(piece.range.lowerBound)
    }

    /// Edit… from the strip's or the dump's own menu: the popover that edits
    /// this piece — its offset (movable within the interval the cut bounds,
    /// locked to 0 for S0) and its name — anchored where the menu was opened
    /// (§21.4). Not the form with the table of all segments.
    @objc private func segmentMenuEditSegment(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? SegmentMenuTarget,
              target.pane.isOpen,
              target.pieceIndex < target.pane.segmentStore.segments.count else { return }
        let index = target.pieceIndex
        let pane = target.pane
        let segment = pane.segmentStore.segments[index]
        let store = pane.segmentStore
        let validate: (UInt64) -> Bool
        if index == 0 {
            // S0 has no cut to move: the offset is the file start, locked to 0,
            // so the editor renames the piece and nothing else.
            validate = { $0 == 0 }
        } else {
            // The cut at the piece's start bounds (the previous cut, the next cut
            // or the file's end); moving inside it keeps the partition whole
            // (§21.2). The current offset is legal, so the field opens not red.
            let lower = store.segments[index - 1].range.lowerBound
            let upper = index + 1 < store.segments.count
                ? store.segments[index + 1].range.lowerBound
                : store.contentSize
            validate = { offset in offset > lower && offset < upper }
        }
        let from = segment.range.lowerBound
        // The piece's label and range, above the two fields — "S1: 0001000-0600000"
        // — so the popover says what it is for before the offset is read (§21.4).
        let header = "\(segment.label): \(segment.range.lowerBound.bareAddress)-\(segment.range.lastByte.bareAddress)"
        let controller = CutEditPopoverController(
            prefillOffset: from, validate: validate,
            // The piece's current name, so editing a named piece opens with the
            // name to be changed rather than blank (§21.4).
            prefillDescription: segment.name,
            header: header,
            onCommit: { [weak pane] offset, name in
                guard let pane else { return }
                // Moving the cut and renaming the piece are one act: the piece
                // that opened at `from` is the one the description names, and its
                // name travels with the boundary (§21.2).
                if offset != from {
                    pane.segmentStore.moveCut(from: from, to: offset)
                }
                pane.segmentStore.rename(index, to: name)
            },
            onCancel: nil
        )
        // The popover opens where the menu was opened — the pointer's own spot
        // on the strip, or the right-clicked byte's cell in the dump (§21.4).
        // The anchor was captured when the menu was built and stored in the
        // target, so it is still here when the action fires.
        controller.show(relativeTo: target.anchor.rect, of: target.anchor.view)
    }

    /// Merge from the strip's menu: the piece's bytes merge into a neighbour
    /// that keeps its name (§21.3) — the same act as the form's row menu, on
    /// the piece under the pointer.
    @objc private func segmentMenuRemoveSegment(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? SegmentMenuTarget,
              target.pane.isOpen,
              target.pieceIndex < target.pane.segmentStore.segments.count else { return }
        target.pane.segmentStore.removePiece(at: target.pieceIndex)
    }

    // MARK: - Validation

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copyPaneSelection(_:)),
             #selector(savePaneSelectionAs(_:)),
             #selector(fillPaneSelection(_:)),
             #selector(deletePaneSelection(_:)):
            // Right-click selection actions act on the pane they were built for.
            return (menuItem.representedObject as? OffsetContextTarget)?.pane.isOpen ?? false
        case #selector(revertSegmentAtOffset(_:)):
            // The item is built only where the piece has a source (§21.7); it
            // is dimmed when that file can no longer be read.
            guard let target = menuItem.representedObject as? OffsetContextTarget,
                  target.pane.isOpen,
                  let piece = target.pane.segmentStore.segment(containing: target.offset)
            else { return false }
            return target.pane.canRevertSegment(piece)
        case #selector(segmentMenuRevertSegment(_:)):
            // The item is built only where the piece has a source (§21.7); it
            // is dimmed when that file can no longer be read.
            guard let target = menuItem.representedObject as? SegmentMenuTarget,
                  target.pane.isOpen,
                  target.pieceIndex < target.pane.segmentStore.segments.count
            else { return false }
            return target.pane.canRevertSegment(target.pane.segmentStore.segments[target.pieceIndex])
        case #selector(splitHere(_:)):
            // Split Here at «address» opens the Add Cut popover pre-filled with the
            // right-clicked offset; the popover validates the offset as it is
            // typed, so a file is all the menu item needs (§21.3).
            guard let target = menuItem.representedObject as? OffsetContextTarget,
                  target.pane.isOpen else { return false }
            return target.pane.fileSize > 0
        case #selector(segmentMenuSaveSegment(_:)),
             #selector(segmentMenuReplaceSegment(_:)),
             #selector(segmentMenuEditSegment(_:)),
             #selector(segmentMenuSelectSegment(_:)),
             #selector(segmentMenuRemoveSegment(_:)):
            // The item carries the piece it acts on; the piece's pane must still
            // be open and the piece still exist — a merge made from under the
            // menu would renumber it (§21.3).
            guard let target = menuItem.representedObject as? SegmentMenuTarget else { return false }
            return target.pane.isOpen && target.pieceIndex < target.pane.segmentStore.segments.count
        case #selector(performToolDumpAction(_:)):
            return (menuItem.representedObject as? ToolDumpActionTarget)?.action.isEnabled ?? false
        case #selector(appendFileInPane(_:)),
             #selector(insertFileAtStartInPane(_:)):
            // Context-menu items act on the pane they were built for.
            return pane(from: menuItem)?.isOpen ?? false
        case #selector(renamePaneDocument(_:)):
            // A saved document's name belongs to its file; only the label of an
            // unsaved one is the app's to change (§23).
            return pane(from: menuItem)?.canRename ?? false
        case #selector(openPaneInNewTab(_:)):
            return pane(from: menuItem).map { host?.canMoveToNewTab($0) == true } ?? false
        case #selector(savePaneDocument(_:)),
             #selector(savePaneDocumentAs(_:)):
            // Context-menu items act on the pane they were built for.
            return pane(from: menuItem)?.isOpen ?? false
        case #selector(revertPaneDocument(_:)):
            return SurfaceCommands.validateRevert(menuItem, for: pane(from: menuItem))
        case #selector(showPaneInFinder(_:)):
            // A file must be on disk to reveal it in the Finder — an empty pane
            // has nothing, and an untitled document has no URL.
            guard let pane = pane(from: menuItem) else { return false }
            return pane.isOpen && !pane.isUntitled
        case #selector(copyPaneFileName(_:)),
             #selector(copyPaneFullPath(_:)):
            // A file must be on disk to have a name or a path to copy — an
            // empty pane has nothing, and an untitled document has no file.
            // The same rule as Show in Finder, for the same reason.
            guard let pane = pane(from: menuItem) else { return false }
            return pane.isOpen && !pane.isUntitled
        case #selector(updatePaneInParent(_:)):
            return SurfaceCommands.validateUpdateInParent(menuItem, for: pane(from: menuItem))
        default:
            return true
        }
    }
}

/// What a zone menu item carries: the pane it was opened in, and the zone.
private final class ZoneContextTarget: NSObject {
    let pane: PaneViewModel
    let zone: Zone
    /// The byte the menu was opened on — which stretch of a scattered zone.
    let offset: UInt64

    init(pane: PaneViewModel, zone: Zone, offset: UInt64) {
        self.pane = pane
        self.zone = zone
        self.offset = offset
    }
}

/// Boxes the pane and clicked offset carried by a "Select Block from Here at «address»"
/// menu item — `NSMenuItem.representedObject` can't hold a tuple (§10.2).
final class OffsetContextTarget: NSObject {
    let pane: PaneViewModel
    let offset: UInt64

    init(pane: PaneViewModel, offset: UInt64) {
        self.pane = pane
        self.offset = offset
    }
}

/// What a tool-module's command in the offset menu carries: the command, and
/// the panel that offered it — weakly, since a menu can outlive the session.
private final class ToolDumpActionTarget: NSObject {
    weak var tools: ToolController?
    let action: ToolDumpAction

    init(tools: ToolController, action: ToolDumpAction) {
        self.tools = tools
        self.action = action
    }
}

/// What an Open Annotation item carries: the pane clicked, and the note.
final class NoteMenuTarget: NSObject {
    let pane: PaneViewModel
    let id: String

    init(pane: PaneViewModel, id: String) {
        self.pane = pane
        self.id = id
    }
}
