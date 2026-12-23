import AppKit
import ByteRipperCore
import Localization

/// What a pane opens to ask or to show about its bookmarks and segments: the
/// edit popovers, the Go To form, the Segments form, and the writing, replacing
/// and reverting of a segment (§10, §20, §21).
///
/// One per tab, whichever kind of tab it is: it is told the pane each time, and
/// keeps only what is open now.
@MainActor final class PaneDialogs {
    private weak var host: (any SurfaceHost)?

    init(host: any SurfaceHost) {
        self.host = host
    }

    // MARK: - What a test answers in the person's place

    /// Where the Save All directory panel goes, so a test can drive it instead:
    /// a modal panel has no one to click it under XCTest. Called with the panel
    /// (already configured for directory mode); returns the chosen directory or
    /// nil when the user cancelled.
    var segmentDirectoryPanel: ((NSOpenPanel) -> URL?)?

    /// Where the Save Segment panel goes; the same shape, for one file.
    var segmentSavePanel: ((NSSavePanel) -> URL?)?

    /// Where the Replace Segment from File… open panel goes; the same shape as
    /// the save panel, for one file (§21.6).
    var segmentOpenPanel: ((NSOpenPanel) -> URL?)?

    /// Where the Save All confirmation goes: the test captures the alert (its
    /// preview names every part, and it names every file that would be replaced)
    /// and decides. Returns the alert's response.
    var segmentWriteConfirm: ((NSAlert) -> NSApplication.ModalResponse)?

    /// The in-flight segment write (Save All / Save Segment, §21.5), surfaced in
    /// its pane's status bar while it runs, like a search (§14.4).
    private var segmentWriteTask: Task<Void, Never>?

    private var segmentWriteOperation: BackgroundOperation?

    /// How the write runs. In production it is a background Task with a
    /// `BackgroundOperation` (status-bar progress and cancel, §14.4); a test
    /// replaces it with an inline run so it can assert on the written bytes
    /// without waiting on a task.
    var segmentWriteRunner: (([SegmentWriter.Part], any ByteStorage, URL) -> Void)?

    // MARK: - Bookmarks (§20)

    /// Edit > Add Bookmark / Delete Bookmark (⌘D): toggles the mark
    /// on `pane`'s row containing `offset` (§20.3). A bookmark marks a row, not a
    /// byte — the offset is rounded down to its row — and the list is shared by
    /// both panes, so the same row is marked in both panes of a comparison.
    ///
    /// Marking a row opens the naming popover on the new mark: Return saves it
    /// (unnamed if nothing was typed), Esc removes it again. That is what makes
    /// **⌘D, Return** the whole gesture for "mark this row" and ⌘D, a name,
    /// Return the one for "mark it and call it this". A row that is already
    /// marked is unmarked on the spot, with no popover to dismiss.
    func toggleBookmarkInPane(_ pane: PaneViewModel, rowContaining offset: UInt64) {
        guard pane.isOpen, let marks = pane.bookmarks else { return }
        if marks.remove(rowContaining: offset) { return }
        markAndNameBookmark(in: pane, rowContaining: offset)
    }

    /// Marks the row containing `offset` and opens the naming popover on the new
    /// mark. The mark is made first, so it is visible while its name is typed —
    /// and `existingName: nil` is what tells the popover it is naming a mark that
    /// was just made, so its Esc removes it rather than keeping a name (§20.3).
    ///
    /// The caret and the viewport are not moved here: the popover is about to
    /// take the focus, so a caret move now would be hidden behind it and lost.
    /// They land on the new mark only once the naming is committed — see
    /// `onCommit` below, which acts on the row the popover settled on.
    func markAndNameBookmark(in pane: PaneViewModel, rowContaining offset: UInt64) {
        guard let marks = pane.bookmarks else { return }
        let row = BookmarkStore.row(containing: offset)
        marks.add(rowContaining: row)
        presentBookmarkEditPopover(
            in: pane, row: row, existingName: nil,
            onCommit: { [weak self] target, name in
                marks.edit(rowContaining: row, to: target, name: name)
                self?.revealBookmark(at: target, in: pane)
            },
            onCancel: { marks.remove(rowContaining: row) }
        )
    }

    /// Lands the caret on a just-created bookmark and reveals it — centred when
    /// it fell off-screen, left in place when it is already on the user's eye
    /// (`moveCaret`'s centred reveal). Done on the commit, once the naming
    /// popover has released the focus: a bookmark is made on a row, and that row
    /// is where the user's eye should land now that the act is done.
    func revealBookmark(at row: UInt64, in pane: PaneViewModel) {
        pane.moveCaret(to: row)
    }

    /// A double click on an address opens the edit popover on that row: it marks
    /// the row first when it carries no mark, so the gesture is ⌘D's with the
    /// mouse, and it edits the mark that is there otherwise — a double click on
    /// a mark is how a mark is opened everywhere else in the app (§20.5's list
    /// does the same on a name).
    ///
    /// What it never does is unmark: the pointer covers the mark it is aimed at,
    /// so a toggle here would silently take an existing bookmark away on a click
    /// landing a row off.
    func handleOffsetDoubleClick(in pane: PaneViewModel, rowContaining offset: UInt64) {
        guard pane.isOpen, let marks = pane.bookmarks else { return }
        if marks.bookmark(atRowContaining: offset) != nil {
            editBookmarkInPane(pane, rowContaining: offset)
        } else {
            markAndNameBookmark(in: pane, rowContaining: offset)
        }
    }

    /// Edits the mark on `pane`'s row containing `offset` — its address and its
    /// name — in the same popover (§20.3). Only for a row that carries one: Esc
    /// leaves the bookmark exactly as it was.
    func editBookmarkInPane(_ pane: PaneViewModel, rowContaining offset: UInt64) {
        guard pane.isOpen, let marks = pane.bookmarks,
              let existing = marks.bookmark(atRowContaining: offset) else { return }
        presentBookmarkEditPopover(
            in: pane, row: existing.row, existingName: existing.name,
            // The name, and the address when it changed. A moved bookmark is the
            // same bookmark — it leaves the old row and arrives on the new one
            // named, rather than being removed and re-made, so nothing in
            // between sees a bookmark without its name (§20.3).
            onCommit: { target, name in
                marks.edit(rowContaining: existing.row, to: target, name: name)
            },
            onCancel: {},
            // Removing is offered only here, on a bookmark that already exists:
            // a mark still being named is taken away by its Esc (§20.3).
            onDelete: { marks.remove(rowContaining: existing.row) }
        )
    }

    /// A request to edit a bookmark: which row, in which pane, the name it
    /// starts with (nil when the mark was just created, which is what makes Esc
    /// remove it), and what the two keys do. `commit` takes the row the popover
    /// was edited to, which is not always the row it opened on (§20.3).
    struct BookmarkEditRequest {
        let pane: PaneViewModel
        let row: UInt64
        let existingName: String?
        let commit: (UInt64, String) -> Void
        let cancel: () -> Void
        /// Removes the bookmark — nil for a mark that was just made, whose Esc
        /// already does that (§20.3).
        let delete: (() -> Void)?
    }

    /// Where an edit request goes, returning how to dismiss what it presented.
    /// Nil means the real popover on the pane's mark; a test replaces it to
    /// capture the request instead, because a popover anchored in a window that
    /// is never on screen closes the instant it opens — the commands' own
    /// behaviour is what those tests are about.
    var bookmarkEditPresenter: ((BookmarkEditRequest) -> () -> Void)?

    /// The editing session on screen: the pane it is in, the row of that pane
    /// it is about, and how to close it without saving. Held because it must not
    /// outlive its mark (§20.3). The pane comes with the row because a row is
    /// only an address in some pane's offsets — a panel's are the part's
    /// (§20.7).
    var openEditing: (pane: PaneViewModel, row: UInt64, dismiss: () -> Void)?

    /// The row an edit popover is open for, in its own pane's offsets, if any.
    var editingRow: UInt64? { openEditing?.row }

    /// Presents the edit popover on `pane`'s mark (§20.3), replacing any session
    /// already on screen — ⌘D on another row while one is open would otherwise
    /// leave two panels up, one of them about a row the user has moved on from.
    func presentBookmarkEditPopover(
        in pane: PaneViewModel, row: UInt64, existingName: String?,
        onCommit: @escaping (UInt64, String) -> Void, onCancel: @escaping () -> Void,
        onDelete: (() -> Void)? = nil
    ) {
        openEditing?.dismiss()
        openEditing = nil
        let request = BookmarkEditRequest(
            pane: pane, row: row, existingName: existingName,
            commit: { [weak self] target, name in
                self?.openEditing = nil
                onCommit(target, name)
            },
            cancel: { [weak self] in
                self?.openEditing = nil
                onCancel()
            },
            delete: onDelete.map { delete in
                { [weak self] in
                    self?.openEditing = nil
                    delete()
                }
            }
        )
        if let bookmarkEditPresenter {
            openEditing = (pane, row, bookmarkEditPresenter(request))
            return
        }
        guard let paneView = host?.filePaneView(for: pane), let marks = pane.bookmarks else { return }
        let controller = paneView.presentBookmarkEditPopover(
            rowContaining: row, existingName: existingName,
            // One row holds one bookmark (§20.1), so an address already marked is
            // not an address this bookmark can be given. Asked in this pane's
            // offsets, which in a panel are the part's (§20.7).
            rowIsFree: { marks.bookmark(atRowContaining: $0) == nil },
            onCommit: request.commit, onCancel: request.cancel, onDelete: request.delete
        )
        openEditing = (pane, row, { controller.abandon() })
    }

    /// Closes the edit popover when the mark it is editing disappears. Every
    /// removal arrives here through the window's bookmark signal — ⌘D (whose key
    /// equivalent reaches the menu through an open popover), the context menu,
    /// and the form's list — so no removal path has to remember to do this
    /// (§20.3).
    /// `storeRow` is the row in the list's own offsets, which is what the
    /// window's signal carries; the popover's row is its pane's, so the two are
    /// compared in the pane's space (§20.7).
    func dismissEditPopoverIfItsMarkIsGone(storeRow: UInt64) {
        guard let openEditing, let marks = openEditing.pane.bookmarks,
              marks.localRow(forStoreRow: storeRow) == openEditing.row,
              marks.bookmark(atRowContaining: openEditing.row) == nil else { return }
        self.openEditing = nil
        openEditing.dismiss()
    }

    // MARK: - Segments (§21)

    /// The cut edit request: the pane, the offset the field starts at, where the
    /// popover anchors, and what committing means.
    struct CutEditRequest {
        let pane: PaneViewModel
        let prefillOffset: UInt64
        let anchoredToOffset: Bool
        let commit: (UInt64, String) -> Void
    }

    /// Where a cut edit request goes. Nil means the real popover on the caret's
    /// cell; a test replaces it to capture the request instead, because a
    /// popover anchored in a window that is never on screen closes the instant
    /// it opens — the commands' own behaviour is what those tests are about.
    var cutEditPresenter: ((CutEditRequest) -> Void)?

    /// Presents the cut popover for `pane` (§21.3). The offset starts at
    /// `prefill` (the caret's, or the right-clicked byte's) and is validated as
    /// it is typed; committing makes the cut and names the piece that starts
    /// there. With `anchoredToOffset` the popover hangs off that byte; without
    /// it (Add Cut…) it is centred in the pane's visible area.
    ///
    /// `landsCaretOnTheCut` puts the caret on the new cut and centres it, the
    /// way Go To does for an address typed into a field. Add Cut… asks for an
    /// offset as a number, so the byte it names is usually nowhere near the
    /// screen, and leaving the view where it was would hide the cut at the
    /// moment of making it. Split Here does not ask for this: its byte is the
    /// one under the pointer, already in view.
    func presentCutEditPopover(in pane: PaneViewModel, prefill: UInt64,
                                       anchoredToOffset: Bool = true,
                                       landsCaretOnTheCut: Bool = false) {
        let request = CutEditRequest(
            pane: pane, prefillOffset: prefill, anchoredToOffset: anchoredToOffset,
            commit: { [weak self] offset, name in
                guard pane.segmentStore.addCut(at: offset) else { return }
                // The cut splits the piece at `offset`; the new piece is the one
                // that *starts* there, so it is the one the description names.
                if let piece = pane.segmentStore.segment(containing: offset) {
                    pane.segmentStore.rename(piece.index, to: name)
                }
                guard landsCaretOnTheCut else { return }
                pane.moveCaret(to: offset)
                self?.host?.filePaneView(for: pane)?.revealOffsetCentered(offset)
            }
        )
        if let cutEditPresenter {
            cutEditPresenter(request)
            return
        }
        guard let paneView = host?.filePaneView(for: pane) else { return }
        paneView.presentCutEditPopover(
            prefillOffset: prefill, fileSize: pane.fileSize,
            isAlreadyACut: { pane.segmentStore.cuts.contains($0) },
            onCommit: request.commit, anchoredToOffset: anchoredToOffset
        )
    }

    // MARK: - Dialogs (§10)

    /// Where the form goes, so a test can drive it instead: it is presented in a
    /// modal window, and a modal window has no one to dismiss it under XCTest.
    var goToFormPresenter: ((GoToBookmarksController) -> Void)?

    /// The form on screen, so a bookmark changed under it (from its own list, or
    /// from anywhere the store is touched) refreshes what it shows (§20.2).
    weak var openGoToForm: GoToBookmarksController?

    func presentGoToForm(for pane: PaneViewModel, focus: GoToBookmarksController.Focus) {
        guard pane.isOpen else { return }
        let form = GoToBookmarksController(
            // The list at the ACTIVE pane's offsets: opened over a fragment
            // panel the form lists the part's addresses, and going to one goes
            // to it in the part (§20.7). Opened over a panel that has no list —
            // a decompressed body — it opens with the list closed and says why.
            bookmarks: pane.bookmarks, focus: focus,
            unavailable: bookmarksUnavailableMessage(for: pane),
            rowBytes: { [weak self] row in self?.bookmarkRowBytes(row, of: pane) },
            onGo: { [weak self] offset in self?.host?.goTo(offset: offset, in: pane) }
        )
        openGoToForm = form
        if let goToFormPresenter {
            goToFormPresenter(form)
            return
        }
        // A window, not a sheet: it holds a list the user manages, and it is
        // centred over the window it navigates.
        host?.presentAsModalWindow(form)
    }

    /// Why the form's bookmark list is closed in `pane`, or nil when it is open
    /// (§20.7).
    ///
    /// Only a decompressed body reaches this with a reason: its bytes are what
    /// a compressed section unpacks to, so no offset in them is an offset in the
    /// file the marks are about. Saying so is the point — an empty list would
    /// read as "you have not made any", which is a different thing entirely.
    func bookmarksUnavailableMessage(for pane: PaneViewModel) -> String? {
        guard pane.bookmarks == nil else { return nil }
        guard let origin = pane.origin else { return L("Bookmarks are not available here.") }
        return L("Bookmarks are not available here: these bytes were decompressed from “%1$@”, so no offset in them is an offset in %2$@.",
                 origin.partName, origin.parentName)
    }

    /// Where the form goes, so a test can drive it instead: it is presented in
    /// a modal window, and a modal window has no one to dismiss it under XCTest.
    var segmentsFormPresenter: ((SegmentsFormController) -> Void)?

    /// The form on screen, so a cut made under it (from the dump's context
    /// menu, or from the form's own +/−) refreshes what it shows (§21.4).
    weak var openSegmentsForm: SegmentsFormController?

    func presentSegmentsForm(pane: PaneViewModel, selecting pieceIndex: Int? = nil) {
        guard pane.isOpen else { return }
        let form = SegmentsFormController(
            pane: pane,
            // The app's own jump (§10.1): both panes in comparison mode, the
            // row revealed, the hex view focused — the same act as the Go To
            // form's Return.
            onGo: { [weak self] offset in self?.host?.goTo(offset: offset, in: pane) }
        )
        // The save actions live here, not in the form (§21.5): the form is
        // modal and has no status bar of its own, so the panels, the overwrite
        // confirmation and the write's progress all run from the window.
        form.saveAll = { [weak self] in self?.saveAllPieces(of: pane) ?? false }
        form.savePiece = { [weak self] piece in self?.savePiece(piece, of: pane) ?? false }
        form.replacePiece = { [weak self] piece in self?.replacePiece(piece, of: pane) ?? false }
        form.revertPiece = { [weak self] piece in self?.revertPiece(piece, of: pane) ?? false }
        // The pane's `onSegmentsChanged` is set once per mode apply (§19.4.4):
        // it reloads this form when it is open and syncs the minimap's strip
        // whether or not it is, so a cut made here repaints the legend too.
        openSegmentsForm = form
        if let segmentsFormPresenter {
            segmentsFormPresenter(form)
        } else {
            // A window, not a sheet: it holds a list the user manages, and it is
            // centred over the window it edits.
            host?.presentAsModalWindow(form)
        }
        // The strip's Edit… opens the form on the piece under the pointer.
        if let pieceIndex {
            form.selectSegment(atIndex: pieceIndex)
        }
    }

    // MARK: - Writing pieces out (§21.5)

    /// Save All as Separate Files…: writes the whole partition out as its pieces.
    /// The directory is chosen in directory mode (a save panel names one file
    /// and this writes N), the base
    /// name comes from the document, and one confirmation previews what will be
    /// written and names every file that would be replaced, before anything is
    /// written. Returns whether the write actually started — the form closes on
    /// true and stays open when the user cancelled a panel.
    func saveAllPieces(of pane: PaneViewModel) -> Bool {
        // Held for the whole call: a modal panel serves the main queue, and a tab
        // gone meanwhile would refuse every answer.
        guard let host, pane.isOpen, let storage = pane.byteStorage else { return false }
        let segments = pane.segmentStore.segments
        guard !segments.isEmpty else { return false }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = L("Choose")
        panel.message = L("Choose the folder the segments will be written to.")
        // One file per piece, named for the document: `bios_S0.bin`, `bios_S1.bin`, …
        // The name the header shows, not the document's URL: an unsaved document
        // has no URL worth reading (it points at a temporary file called
        // "Untitled"), and its name is the label — which the user can set, and
        // for this above all, since a directory is the only other thing this
        // command asks for (§23).
        let baseName = pane.status.fileName
        let parts = segments.map {
            SegmentWriter.Part(range: $0.range, name: "\(baseName)_\($0.label).bin")
        }

        // A folder in which one of those names is a segment's source sends the
        // panel back up (§21.7). The folder is the only thing this command asks
        // for, so it is the only thing there is to change — and the write is all
        // or nothing (§21.5), so one name landing on a source stops the set.
        while true {
            let directory: URL?
            if let segmentDirectoryPanel {
                directory = segmentDirectoryPanel(panel)
            } else {
                directory = panel.runModal() == .OK ? panel.url : nil
            }
            guard let directory else { return false }
            let targets = parts.map { directory.appendingPathComponent($0.name) }
            guard host.writeAvoidsSources(targets, of: pane) else { continue }

            guard confirmSegmentWrite(parts: parts, in: directory) else { return false }
            runSegmentWrite(parts: parts, of: pane, from: storage, to: directory)
            return true
        }
    }

    /// Save Segment…: writes the one piece under the click to a file — the
    /// ordinary save panel, one file. The panel's own replace confirmation covers
    /// the overwrite, so there is no separate one here. Returns whether the write
    /// actually started.
    func savePiece(_ piece: Segment, of pane: PaneViewModel) -> Bool {
        // Held for the whole call: a modal panel serves the main queue, and a tab
        // gone meanwhile would refuse every answer.
        guard let host, pane.isOpen, let storage = pane.byteStorage else { return false }
        // The header's name, for the reason `saveAllPieces` gives.
        let baseName = pane.status.fileName

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(baseName)_\(piece.label).bin"
        panel.allowedContentTypes = []
        panel.canCreateDirectories = true
        // A name that would replace a segment's source sends the panel back up,
        // the way Save As does (§21.7) — the useful answer is another name, and
        // asking for it is the whole of the remedy. The `segmentSavePanel` seam
        // is asked again each time round, so a test that drives it answers the
        // second question as a user would.
        while true {
            let url: URL?
            if let segmentSavePanel {
                url = segmentSavePanel(panel)
            } else {
                url = panel.runModal() == .OK ? panel.url : nil
            }
            guard let url else { return false }
            guard host.writeAvoidsSources([url], of: pane) else { continue }

            let part = SegmentWriter.Part(range: piece.range, name: url.lastPathComponent)
            runSegmentWrite(parts: [part], of: pane, from: storage, to: url.deletingLastPathComponent())
            return true
        }
    }

    /// Replace Segment from File…: reads the one piece under the click from a
    /// file (§21.6) — the ordinary open panel, one file, replacing the piece's
    /// bytes. The file must match the piece's length; a mismatch is refused with
    /// both sizes named, because making it an insert-and-shift is a decision, not
    /// a default. Returns whether the swap actually started.
    func replacePiece(_ piece: Segment, of pane: PaneViewModel) -> Bool {
        guard pane.isOpen else { return false }

        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("Replace")
        panel.message = L("Choose the file whose bytes replace %1$@.", piece.label)
        let url: URL?
        if let segmentOpenPanel {
            url = segmentOpenPanel(panel)
        } else {
            url = panel.runModal() == .OK ? panel.url : nil
        }
        guard let url else { return false }

        do {
            try pane.replaceSegment(piece, withContentsOf: url)
            return true
        } catch let error as SegmentReplaceError {
            switch error {
            case .lengthMismatch(let pieceLength, let donorLength):
                // A mismatch is a question, not a refusal (§21.6): the file can
                // take the piece's place at its own length, and the pieces after
                // it move by the difference. Only the user can say whether that
                // is what they meant, so only the user is asked — and a plain
                // same-length swap never sees this.
                guard confirmSegmentLengthChange(
                    title: L("Replace %1$@ at the file's length?", piece.label),
                    piece: piece, pieceLength: pieceLength,
                    sourceName: url.lastPathComponent, sourceLength: donorLength,
                    confirmTitle: L("Replace and Resize")) else { return false }
                do {
                    try pane.replaceSegment(piece, withContentsOf: url, allowingLengthChange: true)
                    return true
                } catch {
                    host?.presentFileError(L("Replacing the segment failed."), error, url: url)
                    return false
                }
            }
        } catch {
            host?.presentFileError(L("Replacing the segment failed."), error, url: url)
            return false
        }
    }

    // MARK: - Revert Segment to its source file (§21.7)

    /// Revert Segment to «file»: puts the piece's bytes back to the file they
    /// came from — the inverse of the join that brought them in, one piece at a
    /// time. One undo step, and the link stays: the bytes are still that file's.
    ///
    /// The lengths are the one thing that can have come apart — an insert or a
    /// delete inside the piece, or the source rewritten a different size — and
    /// then the user is asked before the pieces after it are moved. Returns
    /// whether the revert actually ran.
    @discardableResult
    func revertPiece(_ piece: Segment, of pane: PaneViewModel) -> Bool {
        guard pane.isOpen, let source = pane.segmentSource(of: piece) else { return false }
        guard let donor = pane.segmentRevertDonor(piece) else {
            host?.presentAlert(
                title: L("“%1$@” cannot be read", source.name),
                message: L("%1$@ came from it, but it is no longer there to go back to. Nothing in the dump was changed.", piece.label)
            )
            return false
        }
        let pieceLength = UInt64(piece.range.count)
        var allowLengthChange = false
        if donor.size != pieceLength {
            guard confirmSegmentLengthChange(
                title: L("Restore %1$@ at the source's length?", piece.label),
                piece: piece, pieceLength: pieceLength,
                sourceName: source.name, sourceLength: donor.size,
                confirmTitle: L("Restore Length")) else { return false }
            allowLengthChange = true
        }
        do {
            try pane.revertSegment(piece, allowingLengthChange: allowLengthChange)
            return true
        } catch {
            host?.presentFileError(L("Reverting the segment failed."), error, url: source.url)
            return false
        }
    }

    /// The one question a swap asks when the piece and the file are not the same
    /// length (§21.6, §21.7): both lengths named, and what agreeing to it moves.
    /// A same-length swap never asks.
    func confirmSegmentLengthChange(title: String, piece: Segment,
                                            pieceLength: UInt64, sourceName: String,
                                            sourceLength: UInt64,
                                            confirmTitle: String) -> Bool {
        let grows = sourceLength > pieceLength
        let shift = grows ? sourceLength - pieceLength : pieceLength - sourceLength
        // Two whole sentences rather than one assembled from five pieces with
        // an English adds/removes inside it: the message was built in English
        // and shown under a translated title.
        let message = grows
            ? L("%1$@ is %2$@, and “%3$@” is %4$@. Taking the file's length adds %5$@ at the end of the segment, so every segment after it moves by that much.",
                piece.label, FilePaneView.friendlySize(pieceLength),
                sourceName, FilePaneView.friendlySize(sourceLength),
                FilePaneView.friendlySize(shift))
            : L("%1$@ is %2$@, and “%3$@” is %4$@. Taking the file's length removes %5$@ from the end of the segment, so every segment after it moves by that much.",
                piece.label, FilePaneView.friendlySize(pieceLength),
                sourceName, FilePaneView.friendlySize(sourceLength),
                FilePaneView.friendlySize(shift))
        return AppAlert.confirm(title: title, message: message, confirmTitle: confirmTitle)
            == .alertFirstButtonReturn
    }

    /// A file some piece came from changed on disk (§21.7) — the same question
    /// the pane's own file gets (§5.5), asked for one source: reload the pieces
    /// that came from it, or keep what the dump holds.
    ///
    /// Keeping is not doing nothing: the link is to the *file*, so the segment's
    /// marks are already measured against what is on disk now. The alert says so
    /// rather than pretending the choice is only about bytes.
    func presentSegmentSourceChange(for pane: PaneViewModel, source id: SegmentSourceID) {
        guard pane.isOpen, let source = pane.segmentSources.source(id) else { return }
        let pieces = pane.segmentStore.segments.filter { $0.link?.source == id }
        guard !pieces.isEmpty else { return }
        let names = pieces.map(\.label).joined(separator: ", ")
        let alert = NSAlert()
        alert.messageText = L("Segment source changed on disk")
        // One sentence per plural form rather than a sentence assembled from
        // three pieces: Russian has three forms where English has two, and a
        // translation cannot reach inside a sentence English glued together.
        alert.informativeText = pieces.count == 1
            ? L("“%1$@” has been changed by another program. Segment %2$@ came from it, and is now compared against its new contents. Reload to take the new bytes into the dump.",
                source.name, names)
            : L("“%1$@” has been changed by another program. Segments %2$@ came from it, and are now compared against its new contents. Reload to take the new bytes into the dump.",
                source.name, names)
        alert.addButton(withTitle: pieces.count == 1 ? L("Reload Segment") : L("Reload Segments"))
        alert.addButton(withTitle: L("Keep Current Contents"))
        guard MainViewController.presentModal(alert, defaultInTest: .alertSecondButtonReturn)  // Keep in tests
            == .alertFirstButtonReturn else { return }
        // Back to front: reverting a piece can change its length, which moves
        // every piece after it — the ones already done stay where they were.
        for piece in pieces.reversed() {
            guard let current = pane.segmentStore.segments.first(where: {
                $0.range.lowerBound == piece.range.lowerBound
            }) else { continue }
            revertPiece(current, of: pane)
        }
    }

    /// The one confirmation before a Save All writes (§21.5): a preview of every
    /// part — `S0 → bios_S0.bin (4 MB)` — and, when any of the target files
    /// already exist, the names of the ones that would be replaced. Shown before
    /// anything is written.
    func confirmSegmentWrite(parts: [SegmentWriter.Part], in directory: URL) -> Bool {
        let fileManager = FileManager.default
        // The parts are in file order (S0, S1, …), so the position is the label.
        let lines = parts.enumerated().map { index, part in
            "\(Segment.label(for: index)) → \(part.name) (\(FilePaneView.friendlySize(UInt64(part.range.count))))"
        }
        let existing = parts.filter {
            fileManager.fileExists(atPath: directory.appendingPathComponent($0.name).path)
        }
        let alert = NSAlert()
        // One whole sentence per plural form: English has two and Russian
        // three, and a title glued together from a count and a suffix cannot
        // be translated into either.
        alert.messageText = parts.count == 1
            ? L("Save 1 segment?")
            : L("Save %1$@ segments?", parts.count)
        var informative = lines.joined(separator: "\n")
        if !existing.isEmpty {
            informative += "\n\n" + L("These files will be replaced:") + "\n"
                + existing.map(\.name).joined(separator: "\n")
        }
        alert.informativeText = informative
        alert.addButton(withTitle: L("Save"))
        alert.addButton(withTitle: L("Cancel"))
        let response: NSApplication.ModalResponse
        if let segmentWriteConfirm {
            response = segmentWriteConfirm(alert)
        } else {
            response = MainViewController.presentModal(alert, defaultInTest: .alertSecondButtonReturn)  // Cancel in tests
        }
        return response == .alertFirstButtonReturn
    }

    /// Runs the write off the main thread, with the name, progress and (×) in the
    /// status bar of the pane it is about while it runs (§14.4). A new write cancels any
    /// in-flight one. The write is all or nothing (§21.5): a failure or a cancel
    /// publishes nothing and leaves the directory as it was.
    func runSegmentWrite(parts: [SegmentWriter.Part], of pane: PaneViewModel, from storage: any ByteStorage,
                         to directory: URL) {
        if let segmentWriteRunner {
            segmentWriteRunner(parts, storage, directory)
            return
        }
        segmentWriteTask?.cancel()
        segmentWriteOperation?.finish()
        let writing = parts.count == 1
            ? L("Writing 1 segment…")
            : L("Writing %1$@ segments…", parts.count)
        let operation = BackgroundOperation(name: writing) { [weak self] in
            self?.segmentWriteTask?.cancel()
        }
        segmentWriteOperation = operation
        host?.filePaneView(for: pane)?.beginOperation(operation)
        segmentWriteTask = Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try SegmentWriter.write(
                        parts, from: storage, to: directory,
                        shouldCancel: { Task.isCancelled },
                        progress: { operation.report($0) }
                    )
                }.value
                operation.finish()
            } catch is CancellationError {
                operation.finish()
            } catch {
                operation.finish()
                self?.host?.presentFileError(L("Saving segments failed."), error, url: directory)
            }
        }
    }

    /// The bytes on a bookmarked row of the pane, for the list to show
    /// where an unnamed bookmark's name would be (§20.5). Nil when the row is
    /// past that pane's end: a bookmark is an absolute address and stays in the
    /// list even where the file does not reach (§9). Read live, per row, so the
    /// list shows the pane's current content, edits included.
    func bookmarkRowBytes(_ row: UInt64, of pane: PaneViewModel) -> [UInt8]? {
        guard pane.isOpen, row < pane.fileSize, let storage = pane.byteStorage else { return nil }
        let length = Int(min(UInt64(HexLayout.bytesPerRow), pane.fileSize - row))
        return (try? storage.read(at: row, length: length)) ?? []
    }
}
