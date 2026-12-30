import Analytics
import ByteRipperCore
import Cocoa
import CodeAnalysis
import CodeView
import Find
import Localization
import PartCodec
import ToolModuleCore
import ToolModuleKit
import UEFIImage
import UniformTypeIdentifiers

/// What every tab with a dock answers alike (`Design/FRAGMENT_PANELS_PLAN.md`,
/// DK1–DK3): opening a part or a code out of a pane, showing a place, a
/// tool-module's files, the notices. A tab writes only what is its own.
extension PanelDockTab {
    func codeScreen(for pane: PaneViewModel) -> CodeScreen? { fragments.codeScreen(holding: pane) }
    func codePaneView(for pane: PaneViewModel) -> CodePaneView? {
        fragments.panel(holding: pane).flatMap { fragments.codePane($0) }
    }

    // MARK: Closing the tab

    func unsavedDocumentCount(keeping kept: (PaneViewModel) -> Bool) -> Int {
        fragments.unsavedCount(keeping: kept)
    }

    func confirmClose(keeping kept: @escaping (PaneViewModel) -> Bool, then done: @escaping (Bool) -> Void) {
        fragments.closeHoldingSomething(keeping: kept, then: done)
    }

    /// The answer to `windowShouldClose`: whether the tab's window may close
    /// now. False also while an answer went to a sheet; agreed there, the
    /// window is closed then.
    func mayClose(_ window: NSWindow) -> Bool {
        // True while this call is still on the stack: a tab that can answer
        // everything on the spot is answered here, rather than by closing the
        // window from inside its own delegate callback.
        var inThisCall = true
        var answer: Bool?
        confirmClose(keeping: { _ in false }) { [weak window] agreed in
            answer = agreed
            if !inThisCall, agreed { window?.close() }
        }
        inThisCall = false
        return answer ?? false
    }

    // MARK: Notices

    /// Shows a transient notice over the window (§11) — a report about an
    /// operation the window ran, rather than about the place the user is
    /// looking. Where it goes and how it comes and goes is the presenter's, so
    /// every plate of the kind behaves the same.
    ///
    /// It belongs to the window rather than to a pane: in comparison mode a
    /// pane-owned plate would have to pick which pane the answer was about.
    func showNotice(symbol: String, lines: [String]) {
        notices.show(symbol: symbol, lines: lines)
    }

    /// Says that a search came round the end of the file: one large glyph
    /// turning the way the search was going, and nothing to read (§11).
    ///
    /// Wrapping is the one thing about a step that the dump cannot show. The
    /// plate moves and the page moves, exactly as they do for the next match
    /// in line, so without this the difference between "the next one" and "the
    /// first one, again" is invisible. Turning back to the top of a file is
    /// what a circular arrow means everywhere else on the platform.
    func showWrapNotice(direction: SearchDirection) {
        notices.show(glyph: direction == .forward
            ? SearchWrapSigns.forward : SearchWrapSigns.backward)
    }

    /// Keeps the pattern in the Find bar under a name (§11).
    ///
    /// The sheet does the asking and the checking — including the one refusal
    /// that matters, the same search kept twice — so what is left here is the
    /// keeping itself and saying it happened, in the same plate the searches
    /// answer in.
    func askToKeepPattern(_ entry: SearchPatternEntry) {
        let sheet = NamePatternSheetController(entry: entry) { [weak self] kept in
            guard FavoritePatternStore.add(kept) else { return }
            self?.showNotice(symbol: "star.fill", lines: [L("Added to Favorites"), kept.name])
        }
        presentAsSheet(sheet)
    }

    // MARK: Files, for a tool-module (Design/TOOL_MODULES_PLAN.md)

    /// Asks the user for a file and hands back its bytes, for
    /// `ToolHost.requestFile`.
    ///
    /// The panel is the app's, deliberately: choosing a file is the app's
    /// chrome, and a tool-module never has to be given a URL — or decide for
    /// itself how big a file is worth reading — to get what it asked for. It
    /// gets bytes.
    func requestFileForTool(kinds: [String], message: String?) -> ToolFile? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let message { panel.message = message }
        panel.allowedContentTypes = kinds.compactMap { UTType(filenameExtension: $0) }
        let url: URL?
        if let toolOpenPanel {
            url = toolOpenPanel(panel)
        } else {
            url = panel.runModal() == .OK ? panel.url : nil
        }
        guard let url else { return nil }
        do {
            let size = (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt64.init) ?? 0
            guard size <= ToolFileLimit.inForce else {
                presentAlert(title: L("That file is too large"),
                             message: L("“%1$@” is %2$@ bytes. A tool can be handed at most %3$@ bytes.",
                                        url.lastPathComponent, size, ToolFileLimit.inForce))
                return nil
            }
            return ToolFile(name: url.lastPathComponent, bytes: [UInt8](try Data(contentsOf: url)))
        } catch {
            presentFileError(L("Could not read the file."), error, url: url)
            return nil
        }
    }

    /// Offers bytes to the user as a file to save, for `ToolHost.exportFile`.
    func exportFileForTool(_ bytes: [UInt8], suggestedName: String) -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        let url: URL?
        if let toolSavePanel {
            url = toolSavePanel(panel)
        } else {
            url = panel.runModal() == .OK ? panel.url : nil
        }
        guard let url else { return false }
        do {
            try Data(bytes).write(to: url, options: .atomic)
            return true
        } catch {
            presentFileError(L("Could not write the file."), error, url: url)
            return false
        }
    }

    // MARK: Places

    /// Brings the start of the zone a tool-module has just focused into view:
    /// the scroll alone, and only when it is not on screen already.
    ///
    /// The caret and the selection are left where they are, deliberately.
    /// Picking a row in a tool-module's list is looking, not going — and the
    /// user may well be part-way through something in the dump. Going is the
    /// tool-module's own `reveal`, which centres and can select.
    func showZoneStartForTool(_ offset: UInt64, in pane: PaneViewModel) {
        guard pane.isOpen else { return }
        filePaneView(for: pane)?.revealOffsetIfOffScreen(offset)
    }

    /// Takes the dump to `range` for a tool-module — the same reveal a bookmark
    /// or a search result gets, in the pane the session is bound to rather than
    /// in the active one.
    ///
    /// Not a step of the navigation history by itself: a tool reveals on every
    /// row its tree's arrow keys pass. The tool says which of its moves are
    /// the reader's choices (`ToolHost.noteNavigationStep`, §10.6).
    func revealForTool(_ range: Range<UInt64>, in pane: PaneViewModel, select: Bool) {
        guard pane.isOpen else { return }
        if select, !range.isEmpty {
            pane.select(range: range)
        } else {
            pane.moveCaret(to: range.lowerBound)
        }
        filePaneView(for: pane)?.revealOffsetCentered(range.lowerBound)
    }

    /// After the bytes have gone back: the panel they came from folds, and what
    /// they went into comes to the front — the tab's dump, or the panel that is
    /// the parent — with the bytes that just landed selected there.
    ///
    /// Watching the change arrive is the reason a part opens over its parent
    /// rather than in a tab of its own, and the moment it is worth watching is
    /// this one. A parent in another tab is not raised here: the panel folds
    /// all the same, and `revealOrigin` brings that window forward.
    func revealUpdateDestination(from pane: PaneViewModel, to parent: PaneViewModel) {
        guard fragments.panel(holding: pane) != nil else { return }
        if let parentPanel = fragments.panel(holding: parent) {
            // Raising one folds the other: there is only ever one up.
            fragments.expand(parentPanel)
        } else {
            // The bytes went into the dump, so the stage is cleared — whichever
            // panel is standing on it. Folding only the panel being updated
            // left another one covering the very thing this is here to show:
            // update a folded panel while a different one is up, and the
            // selection landed behind it.
            fragments.collapse()
        }
        revealOrigin(of: pane)
    }

    /// The link in a tab's header was clicked: the parent's window comes to the
    /// front with the source selected in its dump (`UPDATE_IN_PARENT.md` §2.2).
    /// Nothing happens once the parent is gone.
    ///
    /// A parent that is itself a part lives in a panel of its window's dock, and
    /// a folded panel shows nothing — so the panel is raised before the source
    /// is selected in it. Its window is not always this one: a nested panel
    /// torn off into a tab keeps the link, and what it leads to stayed behind.
    func revealOrigin(of pane: PaneViewModel) {
        guard let origin = pane.origin, origin.state != .parentClosed,
              let parent = origin.parent, let owner = hostShowing(parent)
        else { return }
        owner.view.window?.makeKeyAndOrderFront(nil)
        if let panel = owner.fragments.panel(holding: parent) {
            owner.fragments.expand(panel)
        }
        owner.revealForTool(origin.sourceRange, in: parent, select: true)
    }

    // MARK: Parts and code

    /// Opens a part of `pane`'s file as a panel over it — the one way a part
    /// opens, whoever asks: a zone, a selection, a tool-module
    /// (`Design/FRAGMENT_PANELS_PLAN.md`, `Design/UEFI/UPDATE_IN_PARENT.md`).
    ///
    /// `name` is what the panel, its pill and its link call the part: what
    /// was opened — the node, the zone — and nothing else. Not the dump's
    /// name, which the link names, and not what was done to the bytes, which
    /// the codec's badge says.
    ///
    /// `codec` is the whole of what the part is: the panel shows what it
    /// decodes from `source`, and Update in Parent writes back what it
    /// encodes. A codec that decodes on the spot opens the panel now; one that
    /// decompresses opens it when the bytes are ready. The window's bookmarks
    /// reach the panel only when the codec keeps the source's offsets.
    ///
    /// `tool`, when given, is switched on in the panel — the UEFI Structure
    /// tool for a node taken out of its tree, with the tree's first level
    /// open.
    ///
    /// `selection`, in the part's own addresses, is selected and brought into
    /// view once the panel is open. With it, a panel of the same part already
    /// open over `pane` — the same bytes read the same way under the same
    /// name — is raised and selected in, not opened a second time: the UEFI
    /// panel's search results go to match after match in one body.
    ///
    /// `focus`, in the part's own addresses, is the byte whose item the
    /// panel's tool puts in focus once it is open — its node selected, its
    /// zone outlined — rather than a selection of bytes. A panel of the same
    /// part already open is raised and focused in, as with `selection`.
    ///
    /// Returns the task decoding off the main actor, for whoever has to wait
    /// on it; nil when the panel opened on the spot or could not open.
    @discardableResult
    func openPart(
        named name: String, from pane: PaneViewModel, source: Range<UInt64>,
        layout: UEFIRootLayout = .image, codec: any PartCodec,
        tool: String? = nil, selecting selection: Range<UInt64>? = nil, focusing focus: UInt64? = nil
    ) -> Task<Void, Never>? {
        if selection != nil || focus != nil, let open = fragments.panelsLinked(to: pane).first(where: { id in
            guard let origin = fragments.pane(id)?.origin else { return false }
            return origin.sourceRange == source && origin.layout == layout
                && type(of: origin.codec) == type(of: codec) && origin.partName == name
        }), let part = fragments.pane(open) {
            fragments.expand(open)
            if let selection { revealForTool(selection, in: part, select: true) }
            // A tool asked for that the panel is not showing is put up first.
            if let tool, let tools = fragments.surface(open)?.tools, tools.activeIdentifier != tool {
                part.uefiState.opensTopLevelUEFIRows = true
                tools.activate(tool, animated: false)
            }
            let session = fragments.surface(open)?.tools.session
            if let focus {
                session?.focusItem(at: focus)
            } else if let selection {
                session?.showItem(at: selection.lowerBound)
            }
            return nil
        }
        guard let document = pane.document,
              let content = try? DocumentPartReader(document: document)
        else { return nil }
        let parent = PartParent(content: content, source: source, name: pane.status.fileName,
                                partName: name)
        let open: @MainActor ([UInt8]) -> Void = { [weak self, weak pane] bytes in
            guard let self, let pane else { return }
            let id = self.openFragment(
                bytes,
                named: name,
                origin: DocumentOrigin(
                    parent: pane, source: source,
                    partName: name,
                    layout: layout, codec: codec, content: bytes
                )
            )
            if let tool, let id, let part = self.fragments.pane(id) {
                part.uefiState.opensTopLevelUEFIRows = true
                self.fragments.surface(id)?.tools.activate(tool, animated: false)
            }
            if let selection, let id, let part = self.fragments.pane(id) {
                self.revealForTool(selection, in: part, select: true)
                // The part's own tool shows its item for the match: the UEFI
                // tree opens to the node that holds it.
                self.fragments.surface(id)?.tools.session?.showItem(at: selection.lowerBound)
            }
            if let focus, let id {
                self.fragments.surface(id)?.tools.session?.focusItem(at: focus)
            }
        }
        let fail: @MainActor (Error) -> Void = { [weak self] error in
            let refusal = error as? PartRefusal
            self?.presentAlert(title: refusal?.title.text ?? L("Those bytes could not be read."),
                               message: refusal?.message.text ?? "\(error)", outcome: .problem)
        }
        guard !codec.decodesImmediately else {
            do { open(try codec.decode(parent)) } catch { fail(error) }
            return nil
        }
        return Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try codec.decode(parent) }
            }.value
            switch result {
            case .success(let bytes): open(bytes)
            case .failure(let error): fail(error)
            }
        }
    }

    /// Opens a part of one of this tab's files as a panel over it: a zone, a
    /// decompressed body, bytes a tool-module handed over.
    ///
    /// The panel is where a part opens — there is no second route, and the tab
    /// stays what a tab is, a comparison.
    @discardableResult
    func openFragment(_ bytes: [UInt8], named name: String,
                      origin: DocumentOrigin? = nil,
                      animated: Bool = true) -> FragmentDock.PanelID? {
        openFragment(bytes, named: name, origin: origin, code: nil, animated: animated)
    }

    /// Opens a panel that is a code screen from the first frame, the way a
    /// workspace restore brings one back: the same route every panel takes,
    /// not a plain part turned into Code after it is up.
    @discardableResult
    func openFragment(_ bytes: [UInt8], named name: String,
                      origin: DocumentOrigin? = nil,
                      code: CodeScreen?,
                      animated: Bool = true) -> FragmentDock.PanelID? {
        fragments.open(bytes, named: name, origin: origin, code: code, animated: animated)
    }

    /// Closes a fragment panel, asking first if there is anything to lose.
    func closeFragment(_ id: FragmentDock.PanelID, animated: Bool = false) {
        fragments.askAndClose(id, animated: animated)
    }

    /// Opens a module's bytes with its stored code pane beside them
    /// (`Design/CODE_PANEL_PLAN.md`). The codec is the read-only one the
    /// UEFI panel handed over: the bytes open as a part, and Update in Parent
    /// refuses them with the analysis's reason.
    ///
    /// A Code panel of the same module already open over `pane` is raised and
    /// moved to `location` rather than opened twice. Returns the panel.
    @discardableResult
    func openCode(named name: String, from pane: PaneViewModel, source: Range<UInt64>,
                  manifest: AnalysisManifest, artifact: CodeArtifact,
                  codec: any PartCodec,
                  dependencies: DependencyOutline? = nil,
                  at location: CodeLocation? = nil) -> FragmentDock.PanelID? {
        if let open = fragments.codePanel(module: manifest.module.sha256, over: pane) {
            fragments.expand(open)
            if let dependencies { fragments.codePane(open)?.dependencies = dependencies }
            if let location, !location.isEmpty { fragments.codePane(open)?.go(to: location) }
            return open
        }
        guard let document = pane.document,
              let content = try? DocumentPartReader(document: document)
        else { return nil }
        let parent = PartParent(content: content, source: source, name: pane.status.fileName,
                                partName: name)
        do {
            let bytes = try codec.decode(parent)
            guard let origin = DocumentOrigin(
                parent: pane, source: source, partName: name,
                layout: .image, codec: codec, content: bytes)
            else { return nil }
            return fragments.openCode(bytes, named: name, origin: origin,
                                      manifest: manifest, artifact: artifact,
                                      dependencies: dependencies, at: location)
        } catch {
            let refusal = error as? PartRefusal
            presentAlert(title: refusal?.title.text ?? L("Those bytes could not be read."),
                         message: refusal?.message.text ?? "\(error)", outcome: .problem)
            return nil
        }
    }

    /// Hands every code pane of this tab the annotations on its module's code,
    /// from whatever dump they were made on: a note is about the code, and
    /// the same module's code is the same wherever it is.
    func applyCodeNotes() {
        let annotations = AgentAnnotationTools.current?.all() ?? []
        for pane in [ownCodePane].compactMap({ $0 }) + fragments.codePanes {
            let module = pane.manifest.module.sha256.hex
            pane.setNotes(annotations.compactMap { annotation in
                guard let code = annotation.code, code.module == module else { return nil }
                return CodeNote(id: annotation.id, title: annotation.title, note: annotation.note,
                                location: code.location, byPerson: annotation.author == .person)
            })
        }
    }

    /// The descriptions on this tab's code panes, in the texts there are now.
    func reloadTranslations() {
        for pane in [ownCodePane].compactMap({ $0 }) + fragments.codePanes { pane.reloadTranslations() }
    }

    /// The code pane that has the keyboard — the tab's code screen or a code
    /// panel in the dock — when one has.
    ///
    /// Failing that, the code in front: a Code panel raised over the dump, or
    /// the tab's own code screen with no panel over it. A click on a link
    /// leaves the keyboard where it was, and ⌘[ must still walk the code the
    /// reader is looking at, not the dump behind it.
    func focusedCodePane() -> CodePaneView? {
        let panes = [ownCodePane].compactMap { $0 } + fragments.codePanes
        if let responder = view.window?.firstResponder as? NSView,
           let focused = panes.first(where: { responder.isDescendant(of: $0) }) {
            return focused
        }
        if let front = fragments.expanded {
            return fragments.codePane(front)
        }
        return ownCodePane
    }

    /// A Code panel's right-click ▸ Add Annotation… on a function or an
    /// instruction: the same form as on the dump's bytes; the note belongs to
    /// the dump the module is in and opens the Code panel at its place.
    // help: panel.code.annotate
    func annotateCode(of pane: PaneViewModel, at location: CodeLocation, suggesting name: String) {
        NoteForm.ask(L("Add Annotation"),
                     L("The annotation is shown beside the code and listed in the Annotations window. A double-click on it opens the code here."),
                     button: L("Add"), title: name, in: view.window) { title, note in
            Task { @MainActor [weak self] in
                do {
                    _ = try await AgentAnnotationTools.current?.addNote(title: title, note: note, at: location, named: name,
                                                                        of: pane)
                    Analytics.shared.record(.noteAction(action: .add))
                    self?.showNotesWindow(leaving: pane)
                } catch {
                    self?.presentAlert(title: L("Could not add the annotation"),
                                       message: L("The module of this code was not found in the dump it was opened over."),
                                       outcome: .problem)
                }
            }
        }
    }

    // MARK: Names and questions

    /// The name an unsaved image made from `source` should wear (§23): a copy of
    /// it (§23), or `source` itself once a join has detached it (§22.2). Both
    /// are the pane's content plus or minus something, and both take the pane's
    /// name with the next free series suffix.
    ///
    /// Every name on screen anywhere in the app is off limits, not just this
    /// window's: two tabs each showing a `bios-2.bin` would be the confusion
    /// this naming exists to remove, only harder to spot.
    ///
    /// What decides is whether the source has a name, not whether it has a file.
    /// A copy is untitled from the moment it is made, so copying a copy has to
    /// read the name it is wearing: `bios-2.bin` gives `bios-3.bin` though
    /// neither is on disk yet. Only a document with no name of its own — `File ▸
    /// New File`, or a join — has nothing to be named after, and its copy stays
    /// untitled.
    func unsavedName(for source: PaneViewModel) -> String? {
        guard !source.isUntitled || source.untitledName != nil else { return nil }
        let panes = openDocuments.map { $0.controllers.flatMap(\.filePanes) } ?? filePanes
        let taken = Set(panes.filter(\.isOpen).map(\.status.fileName))
        return DuplicateName.next(after: source.status.fileName, taken: taken)
    }

    @discardableResult
    func confirmSaveDiscardCancel() -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = L("Save changes before closing?")
        alert.informativeText = L("Do you want to save the changes you made?")
        alert.addButton(withTitle: L("Save"))
        alert.addButton(withTitle: L("Don't Save"))
        alert.addButton(withTitle: L("Cancel"))
        return AppModal.present(alert, defaultInTest: .alertThirdButtonReturn)  // Cancel in tests
    }

    // MARK: The window's width

    /// The window move that goes with opening or closing the tool panel: the
    /// window grows or shrinks by whatever the dump's own spare width cannot
    /// absorb, so the dump keeps the width its content needs. The mirror of the
    /// minimap's, and mirrored in the literal sense — the window's LEADING edge
    /// moves and the trailing one stays put, because the panel opens on the
    /// left.
    func toolPanelWindowResize(delta: CGFloat) -> ((CGFloat) -> Void)? {
        guard let window = view.window, delta != 0 else { return nil }
        // The split keeps its dividers whether a pane is 400 points wide or
        // none at all, so no seam appears or goes with the panel and the
        // panel's change is the width alone.
        var move = SidePanelWidth.windowDelta(forPanel: delta, slack: ownContentSlack(),
                               borrowed: &fragments.borrowedByToolPanel)
        let start = window.frame
        move = SidePanelWidth.grantedByScreen(move, from: start, on: window, borrowed: &fragments.borrowedByToolPanel)
        guard move != 0 else { return nil }
        let targetWidth = max(0, start.width + move)
        return { [weak window] progress in
            guard let window else { return }
            var frame = start
            frame.size.width = start.width + (targetWidth - start.width) * progress
            // The right edge stays where it is, so the left one carries the
            // whole change.
            frame.origin.x = start.maxX - frame.size.width
            if let visibleFrame = window.screen?.visibleFrame {
                frame.origin.x = min(max(frame.origin.x, visibleFrame.minX),
                                     visibleFrame.maxX - frame.size.width)
            }
            window.setFrame(frame, display: true, animate: false)
        }
    }

    /// The window move that goes with showing or hiding the minimap: growing or
    /// shrinking by whatever the dump's own spare width cannot absorb, so the
    /// hex content area keeps the width its grid needs (§19). The window grows
    /// or shrinks from the right edge; the left edge stays put.
    ///
    /// Returns a function of progress rather than doing the move, so the panel's
    /// animation can drive it frame by frame on its own eased clock — a window
    /// that jumped to its new width while the panel glided in is what this
    /// replaces. Called with 1 it lands the window exactly where the instant
    /// version put it. Nil when there is no window to move.
    ///
    /// Every step is computed from the frame captured here rather than from the
    /// window's current one, so the on-screen clamp cannot accumulate across
    /// the steps.
    func minimapWindowResize(on surface: DocumentSurface, visible: Bool) -> ((CGFloat) -> Void)? {
        guard let window = view.window else { return nil }
        let width = surface.minimapPreferredPanelWidth + surface.panelSplit.dividerThickness
        // A fragment panel's map opens into the panel's own spare room first,
        // exactly as the tab's does into the dump's; the window is asked only
        // for what that cannot hold.
        var move = SidePanelWidth.windowDelta(forPanel: visible ? width : -width,
                               slack: dumpAreaSlack(of: surface),
                               borrowed: &surface.borrowedByMinimap)
        let start = window.frame
        move = SidePanelWidth.grantedByScreen(move, from: start, on: window, borrowed: &surface.borrowedByMinimap)
        guard move != 0 else { return nil }
        let targetWidth = max(0, start.width + move)
        return { [weak window] progress in
            guard let window else { return }
            var frame = start
            frame.size.width = start.width + (targetWidth - start.width) * progress
            // Keep the window on the visible screen: when growing, the right
            // edge must not run off-screen; when shrinking, the left edge stays
            // put.
            if let visibleFrame = window.screen?.visibleFrame {
                frame.origin.x = min(max(frame.origin.x, visibleFrame.minX),
                                     visibleFrame.maxX - frame.size.width)
            }
            window.setFrame(frame, display: true, animate: false)
        }
    }

    /// The same for the dump of `surface`: the tab's own as above, and for a
    /// fragment panel the room its single dump has beyond its own grid — the
    /// panel is as wide as the window, so what the panel has to spare is what
    /// its map may open into without the window being asked for anything.
    func dumpAreaSlack(of surface: DocumentSurface) -> CGFloat {
        guard surface.pinnedPane != nil else { return ownContentSlack() }
        guard let paneView = surface.paneViewsInMapOrder().first else { return 0 }
        let needed = paneView.contentFitWidth
        guard needed > 0 else { return 0 }
        return max(0, surface.paneHost.frame.width - needed)
    }

    // MARK: Tabs beside this one, and what is dragged to them

    /// Every tab with a dock: what is dragged can land in any of them.
    var everyDock: [FragmentPanels] { openDocuments?.everyDock ?? [fragments] }

    /// A pane let go on this window's New Tab strip: it leaves for a tab of its
    /// own beside this window, wherever it came from.
    func tearOffPaneToNewTab(draggedPaneID: UUID, copying: Bool = false) {
        // A fragment panel dragged out by its header is the other thing this
        // strip can be handed (`Design/FRAGMENT_PANELS_PLAN.md`). It is the
        // same move — the pane object goes, with its edits, its undo and the
        // link to the parent, which is the pane's own and so travels with it.
        if tearOffFragmentToNewTab(draggedPaneID: draggedPaneID, copying: copying) { return }
        guard let origin = paneLocation(ofPaneWith: draggedPaneID) else { return }
        guard copying else {
            origin.controller.tearOff(paneAt: origin.paneIndex, into: self)
            return
        }
        // Copied rather than moved: the pane stays where it is and a duplicate
        // of it opens in the new tab, the way Option means everywhere else.
        let source = origin.paneIndex == 0
            ? origin.controller.windowModel.pane1
            : origin.controller.windowModel.pane2
        guard source.isOpen, source.fileSize > 0, let tab = makeSiblingTab?() else { return }
        do {
            try tab.windowModel.pane1.openDuplicate(of: source,
                                                    named: unsavedName(for: source))
        } catch {
            presentFileError(L("Could not duplicate the pane."), error, url: nil)
            return
        }
        tab.windowModel.bookmarkStore.seed(origin.controller.windowModel.bookmarkStore.bookmarks)
        tab.apply(mode: .singleFile)
    }

    /// A fragment panel let go on this window's New Tab strip, moved or copied
    /// into a tab of its own. False when the drag was not a fragment panel's,
    /// which is how the caller knows to look among the window panes instead.
    ///
    /// The panel leaves the dock it was in, which need not be this window's:
    /// the strip that was aimed at decides where the tab goes, not where the
    /// panel came from — the same rule a torn-off pane follows.
    func tearOffFragmentToNewTab(draggedPaneID: UUID, copying: Bool) -> Bool {
        guard let found = fragmentLocation(ofPaneWith: draggedPaneID) else { return false }
        guard let tab = makeSiblingTab?() else { return true }
        if copying {
            // A copy of a part has no claim to put bytes back: it is a new
            // document that happens to hold the same bytes, exactly as
            // Duplicate leaves one anywhere else. The screen it was — a code
            // analysis among them — is part of what is copied.
            guard let content = found.dock.content(found.panel),
                  content.pane.isOpen else { return true }
            do {
                try tab.adoptCopy(of: content)
            } catch {
                presentFileError(L("Could not duplicate the panel."), error, url: nil)
            }
            return true
        }
        guard let content = found.dock.release(found.panel) else { return true }
        tab.adoptPanel(content)
        return true
    }

    /// The dock and fragment panel carrying `dragID` — this window's own when
    /// there is no registry, the way the pane lookup falls back.
    func fragmentLocation(ofPaneWith dragID: UUID)
    -> (dock: FragmentPanels, panel: FragmentDock.PanelID)? {
        if let openDocuments {
            return openDocuments.location(ofFragmentWith: dragID)
        }
        return fragments.panel(withDragID: dragID).map { (fragments, $0) }
    }

    /// Opens files in a tab of their own — the strip's whole purpose — two of
    /// them side by side.
    func openFilesInNewTab(_ urls: [URL]) {
        MainViewController.openInNewTab(urls, beside: viewIfLoaded?.window) { makeSiblingTab?() }
    }

    /// Raises or lowers the strip in every open window.
    ///
    /// A file drag belongs to the window it is over, but a pane drag belongs to
    /// the app: the pane can land in any window, so every window has to offer
    /// somewhere to put it. With no registry — a controller built on its own —
    /// this window is the whole app.
    func setNewTabStripVisibleEverywhere(_ visible: Bool) {
        for dock in everyDock { dock.setNewTabStripVisible(visible, forPane: true) }
    }

    /// Passes an Option press or release on to every drop zone the drag has put
    /// on screen, in this window and the others.
    ///
    /// Only the zone under the pointer hears the modifier: AppKit sends
    /// `draggingUpdated` to the destination the pointer is in and to no other,
    /// so the band being hovered re-labelled itself while the New Tab strip
    /// above it went on reading "Move to New Tab" until the pointer reached it.
    /// The zones are all promises about the same drop, and one of them saying
    /// "move" while another says "duplicate" means at least one is lying — so
    /// the news travels the same road the strip's own raising does.
    func setPaneDragCopyingEverywhere(_ copying: Bool) {
        for dock in everyDock {
            dock.newTabStrip.setPaneDragCopying(copying)
            dock.tab?.setPaneDragCopying(copying)
        }
    }

    /// Puts up, in every open window, every zone the pane with `dragID` can be
    /// let go on, unlit — or takes them all down for nil (§4.3).
    ///
    /// The pane drag has a source, which says when the drag starts and ends,
    /// so unlike a file's this needs no guessing from the zones: they are up
    /// from the first movement to the drop. A zone that would refuse the pane
    /// is not put up; it shows its refusal only under the pointer.
    func showPaneDropZonesEverywhere(_ dragID: UUID?) {
        for dock in everyDock { dock.tab?.showPaneDropZones(dragID) }
    }

    func panelDragChanged(_ dragID: UUID?) {
        setNewTabStripVisibleEverywhere(dragID != nil)
        showPaneDropZonesEverywhere(dragID)
    }

    func putPanelInNewTab(_ content: () -> PanelContent?) {
        guard let tab = makeSiblingTab?(), let content = content() else { return }
        tab.adoptPanel(content)
    }

    var canPutPanelsInTabs: Bool { makeSiblingTab != nil }

    func paneLocation(ofPaneWith dragID: UUID) -> (controller: MainViewController, paneIndex: Int)? {
        openDocuments?.location(ofPaneWith: dragID)
    }

    /// A tab with no panes has no zones for one.
    func setPaneDragCopying(_ copying: Bool) {}
    func showPaneDropZones(_ dragID: UUID?) {}

    // MARK: Whose pane it is

    /// This tab first, so the common case — a panel opened out of another
    /// panel of the same dock — never depends on the app's bookkeeping.
    func hostShowing(_ pane: PaneViewModel) -> (any PanelDockTab)? {
        isShowing(pane) ? self : OpenDocumentRegistry.host(showing: pane, in: openDocuments)
    }
}

/// The largest file a tool-module may be handed. A component to place inside a
/// dump is measured in kilobytes; the cap is here so a mistaken pick — a disk
/// image, a video — is refused with a sentence rather than read into memory
/// whole.
@MainActor enum ToolFileLimit {
    static let standard: UInt64 = 64 * 1024 * 1024
    /// The cap in force, so a test can move it under a small file instead of
    /// writing a 64 MiB fixture.
    static var inForce = standard
}

/// How a side panel's width is shared between the content and the window.
@MainActor enum SidePanelWidth {
    /// What the window's width must change by for a side panel gaining or
    /// giving up `delta` points, and the borrow that goes with it.
    ///
    /// Growing, the panel spends the dump's spare width first and asks the
    /// window only for what is left over. Shrinking, it hands that spare width
    /// back before the window gives up anything: a panel that cost the window
    /// nothing to open must cost it nothing to close, or the window would end
    /// up narrower than it was before the panel was ever shown.
    static func windowDelta(forPanel delta: CGFloat, slack: CGFloat,
                             borrowed: inout CGFloat) -> CGFloat {
        if delta > 0 {
            let borrow = min(delta, slack)
            borrowed += borrow
            return delta - borrow
        }
        let given = min(-delta, borrowed)
        borrowed -= given
        return delta + given
    }

    /// How much of a growth of `move` the screen has room for. A window never
    /// grows past its screen's visible width — the Dock and the menu bar are
    /// not the window's to cover — and what it cannot grow by, the panel takes
    /// from the dump instead, booked in `borrowed` so closing the panel gives
    /// it back to the dump rather than shrinking the window below where it
    /// was. A shrink is granted whole.
    static func grantedByScreen(_ move: CGFloat, from start: NSRect, on window: NSWindow,
                                 borrowed: inout CGFloat) -> CGFloat {
        guard move > 0, let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return move }
        let granted = max(0, min(move, visible.width - start.width))
        borrowed += move - granted
        return granted
    }
}
