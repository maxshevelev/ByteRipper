import AppKit
import CodeAnalysis
import CodeView
import Localization
import PartCodec
import ToolModuleKit

/// The tab as a module's code screen (`Design/CODE_PANEL_PLAN.md`): opening
/// one, drawing it in single-file mode, leaving it for a comparison or another
/// document, and carrying it whole when its pane moves to another tab.
///
/// The state is `MainViewController`'s own (`codeScreen`, `codeScreenView`);
/// what to do with it is here, apart from the eight thousand lines of the
/// window's other work.
extension MainViewController {
    /// Releases the tab's code screen whole, when the pane leaving is the one
    /// it belongs to. A code tab torn off into another tab must stay a code
    /// tab; parting with the pane alone would make it a plain dump.
    func releasePanel(at index: Int) -> PanelContent? {
        captureCodeScreenState()
        guard index == 0, let code = codeScreen,
              code.pane === windowModel.pane1 else { return nil }
        let marks = windowModel.bookmarkStore.bookmarks
        let pane = releasePane(at: index)
        return PanelContent(pane: pane, bookmarks: marks, screen: .code(code.screen))
    }

    /// Keeps what the reader chose in the code pane — the function, the
    /// instruction, the ASM/C side — in the screen the tab carries, before the
    /// view that knows it goes away.
    func captureCodeScreenState() {
        guard var code = codeScreen, let view = codeScreenView else { return }
        code.screen.selectedFunction = view.selectedFunctionIndex
        code.screen.selectedInstruction = view.selectedInstructionIndex
        code.screen.place = view.selectedLocation
        code.screen.showsC = view.showsDecompiledC
        code.screen.topLines = view.topLinePositions
        code.screen.newMarks = view.newMarks
        code.screen.comparisons = view.keptComparisons
        code.screen.openCalls = view.openCallEntries
        code.screen.search = view.searchTabState
        code.screen.dependencies = view.dependencies ?? code.screen.dependencies
        codeScreen = code
    }

    /// The code screen `pane` is showing, in this tab or in a panel over it.
    func codeScreen(for pane: PaneViewModel) -> CodeScreen? {
        if let codeScreen, codeScreen.pane === pane {
            return codeScreen.screen
        }
        return fragments.codeScreen(holding: pane)
    }

    /// The tab's code screen as it stands, for the workspace. Nil while the
    /// tab is showing something else — a comparison, or a new document — even
    /// if the screen's analysis is still remembered for a return.
    func currentCodeScreen() -> CodeScreen? {
        guard codeScreenView != nil else { return nil }
        captureCodeScreenState()
        return codeScreen?.screen
    }

    /// Makes `pane` this tab's code screen — its bytes and the analysis the
    /// workspace restored — so the next mode apply draws it as Code.
    func installCodeScreen(_ screen: CodeScreen, on pane: PaneViewModel) {
        codeScreen = (pane, pane.document, screen)
    }

    /// The tab's code screen drawn again from `manifest`'s artifact — a later
    /// revision, or another recipe the store now holds — at the
    /// same place, with the same back and forward, the same ASM/C side. Only
    /// the data changes, never the views: the navigator's tab, its filter and
    /// the dump stay as the reader left them (as a dock panel does,
    /// `FragmentPanels.replaceCodeScreen`).
    func redrawCodeScreen(with manifest: AnalysisManifest, for pane: PaneViewModel) {
        guard shownCodeView(of: pane) != nil else { return }
        codeRedraws += 1
        let request = codeRedraws
        Task { @MainActor [weak self] in
            let read = await CodeAnalysisStore.analysisCode(for: manifest)
            // The reader went on meanwhile. A module left for another, or for
            // a comparison, is not on screen, and nothing is drawn over what is;
            // nor over an analysis asked for later.
            guard let self, self.codeRedraws == request, let view = self.shownCodeView(of: pane) else { return }
            let artifact: CodeArtifact
            switch read {
            case let .success(code):
                artifact = code
            case let .failure(error):
                view.recipeLoadFailed(problem: CodeAnalysisLocation.analysisProblem(
                    error, onServer: CodeAnalysisLocation.shared.remote != nil))
                return
            }
            // The screen as it stands now, not as it stood when the store was
            // asked.
            self.captureCodeScreenState()
            guard let screen = self.codeScreen?.screen else { return }
            let history = view.carriedHistory
            let next = CodeScreen(manifest: manifest, artifact: artifact,
                                  bytes: screen.bytes,
                                  selectedFunction: screen.selectedFunction,
                                  selectedInstruction: screen.selectedInstruction,
                                  place: screen.place,
                                  showsC: screen.showsC,
                                  topLines: screen.topLines,
                                  dependencies: screen.dependencies,
                                  newMarks: screen.newMarks,
                                  comparisons: screen.comparisons,
                                  openCalls: screen.openCalls,
                                  search: screen.search)
            // A later revision of the same reading: the functions it changed
            // are marked. Another recipe is a different reading, not a
            // revision, and marks nothing.
            var previous: (revision: Int, artifact: CodeArtifact)?
            if screen.manifest.recipe.id == manifest.recipe.id,
               let before = screen.manifest.reading?.rev,
               let now = manifest.reading?.rev, now > before {
                previous = (before, view.artifact)
            }
            self.codeScreen = (pane, pane.document, next)
            view.adoptReading(manifest: next.manifest,
                              model: CodeModel(artifact: next.artifact, moduleBytes: next.bytes))
            view.loadModuleDescription()
            self.applyCodeNotes()
            if let previous { view.markRevisionChange(from: previous.artifact, revision: previous.revision) }
            wireCodeRevisions(view, previous: previous)
            presentCodeScreen(next, on: view)
            view.focusSelectedFunction()
            view.adoptHistory(history)
        }
    }

    /// The code pane on screen, while it shows the module `pane` holds.
    private func shownCodeView(of pane: PaneViewModel) -> CodePaneView? {
        guard let codeScreen, codeScreen.pane === pane, codeScreen.document === pane.document else { return nil }
        return codeScreenView
    }

    // MARK: - Following the store

    /// Starts following the store, once per tab, when the tab first shows
    /// code. The watcher is the same FSEvents stream the UEFI tree's badges
    /// follow; it costs nothing while nothing is written.
    func followCodeStore() {
        guard codeStoreWatcher == nil else { return }
        codeStoreWatcher = CodeStoreWatcher(root: CodeAnalysisStore.root) { [weak self] in
            MainActor.assumeIsolated { self?.codeStoreChanged() }
        }
        // The analyses moved — to a server's mirror, or back to this Mac:
        // follow the new folder, and read what it holds.
        codeStoreRootObserver = NotificationCenter.default.addObserver(
            forName: CodeAnalysisPaths.rootDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.codeStoreWatcher?.stop()
                self.codeStoreWatcher = nil
                if let observer = self.codeStoreRootObserver {
                    NotificationCenter.default.removeObserver(observer)
                }
                self.codeStoreRootObserver = nil
                self.followCodeStore()
                self.codeStoreChanged()
            }
        }
    }

    /// The store changed: every code screen and panel of this tab whose
    /// analysis now names another artifact or reading — a review published
    /// again, a re-run that replaced it — is drawn from it, where the reader
    /// was. A screen whose analysis is unchanged, or gone, stays as it is.
    func codeStoreChanged() {
        var shown: [(pane: PaneViewModel?, panel: FragmentDock.PanelID?, manifest: AnalysisManifest)] = []
        if let code = codeScreen, codeScreenView != nil {
            shown.append((code.pane, nil, code.screen.manifest))
        }
        for (id, manifest) in fragments.codeManifests {
            shown.append((nil, id, manifest))
        }
        guard !shown.isEmpty else { return }
        let root = CodeAnalysisStore.root
        let manifests = shown.map(\.manifest)
        codeStoreScans += 1
        let scan = codeStoreScans
        Task { @MainActor [weak self] in
            let stored = await Task.detached(priority: .utility) {
                () -> [AnalysisKey: AnalysisManifest] in
                guard let store = try? ContentStore(root: root, create: false) else { return [:] }
                let index = CodeAnalysisIndex(manifests: store.usableAnalyses())
                var found: [AnalysisKey: AnalysisManifest] = [:]
                for shown in manifests {
                    guard let key = shown.key else { continue }
                    // The reading is followed, not the recipe: a publish
                    // through a newer exporter puts the next revision under
                    // another recipe and leaves this one where it was.
                    let current = (try? store.analysis(module: key.module, recipe: key.recipe))
                        .flatMap { store.canRead($0.artifact.sha256) ? $0 : nil } ?? shown
                    let manifest = index.latestReading(of: current)
                    guard manifest != shown else { continue }
                    found[key] = manifest
                }
                return found
            }.value
            // A later change is being looked at: it looks at every screen shown,
            // and this one may have read the store before it.
            guard let self, self.codeStoreScans == scan else { return }
            for item in shown {
                // A new reading over the same artifact — a description, a
                // comment — is a new revision to show too.
                guard let key = item.manifest.key, let now = stored[key],
                      now.artifact.sha256 != item.manifest.artifact.sha256
                        || now.reading != item.manifest.reading else { continue }
                if let pane = item.pane {
                    self.redrawCodeScreen(with: now, for: pane)
                } else if let id = item.panel {
                    self.fragments.redrawCode(id, with: now)
                }
            }
        }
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

    /// The code pane drawing `pane`: the tab's code screen, or a code panel.
    func codePaneView(for pane: PaneViewModel) -> CodePaneView? {
        if let codeScreen, codeScreen.pane === pane { return codeScreenView }
        return fragments.panel(holding: pane).flatMap { fragments.codePane($0) }
    }

    /// Hands every code pane of this tab the annotations on its module's code,
    /// from whatever dump they were made on: a note is about the code, and
    /// the same module's code is the same wherever it is.
    func applyCodeNotes() {
        let annotations = AgentAnnotationTools.current?.all() ?? []
        for pane in [codeScreenView].compactMap({ $0 }) + fragments.codePanes {
            let module = pane.manifest.module.sha256.hex
            pane.setNotes(annotations.compactMap { annotation in
                guard let code = annotation.code, code.module == module else { return nil }
                return CodeNote(id: annotation.id, title: annotation.title, note: annotation.note,
                                location: code.location, byPerson: annotation.author == .person)
            })
        }
    }

    /// The code pane that has the keyboard — the tab's code screen or a code
    /// panel in the dock — when one has.
    ///
    /// Failing that, the code in front: a Code panel raised over the dump, or
    /// the tab's own code screen with no panel over it. A click on a link
    /// leaves the keyboard where it was, and ⌘[ must still walk the code the
    /// reader is looking at, not the dump behind it.
    func focusedCodePane() -> CodePaneView? {
        let panes = [codeScreenView].compactMap { $0 } + fragments.codePanes
        if let responder = view.window?.firstResponder as? NSView,
           let focused = panes.first(where: { responder.isDescendant(of: $0) }) {
            return focused
        }
        if let front = fragments.expanded {
            return fragments.codePane(front)
        }
        return codeScreenView
    }

    // MARK: - Drawing the screen

    /// The single-file content of a code screen: the pane's title bar across
    /// the top, then the functions, the code and the bytes. The functions are
    /// the screen: no tool strip, no map, exactly as in the dock.
    func codeScreenContent(_ screen: CodeScreen, in pane: FilePaneView,
                           of paneModel: PaneViewModel) -> NSView {
        paneModel.panelBadge = .code
        if minimapVisibleBeforeCode == nil {
            minimapVisibleBeforeCode = surface.minimap.isPanelVisible
        }
        surface.tools.activate(nil, animated: false, movesWindow: false)
        surface.tools.allowsSelection = false
        surface.minimap.setPanelVisible(false, animated: false)
        let codePane = CodePaneView(manifest: screen.manifest,
                                    artifact: screen.artifact,
                                    moduleBytes: screen.bytes,
                                    hexView: pane)
        codeScreenView = codePane
        codePane.loadModuleDescription(for: screen)
        codePane.showDependencies(of: screen, in: paneModel)
        codePane.readChipRead(of: paneModel)
        followCodeStore()
        wireCodeScreen(codePane, to: paneModel, owner: self) { [weak self, weak paneModel] range in
            guard let paneModel else { return }
            self?.filePaneView(for: paneModel)?
                .revealOffsetCentered(range.lowerBound)
        }
        applyCodeNotes()
        presentCodeScreen(screen, on: codePane)
        codePane.focusSelectedFunction()
        // The file name belongs to the whole window, not to the strip
        // over the bytes: take the pane's title bar out and lay it
        // across the top, as a fragment panel does. The window closes
        // the tab, so the pane's own ✕ would be a second close.
        pane.hidesCloseButton = true
        let header = pane.hoistHeader()
        let container = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        codePane.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(header)
        container.addSubview(codePane)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: container.topAnchor),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            codePane.topAnchor.constraint(equalTo: header.bottomAnchor),
            codePane.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            codePane.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            codePane.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        return container
    }

    /// Puts an ordinary dump's chrome back on a pane that was a code screen:
    /// its own title bar and close button, the tool strip and the map.
    func leaveCodeScreen(in pane: FilePaneView, of paneModel: PaneViewModel) {
        pane.setHeaderAccessory(nil)
        if pane.isHeaderHoisted {
            pane.restoreHeader()
            pane.hidesCloseButton = false
        }
        codeScreenView = nil
        paneModel.panelBadge = nil
        restoreChromeAfterCodeScreen()
    }

    /// A code screen is single-file: while a second pane is up, the tab is an
    /// ordinary comparison and its tools are its own again. The screen is
    /// remembered for the return to one pane.
    func leaveCodeScreenForComparison() {
        captureCodeScreenState()
        codeScreenView = nil
        if let code = codeScreen {
            let view = paneView(for: code.pane)
            if view.isHeaderHoisted {
                view.restoreHeader()
                view.hidesCloseButton = false
            }
        }
        codeScreen?.pane.panelBadge = nil
        restoreChromeAfterCodeScreen()
    }

    private func restoreChromeAfterCodeScreen() {
        surface.tools.allowsSelection = true
        if let wasVisible = minimapVisibleBeforeCode {
            minimapVisibleBeforeCode = nil
            surface.minimap.setPanelVisible(wasVisible, animated: false)
        }
    }
}
