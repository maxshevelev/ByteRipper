import ALSplitView
import AppPalette
import Cocoa
import CodeAnalysis
import CodeView
import GhidraHost
import HelpUI
import Localization
import ToolModuleCore
import ToolModuleKit
import Workspace

/// The Analysis Server tab's content (`Design/CATALOG.md`, C12): the
/// connection's state with a way to Settings, and the catalogue as a tree on
/// the left — board → firmware → module, and "Unknown" last.
///
/// The tree reads only what it shows. The boards and their firmware come
/// with counts; a firmware's modules, with their names and readiness, when
/// the firmware is opened; what a module is — its summary, its code — when
/// it is chosen (the card) or opened.
// help: window.analysis-server
@MainActor
final class AnalysisServerViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate,
                                          NSMenuDelegate {
    private let location: CodeAnalysisLocation
    /// The panels of code over the catalogue (`Design/FRAGMENT_PANELS_PLAN.md`,
    /// DK7), and what a tab with a dock keeps for them
    /// (`AnalysisServerViewController+Dock.swift`).
    private(set) lazy var fragments = FragmentPanels(tab: self)
    private(set) lazy var dialogs = PaneDialogs(host: self)
    private(set) lazy var history = TabHistory(host: self)
    private(set) lazy var menus = PaneMenus(host: self)
    private(set) lazy var notices = TransientNoticePresenter(host: view)
    /// Set by the app delegate, which owns the windows; nil in a tab made on
    /// its own.
    weak var openDocuments: OpenDocumentRegistry?
    var makeSiblingTab: (() -> MainViewController?)?
    /// The module an Open with Code is reading; the last asked for opens.
    var openingTask: Task<Void, Never>?
    /// That module, until its panel is up: its card shows the load.
    private(set) var openingModule: SHA256Digest?
    var lastAlert: AlertRecord?
    var joinOpenPanel: ((NSOpenPanel) -> URL?)?
    var joinConfirm: ((NSAlert) -> NSApplication.ModalResponse)?
    var updateConfirm: ((NSAlert) -> NSApplication.ModalResponse)?
    var toolOpenPanel: ((NSOpenPanel) -> URL?)?
    var toolSavePanel: ((NSSavePanel) -> URL?)?
    var showSettings: (() -> Void)?

    let stateLabel = NSTextField(labelWithString: "")
    /// Before the words: a green tick while the server answers, a red cross
    /// while it does not; nothing while that is not known yet.
    let stateIcon = NSImageView()
    /// The words' start: after the icon, or at the edge while there is none.
    private lazy var labelAfterIcon = stateLabel.leadingAnchor.constraint(equalTo: stateIcon.trailingAnchor, constant: 5)
    private lazy var labelAtEdge = stateLabel.leadingAnchor.constraint(equalTo: stateLine.leadingAnchor, constant: 8)
    /// The strip the state stands in: a dump pane's header.
    let stateLine = PaneHeaderView()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    let outline = NSOutlineView()
    private let split = ALSplitView()
    private(set) var roots: [CatalogTreeNode] = []
    /// The server `roots` were read from.
    private var rootsServer: URL?
    private(set) var loading: Task<Void, Never>?
    /// The catalogue on screen is the server's, read in full: bringing the
    /// tab forward again does not read it again.
    private var catalogueShown = false
    private var catalogueObserver: NSObjectProtocol?
    private var translationsObserver: NSObjectProtocol?
    /// The read a feed step asked for, a second after the last step: a run
    /// of publishes is one read.
    private var feedRead: Task<Void, Never>?
    /// A read again after a failed one, sooner first: 2 s, then twice as
    /// long each time up to a minute, as the feed reconnects.
    private var retry: Task<Void, Never>?
    private var retryPause: UInt64 = 2
    /// The last read of the catalogue, or of an open branch, failed: the
    /// retry reads again, the open branches with it.
    private var readFailed = false
    /// The session's panels that have not opened yet (DK11), and the task
    /// reading them.
    var waitingPanels: [CatalogPanelState] = []
    var panelsReading: Task<Void, Never>?
    /// Something changed while they were read: they are tried again.
    var panelsAskedAgain = false
    /// The panels whose analysis is gone, shown as bytes: what the session
    /// said of each, written again.
    var shownAsBytes: [(pane: PaneViewModel, state: CatalogPanelState)] = []
    private var observer: NSObjectProtocol?
    private var zoomWatch: NSObjectProtocol?
    let scroll = NSScrollView()
    /// What the node chosen is, on the right.
    let card = CatalogNodeCard()
    /// The reads for the card of the module chosen; let go when another is.
    private var cardReads: [Task<Void, Never>] = []
    /// A re-read of where the chosen module is listed, after a swap.
    private var listedRead: Task<Void, Never>?
    /// The reads of "Listed under", counted as they are asked, and the latest
    /// whose answer the card shows: an answer asked before that one says less.
    private var listedAsked = 0
    private var listedShown = 0
    /// The node chosen before the catalogue was read again, by `choiceKey`,
    /// until its branch is back: rows keep their place by index across a
    /// reload, not by what they show.
    private var pendingChoice: String?
    /// Set while the tab itself moves the selection: a reload's, or
    /// `chooseAgain`'s. Any other change is the person's, and drops the
    /// pending choice.
    private var choosingItself = false
    /// A swap of the tree is under way (`swap`): selection changes it makes
    /// are not the person's and draw no card.
    private var swapping = false
    /// The popover a module's (i) opened, while it is the last one.

    init(location: CodeAnalysisLocation = .shared) {
        self.location = location
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let catalogueObserver { NotificationCenter.default.removeObserver(catalogueObserver) }
        if let translationsObserver { NotificationCenter.default.removeObserver(translationsObserver) }
    }

    override func loadView() {
        let root = NSView()

        // The state is the tab's title line, drawn as a dump pane's header:
        // the same strip, height and words, the gear and the ? at its end in
        // the header's own small glyphs. One line; a long reason is cut, and
        // whole in the tooltip and in the message where the catalogue stands.
        stateLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        stateLabel.lineBreakMode = .byTruncatingTail
        stateLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        stateLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // help: window.analysis-server.settings
        let settings = HeaderButton.make(
            symbol: "gearshape", describes: L("Settings"),
            tooltip: L("Opens Settings ▸ Code Analysis, where the server and its token are set"),
            target: self, action: #selector(openSettings))
        let help = HeaderButton.make(
            symbol: "questionmark.circle", describes: L("Help"),
            tooltip: L("Help for the analysis server"), target: self, action: #selector(openHelp))
        stateLine.translatesAutoresizingMaskIntoConstraints = false
        stateLine.wantsLayer = true
        stateLine.layer?.masksToBounds = true
        stateIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        stateIcon.imageScaling = .scaleNone
        stateIcon.setContentHuggingPriority(.required, for: .horizontal)
        for view in [stateIcon, stateLabel, settings, help] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            stateLine.addSubview(view)
        }
        NSLayoutConstraint.activate([
            stateLine.heightAnchor.constraint(equalToConstant: FilePaneView.headerHeight),
            stateIcon.leadingAnchor.constraint(equalTo: stateLine.leadingAnchor, constant: 8),
            stateIcon.centerYAnchor.constraint(equalTo: stateLine.centerYAnchor),
            stateIcon.widthAnchor.constraint(equalToConstant: 16),
            stateLabel.trailingAnchor.constraint(lessThanOrEqualTo: settings.leadingAnchor, constant: -8),
            settings.trailingAnchor.constraint(equalTo: help.leadingAnchor, constant: -6),
            help.trailingAnchor.constraint(equalTo: stateLine.trailingAnchor, constant: -8),
            stateLabel.centerYAnchor.constraint(equalTo: stateLine.centerYAnchor),
            settings.centerYAnchor.constraint(equalTo: stateLine.centerYAnchor),
            help.centerYAnchor.constraint(equalTo: stateLine.centerYAnchor),
            settings.widthAnchor.constraint(equalToConstant: HeaderButton.side),
            settings.heightAnchor.constraint(equalToConstant: HeaderButton.side),
            help.widthAnchor.constraint(equalToConstant: HeaderButton.side),
            help.heightAnchor.constraint(equalToConstant: HeaderButton.side)
        ])

        let column = NSTableColumn(identifier: .init("catalog"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        column.title = L("Catalogue")
        outline.headerView = CodeNavigatorLook.header()
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(openClickedModule)
        let rowMenu = NSMenu()
        rowMenu.delegate = self
        outline.menu = rowMenu
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        // The code navigator's list, on the window's own background.
        CodeNavigatorLook.dress(outline, in: scroll)

        messageLabel.alignment = .center
        messageLabel.textColor = .secondaryLabelColor
        card.onShareDescription = { [weak self] button, language in self?.shareDescription(from: button, language: language) }
        card.onOpenCode = { [weak self] in
            guard let self, let module = self.module(at: self.outline.selectedRow) else { return }
            self.open(module.module)
        }

        split.addPane(scroll)
        split.addPane(card)
        split.setPaneLayout(.fixed(380), at: 0)
        split.setPaneLayout(.fill, at: 1)
        split.translatesAutoresizingMaskIntoConstraints = false

        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        // What the dock lies over: the header, and the tree and the card or
        // the message in their place — as in a dump's window, where a panel
        // and its shade cover the panes' headers too.
        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stateLine)
        content.addSubview(split)
        content.addSubview(messageLabel)
        let area = NSView()
        area.translatesAutoresizingMaskIntoConstraints = false
        area.addSubview(content)
        root.addSubview(area)
        fragments.install(in: area, over: content)
        NSLayoutConstraint.activate([
            stateLine.topAnchor.constraint(equalTo: content.topAnchor),
            stateLine.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stateLine.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            area.topAnchor.constraint(equalTo: root.topAnchor),
            area.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            area.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            area.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            split.topAnchor.constraint(equalTo: stateLine.bottomAnchor),
            split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            messageLabel.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: split.centerYAnchor),
            messageLabel.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -80)
        ])
        view = root
        observer = NotificationCenter.default.addObserver(
            forName: CodeAnalysisLocation.didChange, object: location, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.locationChanged() }
        }
        // The server's feed said the catalogue may have changed: it is read
        // again at once, in place — the branches open, the choice and the
        // scroll kept (`loadCatalogue`). Only a catalogue on screen; one not
        // read yet is read when it is first shown.
        catalogueObserver = NotificationCenter.default.addObserver(
            forName: CodeAnalysisLocation.catalogueMayHaveChanged, object: location, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.catalogueMayHaveChanged()
                self?.openWaitingPanels()
            }
        }
        translationsObserver = NotificationCenter.default.addObserver(
            forName: CodeAnalysisLocation.translationsMayHaveChanged, object: location, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadCardDescription() }
        }
        // The tree follows View ▸ Zoom, as the code navigator does.
        // Only while the tab is in front: a tab behind another catches up
        // once, when it comes forward.
        zoomWatch = ToolPanelFont.observeZoom(whileShowing: root) { [weak self] in self?.zoomChanged() }
        applyZoom()
        showState()
    }

    /// The tab was brought forward. The catalogue is read only when the tab
    /// is not showing it already — the first time, after a failure, or with
    /// a read under way; Refresh reads it again at will.
    func refresh() {
        loadViewIfNeeded()
        showState()
        if !catalogueShown, loading == nil { loadCatalogue() }
    }

    // MARK: - The connection

    private var isConnected: Bool {
        if case .connected = location.state { return true }
        return false
    }

    /// The server, or with none set the store on this Mac, says what there is;
    /// while it is being reached, its list is being copied or it is out of
    /// reach, nobody does.
    var storeHasAnswered: Bool { isConnected && !location.isCopyingList || location.state == .local }

    private func locationChanged() {
        // Another server's boards are not this one's, nor are their ids.
        if let url = location.server?.url, url != rootsServer {
            if rootsServer != nil {
                loading?.cancel()
                loading = nil
                swap(to: [], open: [])
            }
            rootsServer = url
        }
        if !isConnected { catalogueShown = false }
        if isConnected { retryPause = 2 }
        showState()
        // Not one under way: the end of the list's copying is told of too.
        if isConnected, loading == nil, !catalogueShown { loadCatalogue() }
        if isConnected, storeHasAnswered { openWaitingPanels() }
    }

    private func showState() {
        defer { stateLine.toolTip = stateLabel.stringValue }
        func mark(_ symbol: String?, _ color: NSColor? = nil) {
            stateIcon.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            stateIcon.contentTintColor = color
            stateIcon.isHidden = symbol == nil
            labelAfterIcon.isActive = symbol != nil
            labelAtEdge.isActive = symbol == nil
        }
        if card.offersCode != offersCode {
            card.offersCode = offersCode
            // What is being opened would end in an error about the bytes.
            if !offersCode { stopOpening() }
            showCard()
        }
        let ours = location.choice == .byteRipper
        switch location.state {
        case .local:
            mark(nil)
            stateLabel.stringValue = L("No analysis server is connected: the analyses are kept on this Mac.")
            showMessage(L("Connect to an analysis server in Settings ▸ Code Analysis to see its catalogue."))
        case .connecting:
            mark(nil)
            stateLabel.stringValue = L("Connecting to the analysis server…")
            keepTree(or: L("Connecting to the analysis server…"))
        case .connected:
            mark(location.isServerDoubtful ? "exclamationmark.circle.fill" : "checkmark.circle.fill",
                 location.isServerDoubtful ? SemanticColors.caution : SemanticColors.good)
            // The ByteRipper server goes by its name, not by an address.
            switch (location.isServerDoubtful, ours) {
            case (true, true): stateLabel.stringValue = L("ByteRipper server's heartbeat is late")
            case (true, false):
                stateLabel.stringValue = L("The analysis server's heartbeat is late: %1$@", location.serverName)
            case (false, true): stateLabel.stringValue = L("ByteRipper server is available")
            case (false, false):
                stateLabel.stringValue = L("The analysis server is available: %1$@", location.serverName)
            }
            if messageLabel.isHidden == false, !roots.isEmpty { showTree() }
        case .refused(let reason), .unreachable(let reason):
            mark("xmark.circle.fill", SemanticColors.bad)
            let text = L("The analysis server is not available. %1$@", reason)
            stateLabel.stringValue = text
            if case .refused = location.state { showMessage(text) } else { keepTree(or: text) }
        }
    }

    /// The server is away, maybe for seconds: the tree on screen stays, with
    /// its branches and its choice, and the state line says what is wrong. The
    /// catalogue is read again in place once connected. With no tree, `text`.
    private func keepTree(or text: String) {
        guard !split.isHidden, !roots.isEmpty else { return showMessage(text) }
        loading?.cancel()
        loading = nil
    }

    private func showMessage(_ text: String) {
        // `loading` is nil whenever no read is under way.
        loading?.cancel()
        loading = nil
        messageLabel.stringValue = text
        messageLabel.isHidden = false
        split.isHidden = true
    }

    func showTree() {
        messageLabel.isHidden = true
        split.isHidden = false
    }

    /// The words at the zoom's size: the messages, the hint. The state
    /// line is chrome, at the dump header's size.
    private func applyZoom() {
        messageLabel.font = ToolPanelFont.body()
    }

    /// View ▸ Zoom moved: the rows on screen are drawn again at the
    /// navigator's new size. Not `reloadData()`, which re-reads the tree and
    /// shuts every open branch (`UEFIToolViewController.redrawRows`): only
    /// the look changed, so the branches, the selection and the scroll stay,
    /// and no firmware's modules are read again. A row with no view yet is
    /// drawn at the new size when it scrolls in.
    private func zoomChanged() {
        applyZoom()
        CodeNavigatorLook.dress(outline, in: scroll)
        var built = IndexSet()
        outline.enumerateAvailableRowViews { _, row in built.insert(row) }
        outline.reloadData(forRowIndexes: built,
                           columnIndexes: IndexSet(integersIn: 0..<outline.numberOfColumns))
    }

    @objc private func openSettings() { showSettings?() }

    @objc private func openHelp() { HelpPresenter.show(topic: .codeAnalyses, via: .button) }

    /// A failed read is tried again by itself, while the connection holds.
    private func retryLater() {
        retry?.cancel()
        let pause = retryPause
        retryPause = min(retryPause * 2, 60)
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: pause * 1_000_000_000)
            guard !Task.isCancelled, let self, self.isConnected, self.readFailed, self.loading == nil else { return }
            self.loadCatalogue()
        }
    }

    /// The server's feed said the catalogue may have changed. A tab showing
    /// it reads it again; one showing a failed read tries again now.
    func catalogueMayHaveChanged() {
        guard catalogueShown || isConnected else { return }
        // A read already on its way starts after this change, so it shows it:
        // put off instead, it would never start under a feed that does not rest.
        guard feedRead == nil else { return }
        feedRead = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            // Nor is a read under way cut short: it is let end, then read again.
            while let read = self?.loading { await read.value }
            guard let self else { return }
            self.feedRead = nil
            guard self.catalogueShown || self.isConnected else { return }
            self.loadCatalogue()
        }
    }

    // MARK: - The catalogue

    /// A test's catalogue, in place of the server's.
    var clientForTesting: CatalogClient?

    private var client: CatalogClient? {
        if let clientForTesting { return clientForTesting }
        return isConnected ? CatalogClient(of: location) : nil
    }

    /// The chosen module's description as a PDF. Where it is listed is on the
    /// card already, once it has been read.
    private func shareDescription(from button: NSButton, language: String) {
        guard let module = module(at: outline.selectedRow) else { return }
        let listed = card.shownFields.first { $0.label == L("Listed under") }?.value
        ModuleDescriptionSharing.shared.share(module.module, language: language, listed: listed, from: button,
                                              stillShown: { [weak self] in
            self.flatMap { $0.module(at: $0.outline.selectedRow) }?.module == module.module
        })
    }

    func loadCatalogue() {
        guard let client else { return }
        loading?.cancel()
        if roots.isEmpty { showMessage(L("Reading the catalogue…")) }
        loading = Task { [weak self] in
            defer { if !Task.isCancelled { self?.loading = nil } }
            do {
                let overview = try await client.overview()
                guard let self, !Task.isCancelled else { return }
                // "Unknown" only while it holds a module.
                let roots = overview.boards.map(CatalogTreeNode.init(board:))
                    + (overview.unknown.total > 0 ? [CatalogTreeNode(unknown: overview.unknown)] : [])
                // The modules of every branch open now are read before the
                // tree changes, so the swap shows no "Reading the modules…"
                // and reads nothing more on screen.
                let open = self.openFirmware()
                var loaded: [String: [CatalogClient.Module]] = [:]
                for node in Self.containers(roots) where node.loadsModules {
                    guard let id = node.containerID, open.contains(id) else { continue }
                    switch node.kind {
                    case .firmware(let firmware): loaded[id] = try? await client.modules(ofFirmware: firmware.id)
                    case .unknown: loaded[id] = try? await client.unknownModules()
                    default: break
                    }
                    guard !Task.isCancelled else { return }
                }
                for node in Self.containers(roots) {
                    if let id = node.containerID, let modules = loaded[id] {
                        node.children = modules.map(CatalogTreeNode.init(module:))
                    }
                }
                self.catalogueShown = true
                self.readFailed = false
                self.retryPause = 2
                // A branch the person opened during the reads opens again
                // too; its modules are read as it opens, as at any time.
                self.swap(to: roots, open: open.union(self.openFirmware()))
            } catch let other as CatalogClient.OtherVersion {
                // A read a later one replaced says nothing: the later one
                // draws the tab (a cancelled request arrives as an error too).
                guard !Task.isCancelled else { return }
                self?.catalogueShown = false
                self?.roots = []
                self?.outline.reloadData()
                self?.showMessage(other.serverIsNewer
                    ? L("The analysis server keeps a newer catalogue than this version of ByteRipper reads. Update ByteRipper to see it.")
                    : L("The analysis server keeps an older catalogue than this version of ByteRipper reads. Update the server to see it."))
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.readFailed = true
                // A tree on screen stays as it is, branches, choice and
                // scroll, while the read is tried again: a blip of the
                // network does not take the person's place away. Only a
                // read with nothing to show puts up the reason.
                // So does one kept while the server was away, unless the
                // server now refuses this token, or keeps no catalogue.
                let isRefused = (error as? GhidraHostError).map {
                    [401, 403].contains($0.status) || $0.status == 404 && $0.code == nil
                } ?? false
                if !self.catalogueShown, self.split.isHidden || self.roots.isEmpty || isRefused {
                    self.roots = []
                    self.outline.reloadData()
                    self.showMessage(Self.failure(error))
                }
                self.retryLater()
            }
        }
    }

    /// Every board, firmware and "Unknown" under `nodes`.
    private static func containers(_ nodes: [CatalogTreeNode]) -> [CatalogTreeNode] {
        nodes.filter(\.isContainer).flatMap { [$0] + containers($0.children ?? []) }
    }

    /// The tree becomes `roots` in one step: the branches that were open
    /// open again, the node chosen is chosen again, the scroll stays. The
    /// card is left as it is when the node chosen is the same and says the
    /// same; otherwise it is drawn for what is chosen now.
    private func swap(to newRoots: [CatalogTreeNode], open: Set<String>) {
        let chosen = pendingChoice ?? choiceKey(ofRow: outline.selectedRow)
        let before = outline.selectedRow >= 0 ? (outline.item(atRow: outline.selectedRow) as? CatalogTreeNode)?.signature : nil
        let scrolled = scroll.contentView.bounds.origin
        let wasChosen = outline.selectedRow >= 0
        choosingItself = true
        swapping = true
        roots = newRoots
        outline.reloadData()
        showTree()
        reopen(open)
        var found = false
        if let chosen {
            for row in 0..<outline.numberOfRows where choiceKey(ofRow: row) == chosen {
                outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                found = true
                break
            }
        }
        if !found { outline.deselectAll(nil) }
        // Kept within the new tree: a shorter one does not show empty space.
        let clip = scroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: scrolled, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
        choosingItself = false
        swapping = false
        pendingChoice = found ? nil : chosen
        let after = outline.selectedRow >= 0 ? (outline.item(atRow: outline.selectedRow) as? CatalogTreeNode)?.signature : nil
        if !found, pendingChoice != nil {
            chooseAgain()
        } else if after != before || after == nil {
            showCard()
        } else if wasChosen, outline.selectedRow >= 0,
                  case .module = (outline.item(atRow: outline.selectedRow) as? CatalogTreeNode)?.kind {
            // The same module, saying the same: a link may still have
            // changed where the catalogue lists it, which only its reads say.
            showCard(redraw: false)
        }
    }

    private static func failure(_ error: Error) -> String {
        if let error = error as? GhidraHostError, error.status == 404 {
            switch error.code {
            case nil:
                // No route at all: a server from before the catalogue.
                return L("This analysis server keeps no catalogue: it is older than this version of ByteRipper. Update the server to see it.")
            case "no_firmware", "no_board_node":
                return L("This firmware is no longer in the catalogue.")
            default:
                break
            }
        }
        return L("The catalogue could not be read: %1$@", "\(error)")
    }

    /// The firmware open now, by id, to open again after a reload.
    private func openFirmware() -> Set<String> {
        var open: Set<String> = []
        func walk(_ nodes: [CatalogTreeNode]) {
            for node in nodes where outline.isItemExpanded(node) {
                if let id = node.containerID { open.insert(id) }
                walk(node.children ?? [])
            }
        }
        walk(roots)
        return open
    }

    private func reopen(_ open: Set<String>) {
        guard !open.isEmpty else { return }
        func walk(_ nodes: [CatalogTreeNode]) {
            for node in nodes {
                guard let id = node.containerID, open.contains(id) else { continue }
                outline.expandItem(node)
                walk(node.children ?? [])
            }
        }
        walk(roots)
    }

    /// A firmware's or "Unknown"'s modules, read the first time it is opened.
    private func loadModules(of node: CatalogTreeNode) {
        guard node.children == nil, !node.isLoading else { return }
        node.loadingChild = CatalogTreeNode(loadingText: L("Reading the modules…"))
        outline.reloadItem(node, reloadChildren: true)
        // With the server away, they are read with the catalogue once it is back.
        guard let client else { return }
        node.isLoading = true
        Task { [weak self, weak node] in
            let result: Result<[CatalogClient.Module], Error>
            do {
                switch node?.kind {
                case .firmware(let firmware): result = .success(try await client.modules(ofFirmware: firmware.id))
                case .unknown: result = .success(try await client.unknownModules())
                default: return
                }
            } catch {
                result = .failure(error)
            }
            guard let self, let node else { return }
            node.isLoading = false
            node.loadingChild = nil
            switch result {
            case .success(let modules): node.children = modules.map(CatalogTreeNode.init(module:))
            case .failure(let error):
                node.loadingChild = CatalogTreeNode(loadingText: Self.failure(error))
                // Read again with the catalogue, the branch open as it is.
                self.readFailed = true
                self.retryLater()
            }
            self.outline.reloadItem(node, reloadChildren: true)
            self.chooseAgain()
        }
    }

    // MARK: - The outline

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? CatalogTreeNode else { return roots.count }
        return node.shownChildren.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? CatalogTreeNode else { return roots[index] }
        return node.shownChildren[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? CatalogTreeNode)?.isContainer ?? false
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        // A swap draws the card itself, once, when it has to.
        if swapping { return }
        if !choosingItself { pendingChoice = nil }
        showCard()
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? CatalogTreeNode else { return }
        if node.loadsModules { loadModules(of: node) }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? CatalogTreeNode else { return nil }
        if case .module(let module) = node.kind {
            let identifier = NSUserInterfaceItemIdentifier("module")
            let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
                ?? ToolPanelTable.makeCell(identifier: identifier, badges: true)
            cell.textField?.stringValue = module.name.isEmpty ? module.module.hex : module.name
            cell.textField?.font = CodeNavigatorLook.font
            cell.textField?.textColor = .labelColor
            ToolPanelTable.setBadges([.codeAnalysis(.init(module.readiness))], on: cell)
            // No (i): the card beside the tree shows the module.
            cell.viewWithTag(ToolPanelTable.codeInfoTag)?.isHidden = true
            ControlHelp.describe(cell, module.module.hex)
            return cell
        }
        let identifier = NSUserInterfaceItemIdentifier("group")
        let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? CatalogGroupCell
            ?? CatalogGroupCell(identifier: identifier)
        cell.textField?.stringValue = node.title
        cell.textField?.textColor = node.isPlaceholder ? .secondaryLabelColor : .labelColor
        cell.mark = node.mark
        ControlHelp.describe(cell, node.detail)
        return cell
    }

    // MARK: - The card

    /// What names a row across a reload: a board's, a firmware's or
    /// Unknown's id, or a module's SHA-256 under the branch it stands in.
    private func choiceKey(ofRow row: Int) -> String? {
        guard row >= 0, let node = outline.item(atRow: row) as? CatalogTreeNode else { return nil }
        if let id = node.containerID { return id }
        guard case .module(let module) = node.kind else { return nil }
        let parent = (outline.parent(forItem: node) as? CatalogTreeNode)?.containerID ?? ""
        return parent + "/" + module.module.hex
    }

    /// Chooses again the node chosen before a reload, once its row is back;
    /// while the branch it stands in is still being read, waits for it, and
    /// when the node is gone, chooses nothing.
    private func chooseAgain() {
        guard let key = pendingChoice else { return }
        for row in 0..<outline.numberOfRows where choiceKey(ofRow: row) == key {
            pendingChoice = nil
            choosingItself = true
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            choosingItself = false
            outline.scrollRowToVisible(row)
            return
        }
        if let slash = key.firstIndex(of: "/") {
            let parent = String(key[..<slash])
            let waiting = (0..<outline.numberOfRows).contains { row in
                guard let node = outline.item(atRow: row) as? CatalogTreeNode, node.containerID == parent else { return false }
                return node.isLoading
            }
            if waiting { showCard(); return }
        }
        pendingChoice = nil
        showCard()
    }

    /// The card of the node chosen: what the tree already knows at once, and
    /// for a module what has to be read — where it stands, its description,
    /// whether its code opens from here.
    /// `redraw` false: the card on screen is the chosen module's and stays;
    /// only where the catalogue lists it is read again, after a swap.
    func showCard(redraw: Bool = true) {
        // A re-read of where the module is listed leaves the card's own reads
        // running: they are for the same module.
        if redraw {
            for read in cardReads { read.cancel() }
            cardReads = []
            listedRead?.cancel()
        } else {
            listedRead?.cancel()
        }
        guard outline.selectedRow >= 0, let node = outline.item(atRow: outline.selectedRow) as? CatalogTreeNode else {
            card.show(nil)
            return
        }
        let parent = outline.parent(forItem: node) as? CatalogTreeNode
        if redraw { card.show(node.card(parent: parent)) }
        guard case .module(let module) = node.kind else { return }
        let sha = module.module
        if redraw { card.setOpeningCode(sha == openingModule) }
        let client = client
        let offersCode = offersCode
        let boards = roots
        listedAsked += 1
        let asked = listedAsked
        if !redraw {
            listedRead = Task { [weak self] in
                guard let client, let found = try? await client.firmwareIDs(ofModule: sha) else { return }
                guard let self, !Task.isCancelled else { return }
                self.showListed(found, boards: boards, asked: asked)
            }
            return
        }
        // A moment's pause first: a run of arrow keys through a firmware's
        // modules reads only the one it stops at.
        cardReads.append(Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            // A module of a list still being copied is not in the mirror yet.
            await self?.location.listCopied()
            guard !Task.isCancelled else { return }
            async let ids: Set<String>? = { guard let client else { return nil }
                return try? await client.firmwareIDs(ofModule: sha) }()
            async let text = CatalogModuleOpening.description(of: sha, asking: false)
            async let ready = offersCode ? CatalogModuleOpening.check(sha) : nil
            let (found, markdown, code) = await (ids, text, ready)
            guard let self, !Task.isCancelled else { return }
            if let found { self.showListed(found, boards: boards, asked: asked) }
            self.card.setDescription(markdown)
            if let code { self.card.setCode(code) }
            self.reloadCardDescription()
        })
    }

    /// The translations of the chosen module's description, as the server has
    /// them now.
    private func reloadCardDescription() {
        guard outline.selectedRow >= 0, let node = outline.item(atRow: outline.selectedRow) as? CatalogTreeNode,
              case .module(let module) = node.kind else { return }
        cardReads.append(Task { [weak self] in
            let texts = await CatalogModuleOpening.description(of: module.module, asking: true)
            guard let self, !Task.isCancelled else { return }
            self.card.refreshDescription(texts)
        })
    }

    private func showListed(_ found: Set<String>, boards: [CatalogTreeNode], asked: Int) {
        guard asked > listedShown else { return }
        listedShown = asked
        card.setField(L("Listed under"), to: CatalogTreeNode.foundIn(found, boards: boards))
    }

    // MARK: - A module

    private func module(at row: Int) -> CatalogClient.Module? {
        guard row >= 0, let node = outline.item(atRow: row) as? CatalogTreeNode,
              case .module(let module) = node.kind else { return nil }
        return module
    }

    /// Whether a module's code can be asked for from the catalogue at all: not
    /// where the server gives out no modules.
    var offersCode: Bool { offersCodeForTesting ?? location.givesModules }
    var offersCodeForTesting: Bool?

    @objc private func openClickedModule() {
        guard offersCode, let module = module(at: outline.clickedRow) else { return }
        open(module.module)
    }

    private func presentFailure(_ error: Error) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = L("The module's code could not be opened")
        alert.informativeText = (error as? CatalogModuleOpening.Failure)?.message ?? "\(error)"
        alert.beginSheetModal(for: window)
    }

    // MARK: - The row's menu

    // help: window.analysis-server.row-menu
    /// A right click on a row: its name to copy, and a module's code to open.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        fill(menu, forRow: outline.clickedRow)
    }

    func fill(_ menu: NSMenu, forRow row: Int) {
        guard row >= 0, let node = outline.item(atRow: row) as? CatalogTreeNode, !node.isPlaceholder else { return }
        if offersCode, case .module(let module) = node.kind {
            let open = NSMenuItem(title: L("Open with Code"), action: #selector(openChosenFromMenu(_:)), keyEquivalent: "")
            open.target = self
            open.representedObject = module.module.hex
            open.tag = row
            menu.addItem(open)
            menu.addItem(.separator())
        }
        let copy = NSMenuItem(title: L("Copy Name"), action: #selector(copyNameFromMenu(_:)), keyEquivalent: "")
        copy.target = self
        copy.representedObject = node.name
        menu.addItem(copy)
    }

    @objc private func openChosenFromMenu(_ sender: NSMenuItem) {
        guard let hex = sender.representedObject as? String, let module = SHA256Digest(hex: hex) else { return }
        // The row becomes the one chosen, as a double click makes it: its card
        // is where the load shows.
        if self.module(at: sender.tag)?.module == module {
            outline.selectRowIndexes(IndexSet(integer: sender.tag), byExtendingSelection: false)
        }
        open(module)
    }

    @objc private func copyNameFromMenu(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(name, forType: .string)
    }

    /// The module's code in a panel over the catalogue: its panel raised where
    /// it was left, or its code read and opened.
    func open(_ module: SHA256Digest, root: URL? = nil) {
        if let open = fragments.codePanel(module: module, over: nil) {
            stopOpening()
            fragments.expand(open)
            return
        }
        // Asked for again while it loads: it goes on.
        guard module != openingModule else { return }
        stopOpening()
        openingModule = module
        showOpening()
        openingTask = Task { [weak self] in
            await self?.location.listCopied()
            guard !Task.isCancelled else { return }
            do {
                let opening = try await CatalogModuleOpening.load(module, root: root)
                guard !Task.isCancelled, let self else { return }
                self.fragments.openCode(of: opening)
                self.stopOpening()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.stopOpening()
                self.presentFailure(error)
            }
        }
    }

    /// The load is over, done or let go.
    func stopOpening() {
        openingTask?.cancel()
        openingTask = nil
        openingModule = nil
        showOpening()
    }

    /// The bar on the card, while the card is the module's being opened.
    private func showOpening() {
        card.setOpeningCode(openingModule != nil && module(at: outline.selectedRow)?.module == openingModule)
    }

    /// The last panel folded: the keyboard goes back to the tree — or to
    /// nobody while a message stands in its place, never left in the panel.
    func takeKeyboardBack() { view.window?.makeFirstResponder(split.isHidden ? nil : outline) }
}

/// A row of the catalogue's tree. A class: an outline view tells its items
/// apart by identity.
@MainActor
final class CatalogTreeNode {
    enum Kind {
        case board(CatalogClient.Board)
        case firmware(CatalogClient.Firmware)
        case unknown(CatalogClient.Counts)
        case module(CatalogClient.Module)
        case placeholder(String)
    }

    let kind: Kind
    /// Nil until read: a firmware's modules, read when it is opened.
    var children: [CatalogTreeNode]?
    var isLoading = false
    var loadingChild: CatalogTreeNode?

    init(board: CatalogClient.Board) {
        kind = .board(board)
        children = board.firmware.map(CatalogTreeNode.init(firmware:))
    }

    init(firmware: CatalogClient.Firmware) { kind = .firmware(firmware) }
    init(unknown: CatalogClient.Counts) { kind = .unknown(unknown) }
    init(module: CatalogClient.Module) { kind = .module(module) }
    init(loadingText: String) { kind = .placeholder(loadingText) }

    var shownChildren: [CatalogTreeNode] {
        if let loadingChild { return [loadingChild] }
        return children ?? []
    }

    var isContainer: Bool {
        switch kind {
        case .board, .firmware, .unknown: return true
        case .module, .placeholder: return false
        }
    }

    var loadsModules: Bool {
        switch kind {
        case .firmware, .unknown: return true
        default: return false
        }
    }

    /// The row's mark, as the code navigator draws a heading's.
    var mark: CodeNavigatorLook.Mark? {
        switch kind {
        case .board: return .board
        case .firmware(let firmware): return .firmware(isEC: firmware.isEC)
        case .unknown: return .unknown
        case .module, .placeholder: return nil
        }
    }

    /// The card's content for this node; `parent` is the node it stands
    /// under. A module's place and description are read afterwards.
    func card(parent: CatalogTreeNode?) -> CatalogNodeCard.Content? {
        switch kind {
        case .board(let board):
            var fields: [(String, String)] = [(L("Board"), board.board)]
            if let model = board.model { fields.append((L("Model"), model)) }
            let devices = Self.deviceNames(board.devices ?? [])
            if !devices.isEmpty { fields.append((L("Devices"), Self.lines(devices))) }
            fields.append((L("Firmware"), Self.lines(board.firmware.map(Self.firmwareName))))
            return .init(title: board.title, mark: .look(.board), fields: fields)
        case .firmware(let firmware):
            var fields: [(String, String)] = []
            if case .board(let board)? = parent?.kind { fields.append((L("Board"), board.title)) }
            fields.append((L("Version"), firmware.version ?? L("Not known")))
            fields.append((L("Kind"), firmware.isEC ? L("EC firmware") : L("UEFI firmware")))
            if firmware.isEC { fields.append((L("EC chip"), firmware.chip ?? L("Not known"))) }
            fields.append((L("Modules"), Self.countLines(firmware.counts)))
            return .init(title: Self.firmwareName(firmware), mark: .look(.firmware(isEC: firmware.isEC)),
                         fields: fields)
        case .unknown(let counts):
            return .init(title: L("Unknown"), mark: .look(.unknown),
                         fields: [(L("Modules"), Self.countLines(counts))],
                         sentence: L("Published modules the catalogue does not yet tie to a board. The analysis server's administrator ties a module to its board on the console's Catalogue page."))
        case .module(let module):
            return .init(title: module.name.isEmpty ? module.module.hex : module.name,
                         mark: .readiness(ToolRowMarks.CodeReadiness(module.readiness)),
                         fields: Self.moduleFields(readiness: module.readiness, isEC: module.isEC,
                                                   revision: module.revision, module: module.module),
                         isModule: true)
        case .placeholder:
            return nil
        }
    }

    /// A module's own fields, on its card and in its description's PDF.
    static func moduleFields(readiness: ReviewProgress, isEC: Bool, revision: Int?,
                             module: SHA256Digest) -> [(label: String, value: String)] {
        var fields: [(label: String, value: String)] = [(L("Review"), ToolRowMarks.CodeReadiness(readiness).words)]
        fields.append((L("Kind"), isEC ? L("EC image") : L("UEFI module")))
        if let revision { fields.append((L("Revision"), String(revision))) }
        fields.append(("SHA-256", module.hex))
        return fields
    }

    /// Where a module stands, a line per firmware: the board, then the
    /// firmware's name.
    static func foundIn(_ ids: Set<String>, boards: [CatalogTreeNode]) -> String {
        var lines: [String] = []
        for case .board(let board) in boards.map(\.kind) {
            for firmware in board.firmware where ids.contains(firmware.id) {
                lines.append("\(board.title) · \(firmwareName(firmware))")
            }
        }
        return lines.isEmpty ? L("No board yet") : lines.joined(separator: "\n")
    }

    /// A firmware's name as the tree gives it, without the count.
    static func firmwareName(_ firmware: CatalogClient.Firmware) -> String {
        if let version = firmware.version { return firmware.isEC ? L("EC %1$@", version) : version }
        return instanceName(firmware.instance, isEC: firmware.isEC)
    }

    /// The devices the board was read from: maker and model, each once.
    static func deviceNames(_ devices: [CatalogClient.Device]) -> [String] {
        var seen: [String] = []
        for device in devices {
            let name = [device.vendor, device.model].compactMap { $0 }.joined(separator: " ")
            if !name.isEmpty, !seen.contains(name) { seen.append(name) }
        }
        return seen
    }

    /// A list, a line each, the first ten and how many more: a card has no
    /// scroller of its own.
    static func lines(_ items: [String]) -> String {
        guard items.count > 10 else { return items.joined(separator: "\n") }
        return (items.prefix(10) + [L("and %1$@ more", items.count - 10)]).joined(separator: "\n")
    }

    /// How far a set of modules is reviewed, a line per level.
    static func countLines(_ counts: CatalogClient.Counts) -> String {
        [L("%1$@ fully reviewed", counts.complete),
         L("%1$@ partly reviewed", counts.partial),
         L("%1$@ with Ghidra's analysis only", counts.mechanical)].joined(separator: "\n")
    }

    var isPlaceholder: Bool {
        if case .placeholder = kind { return true }
        return false
    }

    /// What a reload finds the node by, to open it again.
    /// What the node says, for telling whether a node chosen before a swap
    /// and after it says the same: its kind with every field.
    var signature: String { String(describing: kind) }

    var containerID: String? {
        switch kind {
        case .board(let board): return "board:" + board.id
        case .firmware(let firmware): return "firmware:" + firmware.id
        case .unknown: return "unknown"
        default: return nil
        }
    }

    /// The name as the row reads it, without the count: what Copy Name gives.
    var name: String {
        switch kind {
        case .board(let board): return board.title
        case .firmware(let firmware):
            guard let version = firmware.version else { return Self.instanceName(firmware.instance, isEC: firmware.isEC) }
            return firmware.isEC ? L("EC %1$@", version) : version
        case .unknown: return L("Unknown")
        case .module(let module): return module.name.isEmpty ? module.module.hex : module.name
        case .placeholder(let text): return text
        }
    }

    var title: String {
        switch kind {
        case .board(let board): return board.title
        case .firmware(let firmware):
            let name: String
            if let version = firmware.version {
                name = firmware.isEC ? L("EC %1$@", version) : version
            } else {
                name = Self.instanceName(firmware.instance, isEC: firmware.isEC)
            }
            return "\(name) (\(firmware.counts.total))"
        case .unknown(let counts): return "\(L("Unknown")) (\(counts.total))"
        case .module(let module): return module.name
        case .placeholder(let text): return text
        }
    }

    /// The server names a firmware with no version in English; the tree says
    /// it in the reader's language.
    static func instanceName(_ instance: String?, isEC: Bool) -> String {
        switch instance {
        case "BIOS dump": return L("BIOS dump")
        case "EC dump": return L("EC dump")
        case "Not identified": return L("Not identified")
        case let other?: return other
        case nil: return isEC ? L("EC dump") : L("BIOS dump")
        }
    }

    /// The row's tooltip.
    var detail: String? {
        switch kind {
        case .firmware(let firmware):
            var lines = [L("Modules: %1$@ fully reviewed, %2$@ partly reviewed, %3$@ with Ghidra's analysis only",
                           firmware.counts.complete, firmware.counts.partial, firmware.counts.mechanical)]
            if let chip = firmware.chip { lines.insert(L("Chip: %1$@", chip), at: 0) }
            return lines.joined(separator: "\n")
        case .unknown:
            return L("Published modules not yet tied to a board")
        default:
            return nil
        }
    }
}

/// A heading of the catalogue — a board, a firmware, "Unknown" — as the code
/// navigator draws its headings: the mark, then the name in the navigator's
/// font. A selected row's mark stands on its light plate.
final class CatalogGroupCell: NSTableCellView {
    var mark: CodeNavigatorLook.Mark? {
        didSet { drawMark() }
    }

    private let icon = NSImageView()
    private var iconWidth: NSLayoutConstraint!
    private var iconHeight: NSLayoutConstraint!
    private var iconGap: NSLayoutConstraint!

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.font = CodeNavigatorLook.font
        field.lineBreakMode = .byTruncatingTail
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.translatesAutoresizingMaskIntoConstraints = false
        textField = field
        icon.imageScaling = .scaleNone
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(field)
        iconWidth = icon.widthAnchor.constraint(equalToConstant: 0)
        iconHeight = icon.heightAnchor.constraint(equalToConstant: CodeNavigatorLook.side)
        iconGap = field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 0)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconWidth, iconHeight, iconGap,
            field.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
            field.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { drawMark() }
    }

    private func drawMark() {
        // At the zoom's size, which may have moved since the cell was made.
        textField?.font = CodeNavigatorLook.font
        iconHeight.constant = CodeNavigatorLook.side
        guard let mark else {
            icon.image = nil
            iconWidth.constant = 0
            iconGap.constant = 0
            return
        }
        let image = CodeNavigatorLook.image(mark, selected: backgroundStyle == .emphasized)
        icon.image = image
        iconWidth.constant = image.size.width
        iconGap.constant = 5
    }
}
