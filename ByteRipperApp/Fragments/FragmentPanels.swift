import ALSplitView
import Cocoa
import CodeAnalysis
import CodeView
import Localization
import ToolModuleKit

/// The tab's fragment panels: the dock's model, the surfaces behind the pills,
/// and the slide that raises one and folds another
/// (`Design/FRAGMENT_PANELS_PLAN.md`).
///
/// It is a component any tab may lay over its content (DK1): it owns the strip
/// with the pills and the area the panels slide in, wires the panels and asks
/// the questions closing one raises, and asks its tab only what is the tab's
/// (`PanelDockTab`).
@MainActor final class FragmentPanels {
    /// A multiplier on every panel animation, for watching one in detail:
    ///
    ///     defaults write dev.maxik.DumpCompare FragmentPanelSlowMotion 8
    ///
    /// Absent or one is the real speed. It exists because these animations say
    /// *where* a panel went, and whether they say it truthfully cannot be read
    /// at a fifth of a second.
    static var slowMotion: Double {
        max(1, UserDefaults.standard.double(forKey: "FragmentPanelSlowMotion"))
    }

    /// How long the flight takes. Long enough to read as one thing arriving
    /// while another leaves, short enough that folding a panel to glance at the
    /// dump behind it is not a wait.
    static var slideDuration: TimeInterval { 0.22 * slowMotion }

    /// How long a panel takes to rise from the dock edge to rest. A little
    /// longer than the fold: the rise is the moment that has to say "this is
    /// laid over the panes", and it covers the whole height of the window.
    static var riseDuration: TimeInterval { 0.3 * slowMotion }

    /// What a panel is made of, beyond its id.
    private final class Entry {
        let id: FragmentDock.PanelID
        let pane: PaneViewModel
        let surface: DocumentSurface
        let paneView: FilePaneView
        var codePane: CodePaneView?
        /// The screen the panel is, not only the view that draws it now. It is
        /// what a panel carries when it leaves for another container.
        var screen: PanelContent.Screen
        let view: FragmentPanelView
        /// Opened from the analysis server's catalogue (`PanelContent`).
        let fromCatalogue: Bool
        /// How many times another analysis was asked for: the last asked is
        /// the one drawn, in whatever order the store answers.
        var redraws = 0

        init(id: FragmentDock.PanelID, pane: PaneViewModel, surface: DocumentSurface,
             paneView: FilePaneView, codePane: CodePaneView?,
             screen: PanelContent.Screen, view: FragmentPanelView, fromCatalogue: Bool) {
            self.id = id
            self.pane = pane
            self.surface = surface
            self.paneView = paneView
            self.codePane = codePane
            self.screen = screen
            self.view = view
            self.fromCatalogue = fromCatalogue
        }
    }

    private(set) var dock = FragmentDock()

    /// The panel being pulled down by hand, whose frame is the gesture's to set
    /// until it is let go.
    private var pulling: FragmentDock.PanelID?

    /// The panels in flight between the dock and the stage. Their frames stand
    /// still while their layers do the moving, so a layout pass must leave them
    /// alone — putting a folding panel back at its folded frame mid-flight is a
    /// jump out of the middle of the animation.
    private var flying: Set<FragmentDock.PanelID> = []
    private var entries: [FragmentDock.PanelID: Entry] = [:]

    private(set) weak var tab: (any PanelDockTab)?
    /// Where the panels slide in: exactly the area of the content the dock lies
    /// over, so a panel never covers what the tab keeps above it, nor the dock.
    private let container = FragmentPanelHost()
    /// The dock along the bottom: one pill per panel.
    let strip = FragmentDockStrip()
    /// Redraws the code the tab and its panels show when it is published again.
    private(set) lazy var codeStore = CodeStoreFollower(dock: self)
    /// How much of the content's spare width the tab's own tool panel is
    /// borrowing right now: the room it opened into instead of pushing the
    /// window's edge out. Kept so the way out mirrors the way in — a panel
    /// gives back what it borrowed before the window gives up anything.
    var borrowedByToolPanel: CGFloat = 0
    /// Along the top while a pane or a file is dragged: let go here, it opens
    /// in a tab of its own.
    let newTabStrip = NewTabDropStrip()
    /// Over the whole tab while a panel is up: a file dragged in opens in a tab
    /// of its own, wherever over the window it is let go (§4.3).
    private(set) lazy var fileZone = AppTabDropZone { [weak self] urls in self?.tab?.openFilesInNewTab(urls) }
    /// Its height, 0 but while a drag is in flight.
    private var newTabStripHeight: NSLayoutConstraint?
    /// What the panels lie over.
    private weak var covered: NSView?
    /// See `guardKeyboard`.
    private var responderWatch: NSKeyValueObservation?
    private weak var lastInPanel: NSView?
    /// Zero until the tab has a panel.
    private var stripHeight: NSLayoutConstraint?

    /// What the question a panel with something to put back asks answers with.
    /// Swappable so the suite does not have to drive a modal.
    var closeConfirm: ((NSAlert) -> NSApplication.ModalResponse)?

    init(tab: any PanelDockTab) {
        self.tab = tab
        container.isHidden = true
        container.onLayout = { [weak self] in self?.layoutPanels() }
        container.onBackgroundClick = { [weak self] in self?.collapse() }
        strip.onSelect = { [weak self] id in self?.toggle(id) }
        // Not straight to `close`: a pill's ✕ has to ask the
        // same question ⌘W does about bytes the parent has not got back.
        strip.onClose = { [weak self] id in self?.askAndClose(id) }
        strip.onTearOff = { [weak self] id in self?.tearOff(id) }
        // The pill carries off the panel's pane exactly as its header does:
        // the same session, so every destination already knows what it is.
        strip.onDrag = { [weak self] id, event, pill in
            self?.entries[id]?.paneView.beginPaneDrag(with: event, from: pill)
        }
        refreshDock()
    }

    // MARK: - In the tab

    /// Lays the dock over `content`, a view already in `area`: the strip along
    /// the bottom of `area`, the New Tab strip along its top, the panels over
    /// exactly what `content` covers. The caller pins the content's sides.
    ///
    /// The strip takes its own height rather than lying over the content: a
    /// dock drawn over a pane's status bar would hide the one line that says
    /// where the caret is.
    func install(in area: NSView, over content: NSView) {
        covered = content
        strip.translatesAutoresizingMaskIntoConstraints = false
        area.addSubview(strip)
        // Over the content, under nothing: added after it, so a panel is drawn
        // on top of what it covers.
        container.translatesAutoresizingMaskIntoConstraints = false
        area.addSubview(container)
        let height = strip.heightAnchor.constraint(equalToConstant: 0)
        stripHeight = height
        wireNewTabStrip()
        newTabStrip.translatesAutoresizingMaskIntoConstraints = false
        area.addSubview(newTabStrip)
        fileZone.takesFiles = dock.expanded != nil
        fileZone.frame = area.bounds
        fileZone.autoresizingMask = [.width, .height]
        area.addSubview(fileZone)
        let newTabHeight = newTabStrip.heightAnchor.constraint(equalToConstant: 0)
        newTabStripHeight = newTabHeight
        NSLayoutConstraint.activate([
            // Above everything, across the whole window: the strip is about the
            // window's tabs, so it spans the minimap as well as the panes.
            newTabStrip.topAnchor.constraint(equalTo: area.topAnchor),
            newTabStrip.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            newTabStrip.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            newTabHeight,
            content.topAnchor.constraint(equalTo: newTabStrip.bottomAnchor),
            content.bottomAnchor.constraint(equalTo: strip.topAnchor),
            strip.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            strip.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            height,
            container.topAnchor.constraint(equalTo: content.topAnchor),
            container.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
    }

    /// Opens the strip for a drag's lifetime, or closes it when the drag is over.
    ///
    /// Never in the empty mode: a window holding nothing has no reason to send a
    /// file somewhere else.
    ///
    /// The panes move down to make room rather than being covered, so the bands
    /// keep describing the dump they are drawn over — an overlay left them
    /// offset from the content by the strip's height, and hid the pane headers
    /// besides.
    func setNewTabStripVisible(_ visible: Bool, forPane isPane: Bool = false) {
        let wanted = visible && tab?.offersNewTab == true
        guard let stripHeight = newTabStripHeight else { return }
        let target: CGFloat = wanted ? NewTabDropStrip.height : 0
        guard stripHeight.constant != target else { return }
        newTabStrip.setDragActive(wanted, forPane: isPane)
        NSAnimationContext.runAnimationGroup { context in
            // Slightly quicker on the way out than in. It cannot beat a
            // cancelled drag's pill home — `endedAt` only arrives once the
            // pill has landed — so this is about the panes not dawdling once
            // the drag is over, nothing more.
            context.duration = wanted ? 0.12 : 0.10
            context.allowsImplicitAnimation = true
            stripHeight.animator().constant = target
            newTabStrip.superview?.layoutSubtreeIfNeeded()
        }
    }

    /// The height the New Tab strip is at or on its way to, for a test.
    var newTabStripTargetHeight: CGFloat { newTabStripHeight?.constant ?? 0 }

    private func wireNewTabStrip() {
        newTabStrip.onDropFiles = { [weak self] urls in self?.tab?.openFilesInNewTab(urls) }
        newTabStrip.onCopyModifierChanged = { [weak self] copying in
            self?.tab?.setPaneDragCopyingEverywhere(copying)
        }
        newTabStrip.onFileDragPresence = { [weak self] presence in
            self?.tab?.fileDragPresenceChanged(presence)
        }
        newTabStrip.onPaneDropped = { [weak self] paneID, copying in
            self?.tab?.tearOffPaneToNewTab(draggedPaneID: paneID, copying: copying)
        }
    }

    /// Puts the dock at the height it is about to have and lays the tab out
    /// now, before a panel is placed or flown.
    ///
    /// The first panel of a tab is raised while the dock is still growing from
    /// nothing, so the stage it was measured against was a dock taller than the
    /// one it ended up on and the panel sat a dock's height too high. The dock
    /// arrives first, with its pill, and only then does the panel fly out of
    /// it — which is also the order the flight tells a story in.
    private func settleStrip() {
        guard let stripHeight else { return }
        let target: CGFloat = isEmpty ? 0 : FragmentDockStrip.height
        guard stripHeight.constant != target else { return }
        stripHeight.constant = target
        strip.superview?.layoutSubtreeIfNeeded()
    }

    /// Gives the dock its height, or takes it away when the last panel closes.
    /// A change made without animation sets the height at once.
    private func setStripVisible(_ visible: Bool, animated: Bool) {
        guard let stripHeight else { return }
        let target: CGFloat = visible ? FragmentDockStrip.height : 0
        guard stripHeight.constant != target else { return }
        guard animated else {
            stripHeight.constant = target
            strip.superview?.layoutSubtreeIfNeeded()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = visible ? 0.12 : 0.10
            context.allowsImplicitAnimation = true
            stripHeight.animator().constant = target
            strip.superview?.layoutSubtreeIfNeeded()
        }
    }

    /// The view of a panel's pane: the dock builds it with the panel and lets
    /// go of it with the panel.
    func paneView(holding pane: PaneViewModel) -> FilePaneView? {
        dock.panels.lazy.compactMap { self.entries[$0] }.first { $0.pane === pane }?.paneView
    }

    private func makePaneView(for pane: PaneViewModel) -> FilePaneView {
        let view = FilePaneView(viewModel: pane)
        view.onDragSessionChanged = { [weak self, weak pane] active in
            self?.tab?.panelDragChanged(active ? pane?.dragID : nil)
        }
        // A panel's pill is named after its pane and marked when the parent has
        // not got its bytes back, so it follows the very signal the header does.
        view.onHeaderChanged = { [weak self] in self?.refreshDock() }
        // Containment is what makes the results panel's appear and disappear
        // callbacks fire; where its view stands is the pane's business.
        tab?.addChild(view.searchResults)
        return view
    }

    /// Moves a panel out into a tab beside this one: the menu's form of dragging
    /// it onto the New Tab strip, and the only form a folded panel has, since a
    /// pill has no header to drag.
    func tearOff(_ id: FragmentDock.PanelID) {
        tab?.putPanelInNewTab { release(id) }
    }

    /// The panel that has just been raised takes the keyboard; with none up it
    /// goes back to what the dock lies over.
    ///
    /// Without this the dump behind a panel kept the first responder: every
    /// keystroke, every arrow, everything ⌘Z means went into the file the
    /// reader could not see.
    private func focusChanged() {
        guardKeyboard()
        if let up = dock.expanded, let entry = entries[up] {
            entry.paneView.focusHexView()
        } else {
            tab?.takeKeyboardBack()
        }
        // The minimap button reads the map in front, which has just changed.
        tab?.revalidateToolbar()
    }

    /// While a panel is up, what it covers does not have the keyboard (DK5):
    /// Tab walks the window's whole key loop, the covered views in it, and the
    /// loop has no notion of one view lying over another. So the window is
    /// watched, and a covered view that gets the keyboard hands it back to
    /// the panel.
    private func guardKeyboard() {
        guard dock.expanded != nil, let window = container.window else {
            responderWatch = nil
            lastInPanel = nil
            return
        }
        guard responderWatch == nil else { return }
        responderWatch = window.observe(\.firstResponder) { [weak self] _, _ in
            // Tab past the panel's last control starts the panel over, as Tab
            // does in a window; anything else goes back to where it was.
            let byTab = MainActor.assumeIsolated {
                guard let event = NSApp.currentEvent, event.type == .keyDown else { return false }
                return event.keyCode == 48
            }
            // After the change is made: it is not to be changed from inside it.
            // By the run loop, not the main queue, which stands still while
            // one of its own blocks runs a loop — a modal alert's.
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated { self?.returnKeyboard(byTab: byTab) }
            }
        }
    }

    private func returnKeyboard(byTab: Bool) {
        guard let up = dock.expanded, let entry = entries[up], let window = container.window,
              let holder = Self.keyboardView(of: window) else { return }
        if holder.isDescendant(of: entry.view) {
            lastInPanel = holder
        } else if let covered, holder.isDescendant(of: covered) {
            if !byTab, let lastInPanel, lastInPanel.isDescendant(of: entry.view) {
                window.makeFirstResponder(lastInPanel)
            } else {
                entry.paneView.focusHexView()
            }
        }
    }

    /// The view with the keyboard; for a field being typed in, the field.
    private static func keyboardView(of window: NSWindow) -> NSView? {
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
            return editor.delegate as? NSView
        }
        return window.firstResponder as? NSView
    }

    // MARK: - What is open

    var isEmpty: Bool { dock.isEmpty }
    var count: Int { dock.count }
    var expanded: FragmentDock.PanelID? { dock.expanded }

    /// The pane behind a pill — what the commands aimed at the front surface
    /// act on, and what the suite reads.
    func pane(_ id: FragmentDock.PanelID) -> PaneViewModel? { entries[id]?.pane }
    func surface(_ id: FragmentDock.PanelID) -> DocumentSurface? { entries[id]?.surface }
    func panelView(_ id: FragmentDock.PanelID) -> FragmentPanelView? { entries[id]?.view }
    /// The code pane a code panel carries, nil for any other part.
    func codePane(_ id: FragmentDock.PanelID) -> CodePaneView? { entries[id]?.codePane }
    /// Every code pane the dock holds, for the commands that ask which one
    /// has the keyboard.
    var codePanes: [CodePaneView] { dock.panels.compactMap { entries[$0]?.codePane } }
    /// The code pane of the panel that is up, if that panel is a code screen.
    var frontCodePane: CodePaneView? { dock.expanded.flatMap { entries[$0]?.codePane } }

    /// The panel `pane` belongs to, or nil for one of the tab's own panes.
    func panel(holding pane: PaneViewModel) -> FragmentDock.PanelID? {
        dock.panels.first { entries[$0]?.pane === pane }
    }

    /// The panels whose way back leads to `pane` — the parts taken out of it.
    /// What closing it would strand.
    func panelsLinked(to pane: PaneViewModel) -> [FragmentDock.PanelID] {
        dock.panels.filter { entries[$0]?.pane.origin?.parent === pane }
    }

    /// The surface of the panel holding `pane`, or nil when `pane` is not a
    /// part this dock has open — which is the answer for the tab's own panes.
    func surface(holding pane: PaneViewModel) -> DocumentSurface? {
        for id in dock.panels where entries[id]?.pane === pane {
            return entries[id]?.surface
        }
        return nil
    }

    /// The surface of the panel that is up, if one is — the surface the front
    /// of the window belongs to.
    var frontSurface: DocumentSurface? { dock.expanded.flatMap { entries[$0]?.surface } }
    /// The pane of the panel that is up, if one is.
    var frontPane: PaneViewModel? { dock.expanded.flatMap { entries[$0]?.pane } }
    /// Whether the panel that is up is a code screen. Its function list is the
    /// screen's own structure, so there is no room for a tool-module panel.
    var frontIsCode: Bool {
        guard let id = dock.expanded, let entry = entries[id] else { return false }
        return entry.codePane != nil
    }

    // MARK: - Opening

    /// Opens `bytes` as a panel of its own and raises it.
    ///
    /// What the part *is* — a zone, a decompressed body, the link back to the
    /// parent — is decided by whoever asked for it; this makes the document and
    /// puts it on screen.
    @discardableResult
    func open(_ bytes: [UInt8], named name: String, origin: DocumentOrigin? = nil,
              animated: Bool = true) -> FragmentDock.PanelID? {
        open(bytes, named: name, origin: origin, code: nil, animated: animated)
    }

    func open(_ bytes: [UInt8], named name: String, origin: DocumentOrigin? = nil,
              code: CodeScreen?, readOnly: Bool = false, animated: Bool = true) -> FragmentDock.PanelID? {
        let pane = PaneViewModel()
        pane.openBytes(bytes, named: name, origin: origin, readOnly: readOnly)
        guard let code else { return adopt(pane, animated: animated) }
        // The bytes being opened are the panel's own: keep the analysis and
        // the reader's place, but lay them over these bytes.
        return adopt(pane,
                     screen: .code(CodeScreen(manifest: code.manifest,
                                              artifact: code.artifact,
                                              bytes: Data(bytes),
                                              selectedFunction: code.selectedFunction,
                                              selectedInstruction: code.selectedInstruction,
                                              place: code.place,
                                              showsC: code.showsC,
                                              topLines: code.topLines,
                                              dependencies: code.dependencies,
                                              newMarks: code.newMarks,
                                              comparisons: code.comparisons,
                                              openCalls: code.openCalls,
                                              search: code.search)),
                     animated: animated)
    }

    /// Opens a module's bytes with the code pane beside them — the panel
    /// `Open with Code` asks for (`Design/CODE_PANEL_PLAN.md`). The bytes are
    /// the same part a body would open; the analysis is read-only and the code
    /// pane is the additional view.
    @discardableResult
    func openCode(_ bytes: [UInt8], named name: String, origin: DocumentOrigin,
                  manifest: AnalysisManifest, artifact: CodeArtifact,
                  dependencies: DependencyOutline? = nil,
                  at location: CodeLocation? = nil,
                  animated: Bool = true) -> FragmentDock.PanelID? {
        // A place to open at is the screen's first function and instruction,
        // as a restored screen's would be.
        let place = location.map { artifact.indices(of: $0) }
        return open(bytes, named: name, origin: origin,
                    code: CodeScreen(manifest: manifest, artifact: artifact, bytes: Data(bytes),
                                     selectedFunction: place?.function,
                                     selectedInstruction: place?.line,
                                     place: location,
                                     dependencies: dependencies),
                    animated: animated)
    }

    /// A module's code with no dump behind it (DK4, DK7): its panel raised where
    /// the reader left it, or opened.
    @discardableResult
    func openCode(of opening: CatalogModuleOpening, animated: Bool = true) -> FragmentDock.PanelID? {
        if let open = codePanel(module: opening.manifest.module.sha256, over: nil) {
            expand(open, animated: animated)
            return open
        }
        let pane = PaneViewModel()
        pane.openBytes([UInt8](opening.bytes), named: opening.name, readOnly: true)
        return adopt(pane, screen: .code(CodeScreen(manifest: opening.manifest, artifact: opening.artifact,
                                                    bytes: opening.bytes)),
                     fromCatalogue: true, animated: animated)
    }

    /// A panel of the catalogue the session brings back: `screen`, or the bytes
    /// alone when its analysis is gone, with its marks — up or as a pill
    /// (DK11). Its keyboard, and whatever is up, are left alone for a pill.
    @discardableResult
    func reopen(module bytes: Data, named name: String, screen: CodeScreen?, marks: [Bookmark],
                raising: Bool) -> FragmentDock.PanelID? {
        let pane = PaneViewModel()
        pane.openBytes([UInt8](bytes), named: name, readOnly: true)
        return adopt(pane, screen: screen.map { .code($0) } ?? .bytes, fromCatalogue: true, marks: marks,
                     raising: raising, animated: false)
    }

    /// The Code panel of module `module` opened over `parent`, when one is; nil
    /// for the panel of a module that was never a part of anything.
    func codePanel(module: SHA256Digest, over parent: PaneViewModel?) -> FragmentDock.PanelID? {
        dock.panels.first { id in
            guard let entry = entries[id], case .code(let screen) = entry.screen else { return false }
            guard screen.manifest.module.sha256 == module else { return false }
            guard let parent else { return entry.pane.origin == nil }
            return entry.pane.origin?.parent === parent
        }
    }

    /// Takes a pane that already exists as a panel of its own and raises it —
    /// the other half of `release`, and what a panel dragged back in from
    /// somewhere else will arrive through.
    @discardableResult
    func adopt(_ pane: PaneViewModel, animated: Bool = true) -> FragmentDock.PanelID? {
        adopt(pane, screen: .bytes, animated: animated)
    }

    func adopt(_ pane: PaneViewModel, screen: PanelContent.Screen, fromCatalogue: Bool = false,
               marks: [Bookmark] = [], raising: Bool = true, animated: Bool) -> FragmentDock.PanelID? {
        guard let tab else { return nil }
        pane.bookmarks = bookmarkSpace(for: pane, in: tab)
        // Before the views are made, so they draw them from the start: a
        // seeded store reports nothing.
        if !marks.isEmpty { pane.bookmarks?.store.seed(marks) }
        pane.panelBadge = screen.isCode ? .code : nil
        let surface = DocumentSurface(host: tab)
        // The panel's tool-module reads the part, not whatever the tab's active
        // pane is — the panel is a surface with exactly one pane.
        surface.pinnedPane = pane
        // The panel's side margins come out of its tool panel, not its dump.
        surface.toolPanelWidthAllowance = FragmentPanelLayout.sideInset * 2
        tab.addChild(surface)
        let paneView = makePaneView(for: pane)
        let codePane: CodePaneView?
        if case .code(let code) = screen {
            codePane = CodePaneView(manifest: code.manifest, artifact: code.artifact,
                                    moduleBytes: code.bytes, hexView: paneView)
            codePane?.showDependencies(of: code, in: pane)
            codePane?.readChipRead(of: pane)
        } else {
            codePane = nil
        }
        if let codePane {
            if case .code(let code) = screen { codePane.loadModuleDescription(for: code) } else {
                codePane.loadModuleDescription()
            }
            // The code screen is its own surface: no tool strip, no minimap —
            // the functions and the code are the screen.
            surface.tools.activate(nil, animated: false, movesWindow: false)
            surface.tools.allowsSelection = false
            surface.minimap.setPanelVisible(false, animated: false)
            surface.setContent(codePane)
        } else {
            prepareMinimap(of: surface, pane: pane, paneView: paneView)
            surface.setContent(paneView)
        }
        // The panel's own Find bar, over its content, parked hidden until ⌘F
        // in the panel (§11). It folds into the pill with the panel.
        surface.find.park()
        // A panel's bar starts with the case rule of the bar it was taken out
        // under: the parent's panel, or the tab's for a part of File A or B.
        if let parent = pane.origin?.parent {
            surface.find.caseSensitive = self.surface(holding: parent)?.find.caseSensitive ?? tab.findIsCaseSensitive
        }
        // The pane's title bar goes across the whole panel, over the tool and
        // the map as well as the dump.
        let view = FragmentPanelView(header: paneView.hoistHeader(), content: surface.view)
        let opened = dock.open(raising: raising)
        // Laid out at the size it will have, so its screen comes to its place.
        if !raising { view.frame = FragmentPanelView.restingFrame(in: container) }
        entries[opened.id] = Entry(id: opened.id, pane: pane, surface: surface,
                                   paneView: paneView, codePane: codePane,
                                   screen: screen, view: view, fromCatalogue: fromCatalogue)
        // After the id exists: the ✕ closes *this* panel, and the tool that
        // hears about an edit is this surface's.
        wirePaneView(paneView, for: pane, panel: opened.id, surface: surface, tab: tab)
        if let codePane {
            // The code pane and the part's hex view are two views of one
            // selection: an instruction selects its bytes, a byte selection
            // shows the instruction that holds it.
            wireCodeScreen(codePane, to: pane, owner: tab) { [weak paneView] range in
                paneView?.revealOffsetCentered(range.lowerBound)
            }
            if case .code(let code) = screen { presentCodeScreen(code, on: codePane) }
            tab.applyCodeNotes()
            codeStore.follow()
            codePane.focusSelectedFunction()
        }
        // The tool panel's header is a handle too, when the panel has one open.
        surface.tools.panel.onHeaderPulledDown = { [weak self] event in
            self?.beginPullDown(opened.id, from: event)
        }
        // The first showing slides up from below; every later raise grows out
        // of the pill, which by then is what says where the panel lives.
        apply(opened.transition, animated: animated, risesFromBelow: true)
        return opened.id
    }

    /// Where a part's marks live: the window's list, at the part's own offsets
    /// (§20.7).
    ///
    /// The list is shared, so a mark made in the dump shows in the panel at the
    /// offset the part has it at, and one made in the panel shows in the dump at
    /// the offset the file has it at. The offset is the parent's own plus the
    /// part's within it, which is what makes a part opened out of a part come
    /// out right without this having to know how deep it is.
    ///
    /// Nil — no marks at all — for a decompressed body, and for anything opened
    /// out of one: its bytes are not the file's bytes, so the file's offsets do
    /// not reach them and a mark in either place would mean nothing in the
    /// other.
    private func bookmarkSpace(for pane: PaneViewModel,
                               in tab: any PanelDockTab) -> BookmarkSpace? {
        guard let origin = pane.origin else {
            // Not a part of anything: it reads the window's list as the dump
            // does, at the dump's own offsets — or a list of its own in a tab
            // that has none.
            return BookmarkSpace(store: tab.panelBookmarks ?? ownStore(in: tab))
        }
        guard origin.codec.keepsOffsets, let parent = origin.parent?.bookmarks else { return nil }
        return BookmarkSpace(store: parent.store,
                             origin: parent.origin + origin.sourceRange.lowerBound)
    }

    /// The list of a panel in a tab that has none: nobody but the dock is
    /// there to pass its changes on.
    private func ownStore(in tab: any PanelDockTab) -> BookmarkStore {
        let store = BookmarkStore()
        store.onChange = { [weak self, weak tab, weak store] row in
            self?.bookmarksChanged(atStoreRow: row, in: store)
            tab?.dialogs.dismissEditPopoverIfItsMarkIsGone(storeRow: row)
            tab?.dialogs.openGoToForm?.reloadBookmarks()
        }
        return store
    }

    /// A mark changed in the list the panels share: every panel the row falls
    /// in repaints it at its own offset, and its map's margin follows (§20.7).
    ///
    /// The tab's own two panes are told by the window; this is the rest of the
    /// same fan-out, and it runs per panel because each has its own offset into
    /// the one list.
    ///
    /// `store` is the list of one panel of its own, when it is that one.
    func bookmarksChanged(atStoreRow row: UInt64, in store: BookmarkStore? = nil) {
        for id in dock.panels {
            guard let entry = entries[id], let space = entry.pane.bookmarks,
                  store == nil || space.store === store,
                  let local = space.localRow(forStoreRow: row) else { continue }
            entry.pane.onBookmarksChanged?(local)
            entry.surface.minimap.syncBookmarks()
        }
    }

    // MARK: - Raising and folding

    /// The pill's own click: the panel that is up folds, any other rises.
    func toggle(_ id: FragmentDock.PanelID, animated: Bool = true) {
        if dock.expanded == id {
            collapse(animated: animated)
        } else {
            expand(id, animated: animated)
        }
    }

    /// Raises `id`, folding whatever was up.
    ///
    /// Switching from one panel to another is not animated, however it is
    /// asked for — a pill clicked, or an update sending the reader to the panel
    /// it landed in. The flight of a panel says where it went; between two
    /// panels there is nowhere to go, and watching one fall into its pill so
    /// the next can climb out of its own is a wait in the middle of a glance.
    /// The flights that say something stay: a panel arriving, a panel folding
    /// to show the dump, a pull let go of.
    func expand(_ id: FragmentDock.PanelID, animated: Bool = true) {
        let switching = dock.expanded != nil && dock.expanded != id
        apply(dock.expand(id), animated: animated && !switching)
    }

    /// Folds whatever is up. What Esc does, and what the dump behind is for.
    func collapse(animated: Bool = true) {
        apply(dock.collapse(), animated: animated)
    }

    /// Takes a panel out of the dock and lets go of everything behind it.
    ///
    /// The caller has already asked whatever had to be asked — unsaved edits,
    /// bytes not yet put back. This is the act, not the question.
    func close(_ id: FragmentDock.PanelID, animated: Bool = true) {
        if let entry = entries[id], entry.codePane != nil {
            entry.pane.clearCodeRange()
        }
        apply(dock.remove(id), animated: animated, closesDocument: true)
    }

    /// The panel whose pane is being dragged, or nil when the drag is not one
    /// of this dock's.
    func panel(withDragID dragID: UUID) -> FragmentDock.PanelID? {
        dock.panels.first { entries[$0]?.pane.dragID == dragID }
    }

    /// The code screen a panel holds, if that is what it is.
    /// The analysis each code panel is drawn from, panel by panel.
    var codeManifests: [(FragmentDock.PanelID, AnalysisManifest)] {
        dock.panels.compactMap { id in
            guard let entry = entries[id], case .code(let screen) = entry.screen else { return nil }
            return (id, screen.manifest)
        }
    }

    /// A code panel drawn again from `manifest` — its analysis published
    /// again — where the reader was, with the same back and forward.
    func redrawCode(_ id: FragmentDock.PanelID, with manifest: AnalysisManifest) {
        drawAnalysis(id, manifest: manifest)
    }

    func codeScreen(holding pane: PaneViewModel) -> CodeScreen? {
        guard let id = panel(holding: pane) else { return nil }
        return content(id)?.code
    }

    /// Lets go of a panel without closing its document: what tearing one off
    /// into a tab of its own leaves behind. The pane is handed back so the
    /// caller can put it somewhere, with everything it carries — its edits, its
    /// undo, and the link to the parent, which is the pane's own property and
    /// so travels with it.
    ///
    /// Its screen goes with it. A code panel that moves to another container is
    /// still a code panel, not a plain part; `PanelContent` is what knows the
    /// difference.
    ///
    /// Its marks come too, as a copy at the part's own offsets: what the panel
    /// showed is what the tab will show, and the tab is about those bytes, so
    /// its list is in their offsets rather than the parent file's (§20.7). A
    /// panel with no list of its own — a decompressed body — brings none. The
    /// pane itself leaves without one, because it is about to be given its new
    /// home's.
    func release(_ id: FragmentDock.PanelID,
                 animated: Bool = true) -> PanelContent? {
        guard let entry = entries[id] else { return nil }
        let marks = entry.pane.bookmarks?.bookmarks ?? []
        entry.pane.bookmarks = nil
        let content = PanelContent(pane: entry.pane, bookmarks: marks, screen: screen(of: entry),
                                   fromCatalogue: entry.fromCatalogue)
        apply(dock.remove(id), animated: animated)
        return content
    }

    /// What the panel is, without taking it out of the dock — the read side of
    /// `release`, for a copy that a panel hands to another container while it
    /// stays where it is.
    func content(_ id: FragmentDock.PanelID) -> PanelContent? {
        guard let entry = entries[id] else { return nil }
        return PanelContent(pane: entry.pane,
                            bookmarks: entry.pane.bookmarks?.bookmarks ?? [],
                            screen: screen(of: entry), fromCatalogue: entry.fromCatalogue)
    }

    /// Turns a part already open in the dock back into the code screen a
    /// workspace says it was, keeping the pane that was restored.
    @discardableResult
    func reopenAsCode(_ id: FragmentDock.PanelID, screen: CodeScreen,
                      animated: Bool = false) -> FragmentDock.PanelID? {
        guard let content = release(id, animated: animated) else { return nil }
        return adopt(content.pane, screen: .code(screen), animated: animated)
    }

    /// An analysis of the same module the panel is to show: read its
    /// artifact, then draw it in the panel already open. The dock does not
    /// grow or move — this is a screen changing its reading, not a panel
    /// arriving.
    private func drawAnalysis(_ id: FragmentDock.PanelID, manifest: AnalysisManifest) {
        guard let asked = entries[id], asked.codePane != nil else { return }
        asked.redraws += 1
        let request = asked.redraws
        Task { @MainActor [weak self] in
            let read = await CodeAnalysisStore.analysisCode(for: manifest)
            // The panel as it stands now, not as it stood when the store was
            // asked: the reader went on meanwhile. It may have closed, or have
            // been asked for a later analysis.
            guard let self, let entry = self.entries[id], entry.redraws == request,
                  let view = entry.codePane else { return }
            let artifact: CodeArtifact
            switch read {
            case let .success(code):
                artifact = code
            case let .failure(error):
                view.recipeLoadFailed(problem: CodeAnalysisLocation.analysisProblem(
                    error, onServer: CodeAnalysisLocation.shared.remote != nil))
                return
            }
            guard case .code(let screen) = self.screen(of: entry) else { return }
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
            self.replaceCodeScreen(id, with: next)
            view.adoptHistory(history)
        }
    }

    /// Puts a different code reading in the panel's code pane. Only the data
    /// changes: the pane, its tab, its search, the dump beside it, the dock
    /// and the panel's place stay where they are.
    private func replaceCodeScreen(_ id: FragmentDock.PanelID, with screen: CodeScreen) {
        guard let entry = entries[id], let codePane = entry.codePane else { return }
        let previous = codePane.artifact
        let shown = entry.screen
        codePane.adoptReading(manifest: screen.manifest,
                              model: CodeModel(artifact: screen.artifact, moduleBytes: screen.bytes))
        codePane.loadModuleDescription()
        tab?.applyCodeNotes()
        // A later revision of the same reading: the functions it changed wear
        // New until opened. Another recipe is a different reading.
        var previousRevision: (revision: Int, artifact: CodeArtifact)?
        if case .code(let before) = shown,
           before.manifest.recipe.id == screen.manifest.recipe.id,
           let was = before.manifest.reading?.rev,
           let now = screen.manifest.reading?.rev, now > was {
            codePane.markRevisionChange(from: previous, revision: was)
            previousRevision = (was, previous)
        }
        // The rest of the seam — the selection, the notes, the dump — is the
        // pane's and stays joined; the store's half is the reading's.
        wireCodeRevisions(codePane, previous: previousRevision)
        entry.screen = .code(screen)
        presentCodeScreen(screen, on: codePane)
        codePane.focusSelectedFunction()
        refreshDock()
    }

    /// The screen as it stands now: a code screen also carries the function,
    /// the instruction and the ASM/C choice it was left on.
    private func screen(of entry: Entry) -> PanelContent.Screen {
        guard case .code(var code) = entry.screen else { return entry.screen }
        code.selectedFunction = entry.codePane?.selectedFunctionIndex
        code.selectedInstruction = entry.codePane?.selectedInstructionIndex
        code.place = entry.codePane?.selectedLocation
        code.showsC = entry.codePane?.showsDecompiledC ?? false
        code.topLines = entry.codePane?.topLinePositions ?? code.topLines
        code.newMarks = entry.codePane?.newMarks ?? code.newMarks
        code.comparisons = entry.codePane?.keptComparisons ?? code.comparisons
        code.openCalls = entry.codePane?.openCallEntries ?? code.openCalls
        code.search = entry.codePane.map(\.searchTabState) ?? code.search
        code.dependencies = entry.codePane?.dependencies ?? code.dependencies
        return .code(code)
    }

    // MARK: - Pulling the panel down

    /// How long a spring back takes. Shorter than the flight: nothing changed,
    /// so the panel should look like it never left.
    static var springBackDuration: TimeInterval { 0.2 * slowMotion }

    /// The panel's header has been pulled down: it follows the pointer until
    /// the button comes up, and then either springs back or carries on into its
    /// pill (`Design/FRAGMENT_PANELS_PLAN.md`).
    ///
    /// The pointer is tracked here rather than through the responder chain
    /// because the gesture belongs to the panel while it lasts: the header it
    /// started on is scrolling away under the hand.
    func beginPullDown(_ id: FragmentDock.PanelID, from event: NSEvent) {
        guard dock.expanded == id, let entry = entries[id],
              let window = entry.view.window else { return }
        let start = event.locationInWindow.y
        // Where the hand last was and which way it went — measured over the
        // movement itself rather than over a window of time, so a nudge
        // followed by a pause is still a nudge. How fast it went is the other
        // question, and that one is asked of the last tenth of a second
        // (`PullDown.flickWindow`).
        var anchor = start
        var movement = PullDown.Movement()
        var samples = [PullDown.Sample(y: start, time: event.timestamp)]

        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp],
                           timeout: .greatestFiniteMagnitude, mode: .eventTracking) { tracked, stop in
            guard let tracked else { stop.pointee = true; return }
            let y = tracked.locationInWindow.y
            samples.append(PullDown.Sample(y: y, time: tracked.timestamp))
            samples.removeAll { $0.time < tracked.timestamp - PullDown.flickWindow * 2 }
            if let direction = PullDown.Direction.of(offset: y - anchor) {
                movement.direction = direction
                anchor = y
            }
            let recent = PullDown.recentTravel(samples, direction: movement.direction)
            movement.distance = recent.distance
            movement.speed = recent.speed
            switch tracked.type {
            case .leftMouseDragged:
                self.pullPanel(id, by: y - start)
            default:
                stop.pointee = true
                self.endPull(id, movement: movement)
            }
        }
    }

    /// Puts the panel where the hand has it, `offset` from where it was
    /// grabbed (negative is down).
    ///
    /// Internal because the gesture runs a nested tracking loop, which a test
    /// cannot enter: driving the pull through these two is how the suite gets
    /// at it.
    func pullPanel(_ id: FragmentDock.PanelID, by offset: CGFloat) {
        guard dock.expanded == id, let entry = entries[id] else { return }
        pulling = id
        var frame = FragmentPanelView.restingFrame(in: container)
        frame.origin.y = PullDown.position(restingY: frame.origin.y, offset: offset)
        entry.view.frame = frame
    }

    /// Lets the pull go, `movement` being what the hand last did.
    func endPull(_ id: FragmentDock.PanelID, movement: PullDown.Movement) {
        guard pulling == id, let entry = entries[id] else { return }
        pulling = nil
        let resting = FragmentPanelView.restingFrame(in: container)
        finishPullDown(id, entry: entry, resting: resting,
                       travelled: resting.origin.y - entry.view.frame.origin.y,
                       movement: movement)
    }

    private func finishPullDown(_ id: FragmentDock.PanelID, entry: Entry, resting: NSRect,
                                travelled: CGFloat, movement: PullDown.Movement) {
        switch PullDown.outcome(travelled: travelled, height: resting.height,
                                movement: movement) {
        case .springBack:
            move(entry.view, to: resting, animated: true, duration: Self.springBackDuration)
        case .collapse:
            // From wherever the hand left it, so the rest of the way takes the
            // rest of the time: a panel already most of the way down must not
            // dawdle through a full slide.
            let remaining = max(0, resting.height - travelled)
            let share = resting.height > 0 ? remaining / resting.height : 1
            let duration = max(0.1, Self.slideDuration * Double(share))
            // At the hand's own speed: the fold carries the throw on rather
            // than starting a movement of its own.
            apply(dock.collapse(), animated: true, duration: duration,
                  throwSpeed: movement.direction == .down ? movement.speed : nil)
        }
    }

    // MARK: - Running a transition

    private func apply(_ transition: FragmentDock.Transition, animated: Bool,
                       duration: TimeInterval? = nil, closesDocument: Bool = false,
                       risesFromBelow: Bool = false, throwSpeed: CGFloat? = nil) {
        // In flight from this moment, before anything below can run a layout
        // pass — asking where the pill is lays the window out, and so does
        // refreshing the dock. A pass that ran first found the panel no longer
        // up and put it at its folded frame under the dock, so the fold
        // started from where it was meant to end and the panel just vanished.
        if animated, let folding = transition.folding { flying.insert(folding) }
        // Where a folding panel is flying to, read before the dock is brought
        // in line: a panel that is closing takes its pill with it.
        let foldTarget = transition.folding.flatMap { pillRect(for: $0) }
        // And the dock first, so a panel that has just been opened has a pill
        // to grow out of — at its full height and laid out, so the stage the
        // panel is measured against is the one it will stand on.
        refreshDock(animated: animated)
        if transition.raising != nil {
            settleStrip()
            // A panel coming up is what the reader is to look at: the large
            // view of a row's details, standing over the window, folds.
            NotificationCenter.default.post(name: .fragmentPanelRaised, object: tab?.view.window)
        }
        let span = duration ?? Self.slideDuration
        // The scrim follows the stage: up while any panel is up, clear once the
        // last one has folded. A switch between two panels leaves it where it
        // is.
        let rising = risesFromBelow && transition.folding == nil
        fileZone.takesFiles = dock.expanded != nil
        container.setScrim(dock.expanded != nil ? 1 : 0,
                           duration: animated ? (rising ? Self.riseDuration : span) : nil)

        let raise: () -> Void = { [weak self] in
            guard let self, let raising = transition.raising,
                  let entry = self.entries[raising], self.dock.expanded == raising else { return }
            self.container.isHidden = false
            let resting = FragmentPanelView.restingFrame(in: self.container)
            if entry.view.superview !== self.container { self.container.addSubview(entry.view) }
            entry.view.frame = resting
            guard animated else { return }
            if risesFromBelow {
                self.flying.insert(raising)
                self.rise(entry.view, duration: duration ?? Self.riseDuration) { [weak self] in
                    self?.flying.remove(raising)
                }
                return
            }
            guard let pill = self.pillRect(for: raising) else { return }
            self.flying.insert(raising)
            self.fly(entry.view, to: pill, duration: span, out: false) { [weak self] in
                self?.flying.remove(raising)
            }
        }

        if let folding = transition.folding, let entry = entries[folding] {
            let land: () -> Void = { [weak self] in
                guard let self else { return }
                self.flying.remove(folding)
                // Unless it has been raised again in the meantime: a pill
                // clicked twice while the flight was still running must not
                // take the panel it just brought back off the stage.
                if self.dock.expanded != folding {
                    entry.view.removeFromSuperview()
                    self.hideContainerIfClear()
                }
                if transition.removed == folding {
                    self.tearDown(entry, closesDocument: closesDocument, animated: animated)
                }
                // One at a time: the panel that is leaving finishes leaving
                // before the next one starts arriving, or the two flights read
                // as one muddle.
                raise()
            }
            if animated, let pill = foldTarget {
                flying.insert(folding)
                fly(entry.view, to: pill, duration: span, out: true,
                    throwSpeed: throwSpeed) { [weak self] in
                    self?.flying.remove(folding)
                    land()
                }
            } else {
                move(entry.view, to: FragmentPanelView.foldedFrame(in: container),
                     animated: animated, duration: duration, completion: land)
            }
        } else {
            raise()
            if let removed = transition.removed, let entry = entries.removeValue(forKey: removed) {
                tearDown(entry, closesDocument: closesDocument, animated: animated)
            }
        }

        invalidateCursors()
        // The panel in front takes the keyboard; folding the last one gives it
        // back to the dump. Without it the file behind kept the caret.
        focusChanged()
    }

    /// Lets go of everything behind a panel that has left the dock.
    private func tearDown(_ entry: Entry, closesDocument: Bool, animated: Bool) {
        entries.removeValue(forKey: entry.id)
        entry.view.removeFromSuperview()
        entry.surface.removeFromParent()
        entry.paneView.searchResults.removeFromParent()
        // The panel's own tool-module has nothing left to read: end it the way
        // a pane closing or leaving a tab ends the tab's.
        if closesDocument {
            entry.surface.tools.paneClosed(entry.pane)
        } else {
            entry.surface.tools.paneLeft(entry.pane)
        }
        // A closed panel's document closes with it, and that is what a part
        // opened *out of* this one has to be told: its link goes dead, its
        // header says so, and Update in Parent refuses rather than writing into
        // a document nobody can see. A panel let go of rather than closed keeps
        // its document — it is on its way to a tab of its own.
        if closesDocument { entry.pane.close() }
        refreshDock(animated: animated)
        hideContainerIfClear()
    }

    /// The cursors over the covered panes change with the panel arriving or
    /// leaving, and AppKit only re-asks when told.
    private func invalidateCursors() {
        container.window?.invalidateCursorRects(for: container)
    }

    private func hideContainerIfClear() {
        guard dock.expanded == nil else { return }
        container.isHidden = true
    }

    /// Slides `view` to `frame`.
    ///
    /// The **size** is set at once and only the origin is animated. A panel
    /// does not change shape on its way up — it is the same panel, lower down —
    /// and animating the frame whole made the size animate too: everything
    /// inside it, the surface's split included, spent the slide growing from
    /// nothing, and anything that asked how wide the pane was mid-slide was
    /// told almost zero. Laying the subtree out before the slide starts means
    /// the first frame drawn is already the panel as it will be.
    /// The rectangle a panel folds into: its pill, in the coordinates the panel
    /// itself is placed in. Nil when the dock has no pill for it yet, which is
    /// the moment a panel is being opened — or has one not laid out yet, with
    /// no size: a flight onto that is a transform scaling the panel to zero,
    /// and a label inside it drawn in that state trips AppKit's
    /// "contentsScale != 0" assertion (macOS 15), killing the process.
    private func pillRect(for id: FragmentDock.PanelID) -> NSRect? {
        guard let inStrip = strip.pillFrame(for: id),
              inStrip.width > 0, inStrip.height > 0 else { return nil }
        return container.convert(inStrip, from: strip)
    }

    /// Folds a panel into its pill, or grows it out of one.
    ///
    /// A shrink onto the pill rather than a slide off the bottom, because every
    /// pill in the dock looks like every other and the panel going into one is
    /// the only thing that says which. Done with the layer's transform rather
    /// than the frame: a frame animation re-lays the panel out at every size on
    /// the way, which is a hex grid reflowing sixty times a second to arrive
    /// somewhere nobody will read.
    ///
    /// The host clips, so it stops clipping for the length of the flight —
    /// otherwise the last part of it, the part over the dock, is cut off at the
    /// very moment it is saying where the panel went.
    private func fly(_ view: FragmentPanelView, to pill: NSRect, duration: TimeInterval,
                     out: Bool, throwSpeed: CGFloat? = nil,
                     completion: @escaping () -> Void) {
        let frame = view.frame
        guard frame.width > 0, frame.height > 0, let layer = view.layer else {
            completion()
            return
        }
        let shrunk = CATransform3DMakeAffineTransform(
            PanelLanding.transform(from: frame, on: pill, anchor: layer.anchorPoint))
        let full = CATransform3DIdentity

        container.layer?.masksToBounds = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            if out {
                layer.transform = full
                layer.opacity = 1
            }
            self?.container.layer?.masksToBounds = true
            completion()
        }
        // Both ends written out rather than left to the implicit animation.
        // Setting the starting value and the finishing one in the same turn of
        // the run loop leaves Core Animation interpolating from what is on
        // screen — which is the finishing value, so the panel did not fly at
        // all and the opacity was the only thing moving.
        let flight = CABasicAnimation(keyPath: "transform")
        flight.fromValue = NSValue(caTransform3D: out ? full : shrunk)
        flight.toValue = NSValue(caTransform3D: out ? shrunk : full)
        flight.duration = duration
        let timing = throwSpeed.map {
            Self.throwTiming(speed: $0, travel: frame.maxY - pill.maxY, duration: duration)
        } ?? CAMediaTimingFunction(name: out ? .easeIn : .easeOut)
        flight.timingFunction = timing
        layer.transform = out ? shrunk : full
        layer.add(flight, forKey: "flight")

        // A fade on the way down only, and a shallow one: the panel is landing
        // on a pill, not evaporating, and on the way up a fade would blur the
        // one thing the flight is there to say.
        if out {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0.35
            fade.duration = duration
            fade.timingFunction = throwSpeed == nil ? CAMediaTimingFunction(name: .easeIn) : timing
            layer.opacity = 0.35
            layer.add(fade, forKey: "fade")
        } else {
            layer.opacity = 1
        }
        CATransaction.commit()
    }

    /// Brings a panel up from under the dock edge to where it rests: a slide,
    /// not a growth out of its pill, because what the rise has to say is that
    /// the panel comes from below and lies over the panes — and a sheet that
    /// slides up is how that is said everywhere else.
    ///
    /// The layer's transform does the moving, as in `fly`, so the panel is laid
    /// out once at its resting size and not re-laid out on the way.
    private func rise(_ view: FragmentPanelView, duration: TimeInterval,
                      completion: @escaping () -> Void) {
        let frame = view.frame
        guard frame.height > 0, let layer = view.layer,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            completion()
            return
        }
        let below = CATransform3DMakeTranslation(0, -frame.maxY, 0)
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        let slide = CABasicAnimation(keyPath: "transform")
        slide.fromValue = NSValue(caTransform3D: below)
        slide.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        slide.duration = duration
        // Quick off the mark, settling gently: the panel arrives, it does not
        // bounce.
        slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.25, 1)
        layer.transform = CATransform3DIdentity
        layer.opacity = 1
        layer.add(slide, forKey: "flight")
        CATransaction.commit()
    }

    /// A curve that starts at the speed the hand let go at, for a fold that
    /// carries a throw on.
    ///
    /// An ease-in fold out of a throw starts from rest, and the panel visibly
    /// stopped between the hand and the animation. The first control point's
    /// slope is the starting speed, as a share of the fold per share of its
    /// time: the panel's top edge has `travel` points to cover in `duration`,
    /// and starts covering them at `speed` — or at the fold's own average
    /// speed, whichever is faster. A throw is usually the slower of the two
    /// (1000–1500 points a second against some 4000 for the fold), and
    /// starting at it would be a visible acceleration out of the hand. Then it
    /// eases out onto the pill. Capped so a hard throw is a fast start, not a
    /// curve that overshoots its end.
    static func throwTiming(speed: CGFloat, travel: CGFloat,
                            duration: TimeInterval) -> CAMediaTimingFunction {
        guard travel > 0, duration > 0 else { return CAMediaTimingFunction(name: .linear) }
        let slope = max(1, Float(speed * CGFloat(duration) / travel))
        let x1: Float = 0.25
        return CAMediaTimingFunction(controlPoints: x1, min(x1 * slope, 0.9), 0.6, 1)
    }

    private func move(_ view: NSView, to frame: NSRect, animated: Bool,
                      duration: TimeInterval? = nil, completion: (() -> Void)? = nil) {
        view.setFrameSize(frame.size)
        view.layoutSubtreeIfNeeded()
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            view.setFrameOrigin(frame.origin)
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration ?? Self.slideDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            view.animator().setFrameOrigin(frame.origin)
        } completionHandler: {
            completion?()
        }
    }

    // MARK: - Layout

    /// Re-places the panels after the area they live in has changed size. The
    /// one that is up sits at rest; the folded ones wait below, where a window
    /// resize must not leave them showing.
    private func layoutPanels() {
        for (id, entry) in entries where entry.view.superview === container {
            // Not the one in the hand: a pull sets the panel's frame on every
            // mouse move, and a layout pass that put it back to rest was the
            // panel shaking instead of following.
            guard !flying.contains(id) else { continue }
            guard id != pulling else {
                var frame = FragmentPanelView.restingFrame(in: container)
                frame.origin.y = entry.view.frame.origin.y
                entry.view.frame = frame
                continue
            }
            entry.view.frame = dock.expanded == id
                ? FragmentPanelView.restingFrame(in: container)
                : FragmentPanelView.foldedFrame(in: container)
        }
    }

    // MARK: - The dock's pills

    /// Brings the pills in line with what the panels hold — names, the one that
    /// is up, and which of them have bytes the parent has not got back. The
    /// dock grows or goes with an animation unless the change that called for
    /// it was asked for without one.
    func refreshDock(animated: Bool = true) {
        strip.setItems(dock.panels.compactMap { id in
            guard let entry = entries[id] else { return nil }
            let panel = entry.pane.panelBadge
            let transform = panel == nil ? Self.transform(of: entry.pane) : nil
            return FragmentDockStrip.Item(
                id: id,
                title: entry.pane.status.fileName,
                isUp: dock.expanded == id,
                hasChanges: entry.pane.origin?.hasChanges(in: entry.pane)
                    ?? entry.pane.status.isDirty,
                canTearOff: tab?.canPutPanelsInTabs ?? false,
                transform: panel?.text.text ?? transform?.text,
                transformExplanation: panel?.explanation.text ?? transform?.explanation,
                transformSymbol: panel?.symbolName,
                transformIsTransform: panel?.text.text == nil
                    && entry.pane.origin?.codec.transform != nil
            )
        })
        setStripVisible(!dock.isEmpty, animated: animated)
        // The Tools popup names the tool-module of whatever is in front, so
        // raising or folding a panel changes what it should read.
        tab?.revalidateToolbar()
    }

    /// The codec `pane`'s bytes went through on their way out of the file,
    /// for its pill: its own codec's, or — for a part taken out of a part
    /// that was decompressed or decoded, whose own codec only copies — the
    /// nearest such part's. A node opened out of a decompressed body holds
    /// decompressed bytes as much as the body does.
    static func transform(of pane: PaneViewModel) -> (text: String, explanation: String?)? {
        guard let origin = pane.origin else { return nil }
        if let own = origin.codec.transform {
            return (own.text, origin.codec.badge?.explanation.text)
        }
        var holder = origin.parent
        while let part = holder, let outer = part.origin {
            if let inherited = outer.codec.transform {
                return (inherited.text,
                        L("Part of “%1$@”, whose bytes were converted with %2$@ when taken out of the file.",
                          part.status.fileName, inherited.text))
            }
            holder = outer.parent
        }
        return nil
    }
}
