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
        let fromCatalogue = isCatalogueCode
        let pane = releasePane(at: index)
        return PanelContent(pane: pane, bookmarks: marks, screen: .code(code.screen),
                            fromCatalogue: fromCatalogue)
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

    /// The code pane drawing `pane`: the tab's code screen, or a code panel.
    func codePaneView(for pane: PaneViewModel) -> CodePaneView? {
        if let codeScreen, codeScreen.pane === pane { return codeScreenView }
        return fragments.panel(holding: pane).flatMap { fragments.codePane($0) }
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
        fragments.codeStore.follow()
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

extension MainViewController {
    var ownCodePane: CodePaneView? { codeScreenView }
    var ownCodeScreen: (pane: PaneViewModel, manifest: AnalysisManifest)? {
        guard let codeScreen, codeScreenView != nil else { return nil }
        return (codeScreen.pane, codeScreen.screen.manifest)
    }
    func redrawOwnCode(with manifest: AnalysisManifest, for pane: PaneViewModel) {
        redrawCodeScreen(with: manifest, for: pane)
    }
}
