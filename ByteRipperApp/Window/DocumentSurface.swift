import Cocoa
import ALSplitView
import CodeView

/// One content surface: the composite a document is looked at through — the
/// tool-module's panel on the left, and the content beside it: the dump with
/// its minimap, and the Find bar over the two — together with the splits that
/// share the width and the rules for how much each panel may take
/// (`Design/FRAGMENT_PANELS_PLAN.md`).
///
/// The minimap is part of the content, not a panel beside it: it shows the
/// same bytes as the panes, so a Find bar searching them stands over both,
/// and never over the tool panel.
///
/// The window's own content is one of these. A fragment panel, when it arrives,
/// is another: the requirement that a panel carry its own header, its own
/// minimap and its own tool panel is the requirement that it be a surface, and
/// this type is what makes there be more than one.
///
/// **Its view is the split itself.** There is no wrapper view around it, so the
/// composite can be dropped wherever a view goes — the window's content
/// container today, a sliding panel next — without a layer of nothing in
/// between.
///
/// What is here is the geometry and the pieces: what a surface can answer on
/// its own. What feeds them — which bytes the map draws, what the search
/// marked, which pane is active — is still the tab's, and still lives in
/// `MainViewController`, which installs those closures on the surface it owns.
@MainActor final class DocumentSurface: NSViewController {
    /// The tab this surface belongs to. Every surface of a tab has the same
    /// host: what differs between them is the panes they show, not who they
    /// answer to.
    private(set) weak var host: (any SurfaceHost)?

    /// The pane the surface's commands act on.
    var commandPane: PaneViewModel? { pinnedPane ?? host?.activeFilePaneModel }

    private(set) lazy var commands = SurfaceCommands(surface: self)

    /// The vertical split sharing the width between the tool panel and the
    /// content. The content is the `.fill` pane and the tool panel a `.fixed`
    /// one, so the panel keeps the width the user chose while the content
    /// absorbs resizes; hidden just means it is fixed at zero width.
    let panelSplit = ALSplitView()

    /// The split inside the content: the panes and the minimap panel, the
    /// panes `.fill` and the minimap `.fixed`, on the same terms as above.
    let contentSplit = ALSplitView()

    /// How much narrower this surface is than the tab's own, and so how much
    /// narrower its tool panel is than the width the tool-module asked for.
    ///
    /// A fragment panel stands in from the window's sides; taking that margin
    /// out of the tool panel rather than the dump keeps the part's bytes the
    /// same width as the file's behind it. Widths are still remembered at the
    /// tab's scale, so a tool-module opens at one width wherever it opens.
    var toolPanelWidthAllowance: CGFloat = 0

    /// The content: the Find bar, when it is up, across the top, and under it
    /// `contentSplit` — the panes and the minimap.
    let contentHost = SurfaceContentView()

    /// Where the panes are: whatever the mode puts on screen — the empty
    /// state, one file pane, or the comparison.
    let paneHost = NSView()


    /// The tool-module panel and the session behind it
    /// (`Design/TOOL_MODULES_PLAN.md`).
    ///
    /// Its `owner` is the tab — the alerts, the panels and the panes are the
    /// tab's — while its widths and, for a fragment panel, the pane it reads
    /// are this surface's.
    private(set) var tools = ToolController()

    /// Which panes this surface's minimap maps, in map order: none in the empty
    /// state, one in single-file mode and on a fragment panel, two in a
    /// comparison.
    ///
    /// The one question every one of the map's feeds starts from — which pane
    /// is map 0, which is map 1 — and being able to ask it of the surface is
    /// what lets a second surface have a map at all.
    ///
    /// Asked rather than stored: the tab's two panes are swapped by Swap Panels
    /// and promoted when pane 1 closes, so a list kept here would have to be
    /// put right at every one of those, and the one that was forgotten would be
    /// a map drawing the wrong file.
    var panesInMapOrder: () -> [PaneViewModel] = { [] }

    /// Which of this surface's maps the reader is in — what a drag over the map
    /// scrolls when the surface shows two. Zero for a surface with one.
    var activeMapIndex: () -> Int = { 0 }

    /// The pane views this surface shows, in map order — what a drag over the
    /// map scrolls, and what the panel's chrome lines itself up with. Asked for
    /// the same reason the panes are: a comparison replaces both of them.
    var paneViewsInMapOrder: () -> [FilePaneView] = { [] }

    /// The pane behind map `index`, or nil when the map has no pane there.
    func mappedPane(at index: Int) -> PaneViewModel? {
        let panes = panesInMapOrder()
        return index >= 0 && index < panes.count ? panes[index] : nil
    }

    /// The one pane this surface holds, for a surface that holds exactly one: a
    /// fragment panel. Nil for the tab's own surface, which has two and an
    /// active-pane pointer between them.
    ///
    /// It is what makes a tool-module opened on a panel read the part rather
    /// than whatever the tab's active pane happens to be.
    ///
    /// It is also what says this surface is a panel's, which is why the tool
    /// panel stops taking drops the moment it is set: a part has no file to
    /// replace, and the pane a drop would reach for is one of the tab's, under
    /// the panel and out of sight. For the same reason the tool panel's header
    /// stops naming the file: the panel's own header does.
    var pinnedPane: PaneViewModel? {
        didSet {
            tools.panel.takesDrops = pinnedPane == nil
            tools.panel.showsFileSelector = pinnedPane == nil
        }
    }


    /// How much of the minimap panel's width was taken from this surface's
    /// spare room rather than from the window, to be handed back on hiding it.
    var borrowedByMinimap: CGFloat = 0

    // MARK: - The minimap

    /// This surface's map, and everything that map is in the middle of. One per
    /// surface: the tab has one for its panes, a fragment panel one for the
    /// part it holds (`Design/FRAGMENT_PANELS_PLAN.md`).
    private(set) lazy var minimap = SurfaceMinimapController(surface: self, host: host)

    /// The map and its chrome, under the names the rest of the app calls them.
    var minimapView: MinimapView { minimap.view }
    var minimapPanel: MinimapPanelView { minimap.panel }
    var minimapPanelVisible: Bool { minimap.isPanelVisible }

    // MARK: - Where each panel sits

    /// Where each panel sits in its split, and which divider borders it. The
    /// tool panel and the content are `panelSplit`'s; the panes and the
    /// minimap are `contentSplit`'s.
    static let toolPaneIndex = 0
    static let contentPaneIndex = 1
    static let panesPaneIndex = 0
    static let minimapPaneIndex = 1
    /// The divider at `i` is between panes `i` and `i + 1` of its split.
    static let toolDividerIndex = 0
    static let minimapDividerIndex = 0

    // MARK: - The minimap panel's width

    /// Where the minimap panel width is persisted. Swappable so the suite does
    /// not write the user's real preference.
    static var minimapDefaults: UserDefaults = .standard
    /// `UserDefaults` key for the user's chosen minimap width (§19).
    static let minimapWidthDefaultsKey = "MinimapPanelWidth"
    /// The minimap keeps at least this width when shown (§19).
    static let minimapMinPanelWidth: CGFloat = 120
    /// The minimap never grows beyond this width (§19), so it stays a compact
    /// overview column beside the hex panes no matter how wide the window gets.
    static let minimapMaxPanelWidth: CGFloat = 240

    /// The panel width the user last chose (or the built-in minimum), clamped
    /// to the legal [min, max] band. The caller is responsible for clamping to
    /// what the split can actually hold (`setMinimapPanelWidth` already does),
    /// so this also serves zoom-to-fit, which wants the preferred width
    /// regardless of how small the window is right now.
    var minimapPreferredPanelWidth: CGFloat {
        let stored = Self.minimapDefaults.object(forKey: Self.minimapWidthDefaultsKey) as? NSNumber
        let preferred = stored.map { CGFloat($0.doubleValue) } ?? Self.minimapMinPanelWidth
        return min(max(preferred, Self.minimapMinPanelWidth), Self.minimapMaxPanelWidth)
    }

    // MARK: - Life

    /// Assembles the composite at birth rather than on the first layout: a
    /// caller that reaches for `panelSplit` before the view controller's view
    /// has been asked for should not find an empty split, and everything here
    /// is plain views with no lifecycle of their own.
    init(host: any SurfaceHost) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
        tools.owner = host
        tools.surface = self
        wireToolPanel()
        assemble()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        view = panelSplit
    }

    private func wireToolPanel() {
        // The panel's ✕ is Tools ▸ None by another route.
        tools.panel.onClose = { [weak self] in self?.tools.activate(nil) }
        // A file dropped on the panel replaces the file the panel is reading —
        // the same thing, through the same door, as dropping it on that pane's
        // Replace Current File band.
        tools.panel.onDropFiles = { [weak self] urls in
            guard let self, let host = self.host, let pane = self.tools.boundPane else { return }
            host.openFiles(urls, replacing: pane)
        }
        // A pane dropped on the panel moves the tool onto it.
        tools.panel.onDropPane = { [weak self] dragID in
            guard let self,
                  let pane = self.host?.filePanes.first(where: { $0.dragID == dragID }) else { return }
            self.tools.rebind(to: pane)
        }
        // A pane chosen in the header's selector moves it, by the same door.
        tools.panel.onSelectPane = { [weak self] index in
            self?.tools.selectPane(at: index)
        }
        tools.panel.onFileDragPresence = { [weak self] presence in
            self?.host?.fileDragPresenceChanged(presence)
        }
        tools.panel.paneDropTitle = { [weak self] dragID in
            self?.tools.paneDropTitle(forPaneWith: dragID)
        }
    }

    /// The two splits: the tool-module's panel on the left
    /// (`Design/TOOL_MODULES_PLAN.md`) and the content beside it; in the
    /// content, the panes and the minimap panel on their right. Both side
    /// panels start collapsed — neither is shown on launch — and each is opened
    /// by its own command. The clamps own each divider's legal range, and a
    /// divider move persists that panel's width.
    ///
    /// Both panels are in their splits from the start rather than added when
    /// shown: a pane added mid-life moves every divider index under everything
    /// that holds one.
    private func assemble() {
        panelSplit.translatesAutoresizingMaskIntoConstraints = false
        panelSplit.isVertical = true
        panelSplit.dividerThickness = 1
        contentSplit.isVertical = true
        contentSplit.dividerThickness = 1
        paneHost.translatesAutoresizingMaskIntoConstraints = false
        minimapPanel.translatesAutoresizingMaskIntoConstraints = false
        panelSplit.addPane(tools.panel)
        panelSplit.addPane(contentHost)
        contentSplit.addPane(paneHost)
        // The panel, not the bare map: its header carries the mode switch and
        // its status bar the rebuild's progress, and together they align the map
        // with the dump beside it (§19.2).
        contentSplit.addPane(minimapPanel)
        contentHost.split = contentSplit
        // The panes fill whatever the panels don't take; each panel starts
        // collapsed at zero width, so the hex panes get the whole content area
        // until the minimap is shown (§19). A show that landed before the view
        // loaded found no panes to park a policy in (`setPaneLayout` is a
        // no-op on an empty split), so the initial policy reads the visibility
        // flag and opens the panel at its width on the first layout.
        panelSplit.setPaneLayout(.fixed(0), at: Self.toolPaneIndex)
        panelSplit.setPaneLayout(.fill, at: Self.contentPaneIndex)
        contentSplit.setPaneLayout(.fill, at: Self.panesPaneIndex)
        contentSplit.setPaneLayout(.fixed(minimapPanelVisible ? minimapPreferredPanelWidth : 0),
                                   at: Self.minimapPaneIndex)
        // The clamp owns the divider's legal range (§19). While the panel is
        // shown, a drag never shrinks the minimap below its minimum nor grows
        // it past its maximum. While it is hidden and no show/hide animation is
        // gliding, the clamp pins the divider to the trailing edge: the panel
        // stays collapsed at zero width, and a drag on the divider cannot open
        // it (only the toolbar/menu toggle can). The animation is exempt — it
        // needs the full range to glide the divider to the edge on a hide.
        panelSplit.clampDividerPosition = { [weak self] index, position in
            guard let self else { return position }
            guard !self.panelSplit.isAnimatingDivider else { return position }
            // The tool panel's own rule, and it needs to know what the minimap
            // is taking: the dump's minimum is what the panel may not eat
            // into, and the minimap has already taken its share. Two dividers:
            // this one and the minimap's.
            return self.tools.clampPanelDivider(position, total: self.panelSplit.bounds.width,
                                                dividers: self.panelSplit.dividerThickness
                                                    + self.contentSplit.dividerThickness,
                                                minimapWidth: self.currentMinimapWidth(),
                                                allowance: self.toolPanelWidthAllowance)
        }
        contentSplit.clampDividerPosition = { [weak self] index, position in
            guard let self else { return position }
            guard !self.contentSplit.isAnimatingDivider else { return position }
            let total = self.contentSplit.bounds.width
            let thickness = self.contentSplit.dividerThickness
            guard self.minimapPanelVisible else {
                // Pinned flat against the trailing edge: a hidden panel is a
                // pane of zero width.
                return self.contentSplit.maximumDividerPosition(at: index)
            }
            // The minimap is the last pane, so its width is what is left after
            // this divider.
            let maxPanel = min(Self.minimapMaxPanelWidth, max(0, total - thickness))
            let minPosition = max(0, total - maxPanel - thickness)
            let maxPosition = max(0, total - Self.minimapMinPanelWidth - thickness)
            return min(max(position, minPosition), maxPosition)
        }
        // A divider move — a drag or a programmatic sizing — makes that panel's
        // new width the user's preferred width for its next show (§19,
        // Design/TOOL_MODULES_PLAN.md).
        panelSplit.onDividerMoved = { [weak self] _, position in
            guard let self else { return }
            self.tools.persistPanelWidth(position + self.toolPanelWidthAllowance)
        }
        contentSplit.onDividerMoved = { [weak self] _, position in
            self?.persistMinimapPanelWidth(position: position)
        }
    }

    // MARK: - What the surface shows

    /// Puts `newView` where the panes are, replacing whatever was there — the
    /// empty state, one file pane, or a comparison. The Find bar and the
    /// minimap are not touched.
    func setContent(_ newView: NSView) {
        paneHost.subviews.forEach { $0.removeFromSuperview() }
        newView.translatesAutoresizingMaskIntoConstraints = false
        paneHost.addSubview(newView)
        NSLayoutConstraint.activate([
            newView.topAnchor.constraint(equalTo: paneHost.topAnchor),
            newView.bottomAnchor.constraint(equalTo: paneHost.bottomAnchor),
            newView.leadingAnchor.constraint(equalTo: paneHost.leadingAnchor),
            newView.trailingAnchor.constraint(equalTo: paneHost.trailingAnchor),
        ])
        // An open Find bar follows the content: over the code of a code
        // screen, over the panes of a dump (#41).
        if findMade { find.contentChanged() }
    }

    /// The code pane this surface shows, when its content is one: a code
    /// panel's, or the tab's code screen under its title bar (#41).
    var shownCodePane: CodePaneView? {
        for view in paneHost.subviews {
            if let code = view as? CodePaneView { return code }
            if let code = view.subviews.lazy.compactMap({ $0 as? CodePaneView }).first { return code }
        }
        return nil
    }

    // MARK: - The Find bar

    /// This surface's Find bar and its searches: over its own content, and
    /// searching only its own panes — the panel's part, or the tab's active
    /// pane (§11).
    private(set) lazy var find: SurfaceFindController = {
        let find = SurfaceFindController(surface: self, host: host)
        find.searchedPane = { [weak self] in
            self?.pinnedPane ?? self?.host?.activeFilePaneModel
        }
        find.searchedCode = { [weak self] in self?.shownCodePane }
        findMade = true
        return find
    }()
    private var findMade = false

    /// Puts `bar` across the top of the content, over the panes and the
    /// minimap. A bar another surface showed comes over without being removed
    /// first: `addSubview` alone moves it.
    func showFindBar(_ bar: NSView) {
        contentHost.findBar = bar
    }

    /// Takes the Find bar away; the panes and the minimap get the height back.
    func hideFindBar() {
        contentHost.findBar = nil
    }

    /// The Find bar this surface shows, if any.
    var shownFindBar: NSView? { contentHost.findBar }

    // MARK: - Panel widths

    /// The minimap panel's width as the split currently has it — what the tool
    /// panel's clamp has to leave alone.
    func currentMinimapWidth() -> CGFloat {
        let total = contentSplit.bounds.width
        guard total > 0 else { return 0 }
        return max(0, total - contentSplit.dividerPosition(at: Self.minimapDividerIndex)
                   - contentSplit.dividerThickness)
    }

    /// The tool panel's width as the split currently has it.
    func toolPanelWidth() -> CGFloat {
        guard panelSplit.bounds.width > 0 else { return 0 }
        return panelSplit.dividerPosition(at: Self.toolDividerIndex)
    }

    /// Moves the first divider so the tool panel gets `width` points, animating
    /// unless reduced motion or a snap. `windowResize` is the window move that
    /// belongs to this change, driven by the panel animation's own tick so the
    /// window edge and the panel edge move as one thing (§19).
    func setToolPanelWidth(_ width: CGFloat, animated: Bool,
                           windowResize: ((CGFloat) -> Void)? = nil) {
        let width = width > 0 ? max(0, width - toolPanelWidthAllowance) : 0
        let total = panelSplit.bounds.width
        guard total > 0 else {
            // No bounds yet: park the width in the pane's policy and let the
            // first layout place the divider from it.
            panelSplit.setPaneLayout(.fixed(max(0, width)), at: Self.toolPaneIndex)
            windowResize?(1)
            return
        }
        let target = max(0, min(width, panelSplit.axisAvailable()))
        if animated {
            panelSplit.animateLeadingPaneSize(to: target, onTick: windowResize)
        } else {
            panelSplit.setDividerPosition(target, at: Self.toolDividerIndex)
            windowResize?(1)
        }
    }

    /// Moves the divider so the minimap panel gets `width` points (clamped to
    /// the split's room and the legal band by the split's divider clamp),
    /// animating unless reduced motion or the distance is a snap.
    /// `windowResize`, when given, is the window move that belongs to this
    /// width change — the growth or shrink that keeps the hex content area's
    /// width (§19). It takes a progress in 0…1 and is driven by the panel
    /// animation's own tick, so the two never drift apart; unanimated, it is
    /// called with 1.
    func setMinimapPanelWidth(_ width: CGFloat, animated: Bool = false,
                              windowResize: ((CGFloat) -> Void)? = nil) {
        let total = contentSplit.bounds.width
        guard total > 0 else {
            // No bounds yet: park the width in the panel's policy; the first
            // layout places the divider from it.
            contentSplit.setPaneLayout(.fixed(max(0, width)), at: Self.minimapPaneIndex)
            windowResize?(1)
            return
        }
        let thickness = contentSplit.dividerThickness
        let target = max(0, min(width, total - thickness))
        if animated {
            // The divider is eased by the panel's WIDTH — the position is
            // re-derived from the live bounds on every step, the way the
            // divider drag does it — which is what lets the window grow
            // underneath the animation without the panel losing its place.
            contentSplit.animateTrailingPaneSize(to: target, onTick: windowResize)
        } else {
            contentSplit.setDividerPosition(total - target - thickness, at: Self.minimapDividerIndex)
            windowResize?(1)
        }
    }

    /// Persists the panel's current width as the user's preferred width for the
    /// next show. Only while the panel is shown and within the legal range: a
    /// transient layout (e.g. mid-animation) whose panel width is absurd would
    /// poison the next reveal if persisted.
    func persistMinimapPanelWidth(position: CGFloat) {
        guard minimapPanelVisible else { return }
        let panelWidth = contentSplit.bounds.width - position - contentSplit.dividerThickness
        guard panelWidth >= Self.minimapMinPanelWidth,
              panelWidth <= Self.minimapMaxPanelWidth else { return }
        Self.minimapDefaults.set(panelWidth, forKey: Self.minimapWidthDefaultsKey)
    }
}

/// The content of a surface: the Find bar, when there is one, across the top
/// at its own height, and the split of the panes and the minimap under it.
///
/// Placed by frame, like the split it sits in: `ALSplitView` sets this view's
/// frame, and a frame-placed parent is what the fragment panel's slide needs
/// all the way down (`FragmentPanelView`).
final class SurfaceContentView: NSView {
    override var isFlipped: Bool { true }

    /// The panes and the minimap.
    var split: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let split { split.translatesAutoresizingMaskIntoConstraints = true; addSubview(split) }
            needsLayout = true
        }
    }

    /// The Find bar over them, or nil when it is not up. Set to a bar another
    /// surface holds, it moves here; set to nil, it is hidden and left in
    /// place, so showing it again costs nothing.
    var findBar: NSView? {
        didSet {
            if let oldValue, oldValue !== findBar, oldValue.superview === self {
                oldValue.isHidden = true
            }
            if let findBar {
                findBar.translatesAutoresizingMaskIntoConstraints = true
                if findBar.superview !== self { addSubview(findBar) }
                findBar.isHidden = false
            }
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        var top: CGFloat = 0
        if let findBar, findBar.superview === self, !findBar.isHidden {
            let height = findBar.fittingSize.height
            findBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
            top = height
        }
        split?.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    }
}
