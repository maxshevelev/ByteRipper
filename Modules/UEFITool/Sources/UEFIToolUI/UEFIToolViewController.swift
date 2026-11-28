import ALSplitView
import AppKit
import BytePattern
import CodeAnalysis
import HelpBook
import AppPalette
import HelpUI
import HexText
import Localization
import MEPresentation
import ToolModuleKit
import UEFIImage
import UEFITool

/// The panel: the tree above, what the node in focus is below.
///
/// It decides nothing. The rows come from the pane's shared tree, the detail is
/// built and tested in the pure target, and the one zone is the presenter's —
/// so what is on screen comes from one `show(...)` over values the panel only
/// lays out. The one thing it does on its own is ask the tree for a branch when
/// a row is opened, and put a "Loading…" row there until it arrives.
@MainActor final class UEFIToolViewController: NSViewController {
    /// The node the user picked in the tree, or nil for nothing.
    var onSelect: ((NodeID?) -> Void)?
    /// The reader is about to choose a row on purpose — a click, a search
    /// match — rather than walk to it with the arrow keys: a step for the
    /// window's navigation history, taken before the choice changes.
    var onWillChoose: (() -> Void)?

    /// The tree takes the keyboard (`ToolSession.focusChoice`).
    func focusTree() {
        view.window?.makeFirstResponder(outline)
    }
    /// The title was clicked. Only ever fired when the summary stands for a
    /// node that has no row of its own.
    var onSelectTop: (() -> Void)?
    /// The title-row reveal button was clicked: show the node under the caret
    /// in the dump.
    var onRevealAtCaret: (() -> Void)?
    /// The DMI button, or one of its menu's stores, was chosen: show that
    /// store, by its place in `showDMIStores`'s list.
    var onShowDMIStore: ((Int) -> Void)?
    /// A link in the details to a node was clicked: unlike a click in the
    /// tree, the row may be in a branch not yet open, or not the one the
    /// outline has selected.
    var onFollowNode: ((NodeID) -> Void)?
    /// A node's Open item was chosen: the node itself, or its body alone
    /// (`Design/FRAGMENT_PANELS_PLAN.md`).
    var onOpenNode: ((NodeID, Bool) -> Void)?
    /// **Open with Code** was chosen for an analyzed image: the module's bytes
    /// and its stored code in one fragment panel.
    var onOpenCode: ((NodeID) -> Void)?
    /// A module file's (i) was clicked: the analysed image whose summary it
    /// shows, and the button to show it beside.
    var onModuleInfo: ((NodeID, NSView) -> Void)?
    /// The (i) on an EC image's row: what the image is, read from its bytes.
    var onECImageInfo: ((NodeID, NSView) -> Void)?
    /// A node's Save As item was chosen: the node itself, or its body alone.
    var onSaveNode: ((NodeID, Bool) -> Void)?

    /// A flagged node's Fix Checksum menu item was chosen.
    var onFixChecksum: ((NodeID) -> Void)?
    /// A node in a Top Swap block asked for its twin in the other block.
    var onGoToTopSwapCounterpart: ((NodeID) -> Void)?
    /// A detail table's row named bytes that are not one node: outline them
    /// in the dump, under the name, and leave the focus where it is.
    var onOutlineRange: ((Range<UInt64>, String) -> Void)?
    /// A link to a code address of an analysed image was clicked.
    var onOpenCodeAt: ((NodeID, UInt64) -> Void)?
    /// A compressed section's Save Decompressed Body item was chosen.
    var onSaveDecompressed: ((NodeID) -> Void)?
    /// The same section's Open Decompressed Body item was chosen.
    var onOpenDecompressed: ((NodeID) -> Void)?
    /// A node's row was double-clicked: open what it holds
    /// (`UEFIPresenter.content(of:)`).
    var onOpenContent: ((NodeID) -> Void)?
    /// The Open Decompressed item of a bzip2 variable was chosen.
    var onOpenUnpacked: ((NodeID) -> Void)?
    /// The item that opens a LENV block decoded — from the block or from an
    /// entry in it — was chosen.
    var onOpenDecodedBlock: ((NodeID) -> Void)?
    /// Add Annotation… on a row: the node to annotate. Nil — no host that
    /// keeps annotations — leaves the item out.
    var onAnnotateNode: ((NodeID) -> Void)?
    /// The BIOS region's Compare with PFAT Update File item was chosen.
    var onCompareWithUpdate: ((NodeID) -> Void)?
    /// A row was opened or shut. What is open belongs to the file rather than
    /// to this panel, so the session writes it through to where the tree
    /// lives (`UEFITreeProviding.setOpenUEFIRows`).
    var onOpenRowsChanged: (() -> Void)?
    /// A row of the ME sub-tree was picked — its path under the ME region node.
    /// Kept apart from `onSelect` (a `NodeID`) because the two kinds of row
    /// resolve against different trees and the session keeps the two focuses
    /// apart too.
    var onSelectME: (([Int]?) -> Void)?
    /// An ME row was double-clicked: open it in a fragment panel, by its path
    /// in the ME tree.
    var onOpenME: (([Int]) -> Void)?
    /// The ME region node was opened: run the ME analysis (reusing the pane's
    /// cache) and open the row on the sub-tree it presents. The node is not
    /// expandable in the UEFI tree, so this is the only thing that opens it.
    var onOpenMERegion: ((NodeID) -> Void)?
    /// The ME analysis for the region node at `id` started or finished: the
    /// row shows a "Loading…" row while it runs, the way a slow UEFI branch
    /// does. `loading` is true when the analysis starts, false when it lands.
    var onMERegionLoading: ((NodeID, Bool) -> Void)?
    /// A search came round to the other end — going forward, when true. The
    /// session shows the same sign the hex view's find shows.
    var onSearchWrapped: ((Bool) -> Void)?
    /// The reader went to a match of the Contents search that is in the file:
    /// the dump selects its bytes.
    var onRevealMatch: ((Range<UInt64>) -> Void)?
    /// The reader double-clicked a match in decompressed or decoded bytes:
    /// the panel those bytes are read in opens with the match selected.
    var onOpenMatch: ((UEFIContentSearch.Match) -> Void)?

    /// The tree as one value, for everything that reads it rather than walks
    /// it: the summary line, the title fold, the detail panel. It is the
    /// pane's tree as materialized so far — the same nodes `tree` hands out,
    /// in a shape the pure target already knows how to read.
    private var image: UEFIImage?
    /// The pane's shared lazy tree — what the outline's rows and children come
    /// from, and what materializes a branch when a row is opened. Nil only
    /// before the first `show`, or when there is no file to read.
    private var tree: LazyUEFITree?
    /// The rows of the branch `childrenList` last listed, and what they were
    /// listed from.
    private var listedChildren: (id: NodeID, children: [UEFINode], showsEmptyPadding: Bool,
                                 showsSuperseded: Bool, rows: [Any])?
    /// Per store, the copies of its variables the tree leaves out and the
    /// copy each stands behind (`NvramVariableHistory.supersededCopies`), with
    /// the children they were read from — the same storage test as above.
    private var supersededByStore: [NodeID: (children: [UEFINode], copies: [NodeID: NodeID])] = [:]
    /// True while the tree's top level is still being worked out — a signature
    /// scan of a chip dump with no descriptor, which is the one thing about
    /// opening an image that is never instant. The outline shows one
    /// "Loading…" row for the duration.
    private var isBuilding = false
    /// A search asked for while the tree was still being read — the panel
    /// just switched on, the file just opened — run as soon as the tree is
    /// shown, not dropped. The bar says it is searching meanwhile.
    private var pendingSearch: (@MainActor () -> Void)?
    /// The tree as it is shown: the outline's top level and the root node the
    /// summary stands for, decided in the pure target. Kept from one show to
    /// the next so the data source reads the same top level the last show laid
    /// out.
    private var presented = UEFITreeDisplay.PresentedImage(title: nil, rows: [])
    /// Whether the tree lists empty padding — off until the reader turns it on
    /// from the tree's menu, and remembered like the panel's other settings.
    private(set) var showsEmptyPadding = ToolPanelFont.defaults.bool(forKey: showsEmptyPaddingKey)
    static let showsEmptyPaddingKey = "UEFIStructure.ShowsEmptyPadding"
    /// Whether the tree lists the copies of variables later entries replaced.
    /// Off unless asked for: on a board that writes a variable every boot
    /// they are nine rows in ten, and each one's history is in the detail of
    /// the copy that stands.
    private(set) var showsSupersededEntries = ToolPanelFont.defaults.bool(forKey: showsSupersededEntriesKey)
    static let showsSupersededEntriesKey = "UEFIStructure.ShowsSupersededEntries"
    private var focus: NodeID?
    /// The detail on screen, kept so the rows can be rebuilt at a new type
    /// size without waiting for the next parse — a zoom is not a re-read.
    private var detailShown: UEFINodeDetail = .empty
    private var detailSubject = ""
    /// The folding tables the reader has opened, by title — kept while the
    /// panel shows one file, so a table opened on one node is open on the
    /// next and stays open through a re-render; another file starts with
    /// every table as its definition says.
    private var unfoldedTables: Set<String> = []
    /// The sections open inside each table (a descriptor's strap words), by
    /// the table's title: kept as the tables are, across nodes.
    private var openTableSections: [String: Set<String>] = [:]
    /// The folding tables on screen, by title.
    private var tableFolds: [String: TableFold] = [:]

    /// A folding table on screen: its heading and triangle, what it lists,
    /// and its grid once built. A folded table's grid is not built until it
    /// is first opened: a descriptor's strap words are some three hundred
    /// cells, and building and laying them out was most of the quarter of a
    /// second a click on the descriptor took — for a grid nobody saw.
    private final class TableFold {
        let button: NSButton
        let heading: NSView
        let table: UEFIDetailTable
        var grid: NSView?

        init(button: NSButton, heading: NSView, table: UEFIDetailTable) {
            self.button = button
            self.heading = heading
            self.table = table
        }
    }
    /// The glossary entry the detail list's `?` opens, kept beside the detail
    /// itself so a re-render at a new type size keeps the button.
    private var detailTerm: HelpTermID?
    /// The GUID catalogue the names are read from. The session owns it — it
    /// downloads a fresh one in the background and passes it in on every show —
    /// so the tree shows the GUIDs themselves at first paint and the catalogue
    /// names once the download lands.
    private var catalogue: GuidsCatalogue = .empty
    /// True while the tree is being loaded from the model — a selection the
    /// code made is not news, and without this the panel selects, publishes,
    /// re-shows and selects again until the stack runs out.
    private var isShowingState = false
    /// The nodes whose checksums the last parse found wrong, keyed by node id.
    /// The red triangle before a name and the Fix Checksum menu item both ask
    /// it.
    private var badChecksums: [NodeID: Set<UEFIChecksumField>] = [:]
    /// The image nodes whose bytes have a usable stored code analysis
    /// (`Design/CODE_PANEL_PLAN.md`). The session fills it in the background;
    /// the tree only reads it while dressing a row.
    /// The image nodes with a stored code analysis, and how far each one's review has got.
    private var codeAnalysis: [NodeID: ToolRowMarks.CodeReadiness] = [:]
    /// Whose code each analysed module is, as its review set it.
    private var codeOrigins: [NodeID: ModuleOrigin] = [:]
    /// The analysed images whose stored analysis carries a description: their
    /// files wear the (i) that shows its summary.
    private var codeDescribed: Set<NodeID> = []
    /// The popover a module file's (i) opened, kept while it shows.
    private(set) var moduleSummaryPopover: ToolPanelModuleSummaryPopover?
    /// Whether the file is open for writing. Without it the Fix Checksum menu
    /// item stands down — the module would refuse anyway, but a greyed item
    /// says so before the click.
    private var canWrite = false
    /// One row object per path, so the outline is handed the same item for the
    /// same node every time (`UEFITreeRow`). Emptied when the tree is replaced
    /// or cut back, which is also when the outline's own expansion state stops
    /// meaning anything.
    private var rows: [NodeID: UEFITreeRow] = [:]
    /// The "Loading…" rows, one per branch being read, kept apart from the
    /// rows above so the two never hand out the same object for the same path.
    private var loadingRows: [NodeID: UEFITreeRow] = [:]
    /// The presented ME sub-tree — the rows the ME region node opens onto.
    /// Empty until the ME analysis has run (or was cached), which is why the
    /// region's row is shut on first paint and opens only once this is filled.
    private var meRoots: [MEANode] = []
    /// One row object per ME path, so the outline is handed the same item for
    /// the same ME node every time, the way `rows` does for the UEFI tree.
    private var meRows: [[Int]: MEOutlineRow] = [:]
    /// The ME row in focus, as its path under the ME region node — what the
    /// outline re-selects on a show and the detail and zone read back. Nil when
    /// the focus is a UEFI node or nothing.
    private var meFocus: [Int]?
    /// The ME region's analysis, in flight the moment the reader opened the
    /// row until it lands — the ME half of `opening`, kept apart because the
    /// analysis is run by the session rather than read by the tree. The row
    /// stays shut while it is in flight, and earns a "Loading…" row if it is
    /// slow enough, the way a UEFI branch does.
    private var meOpening: NodeID?
    /// Branches the reader has asked for and the tree has not answered yet,
    /// with the moment we asked. The row stays *shut* while one is in flight:
    /// opening it onto a "Loading…" row that is replaced a few milliseconds
    /// later is two animations over the same rows, and what that looks like is
    /// the whole table rippling.
    private var opening: [NodeID: Date] = [:]
    /// The branches slow enough to have earned a "Loading…" row.
    private var showingPlaceholder: Set<NodeID> = []
    /// How long a branch may take before the reader is told it is being read.
    /// Under this, the row simply opens when it is ready and no placeholder is
    /// ever drawn — which is the common case and the one that used to ripple.
    private static var placeholderDelay: TimeInterval { UEFIToolModule.loadingRowDelay }
    /// How long a row takes to open. Ours to choose, because every expansion
    /// here is the panel's own (`outlineView(_:shouldExpandItem:)` refuses the
    /// click and the panel opens the row when there is something in it), and
    /// it is the window during which nothing else may touch the table.
    private static let expandAnimation: TimeInterval = 0.25

    /// Changes to the table, run one at a time.
    ///
    /// A row opening is an animation, and so is a "Loading…" row giving way to
    /// what was under it. A change that lands on rows another is still moving
    /// leaves the outline animating towards a layout that no longer exists,
    /// and what that looks like is a wave running through the whole table. So
    /// they queue: each runs inside its own animation group, and the next
    /// starts when that group is done.
    private var queued: [(animated: Bool, body: @MainActor () -> Void)] = []
    private var isAnimating = false
    /// True while a key held back by `holdsKeyWhileChanging` is pressed: it
    /// has waited its turn, and is not held again.
    private var isPressingHeldKey = false
    /// Whether a refresh is already queued, and whether any of the shows it
    /// stands for moved rows. One refresh serves however many shows land while
    /// an animation runs.
    /// The top level as the outline last counted it. What `topLevelRows`
    /// reads changes the moment a show lands, but the outline is reloaded only
    /// when its turn in the queue comes (`queueRefresh`); a layout pass in
    /// between asks for rows by the count it already holds, and has to get
    /// that many. So the rows are taken when the outline counts them, and
    /// handed out from here until it counts again.
    private var countedTopLevelRows: [Any] = []

    private var queuedRefresh: Bool?

    private let summaryLabel = NSTextField(labelWithString: "")
    /// What the app put after the image's name (`UEFIToolModule.makeTitleStatus`).
    private(set) var titleStatus: NSView?
    /// The title row's right-hand button: reveal in the tree the node under
    /// the caret in the dump. Same glyph as the toolbar's Go To, because it is
    /// the same act — go where the caret points — pointed at the tree instead
    /// of the dump.
    /// Replaces the question `askToShowEmptyPadding` puts to the reader; the
    /// answer is whether to show the rows. Tests set it.
    var emptyPaddingQuestion: ((@escaping (Bool) -> Void) -> Void)?

    private let revealButton = NSButton()
    /// What the tree leaves out — empty padding, the copies later entries
    /// replaced — as a menu under one icon left of the reveal button. Ticked
    /// out in the title row, the choices took the width the image's name
    /// needs; they are set once and seldom changed, so a click away is near
    /// enough. The icon is tinted while the tree lists anything it leaves out
    /// by default, so a longer tree than usual says why.
    private let filterButton = NSButton()
    /// Opens and shuts the search bar: left of the filter, the same quiet icon.
    private let searchButton = NSButton()
    /// Goes to where the image keeps the board's identity — Lenovo's DMI
    /// store, ASUS's GPNV — however deep in the tree it lies. Left of the
    /// search, and there only when the image has one: a button that can only
    /// say "none here" is a button on every dump of every other board. A
    /// badge with the word, not a glyph.
    private let dmiButton = UEFIDMIBadgeButton()
    private var dmiButtonWidth: NSLayoutConstraint?
    private var dmiButtonGap: NSLayoutConstraint?
    /// The stores the button goes to, in file order.
    private var dmiStores: [DMIStore] = []
    private let searchBar = UEFISearchBar()
    /// What the search has opened in the tree and owes a closing.
    private var searchOpenings = UEFISearchOpenings()
    /// The match the search last stood on: where it goes on from, until the
    /// reader selects another row. Shutting the branch it is in takes the
    /// selection away, but not the place.
    private var searchCursor: NodeID?
    /// True while the panel itself opens a row — a reveal, a restore, a
    /// search, a branch arriving — so the outline's notice is told apart from
    /// a row the reader opened.
    private var isPanelExpanding = false
    /// True while the selection being reported is the reader's own — a click
    /// or a key moved it — rather than one the panel made (a search match, a
    /// reveal), which reports itself in the middle of its own work.
    private(set) var isReportingReadersSelection = false
    /// True while the panel itself is folding a row (`panelCollapses`): a
    /// fold of the panel's own is not the reader's, and is not held back to
    /// keep the scroll still (`foldsBeforeScrolling`).
    private var isPanelCollapsing = false
    /// Rows the reader opened whose branch was still being read: once it is
    /// there, the tree scrolls to show it.
    private var openedByReader: Set<NodeID> = []
    /// Which search is the current one: a new ask, a changed query or a new
    /// tree makes the number move on, and a search still reading branches
    /// finds itself out of date and stops.
    private var searchRun = 0
    /// The query the panel last saw, so a change is told from a repeat.
    private var shownQuery: UEFITreeQuery

    /// This panel's search, which no other panel follows
    /// (`UEFISearchState`): a window's, or — `isInPart` — a part panel's,
    /// which starts shut.
    let searchState: UEFISearchState
    private var searchObserver: NSObjectProtocol?
    /// The Contents search running, if one is.
    private var contentSearch: Task<Void, Never>?
    /// What the Contents search last found, row for row with its list, and
    /// the tree it was found in.
    private var contentMatches: [UEFIContentSearch.Match] = []
    private weak var contentMatchesTree: LazyUEFITree?
    /// The Contents search's results panel, under the tree — as the dump's
    /// Search Results are under the dump — and the split that holds the two.
    let contentResults = UEFIContentResultsView()
    private let treeSplit = ALSplitView()
    private var splitterBelowSummary: NSLayoutConstraint?
    private var splitterBelowBar: NSLayoutConstraint?
    private let paddingItem = NSMenuItem(title: L("Show Empty Padding"), action: nil, keyEquivalent: "")
    private let supersededItem = NSMenuItem(title: L("Show Superseded Entries"), action: nil, keyEquivalent: "")
    private let outline = UEFIOutlineView()
    private let outlineScroll = NSScrollView()
    /// The tree and its legend, as one pane of the splitter: the legend
    /// explains the rows, and opens into the tree's room rather than the
    /// detail's.
    private let treePane = NSView()
    private let legend = ToolRowMarksLegend(panel: "UEFIStructure", marks: UEFITreeMarks.legendMarks)
    private static let rowViewIdentifier = NSUserInterfaceItemIdentifier("uefiRow")
    /// The detail list in its pane, and the large view Space opens it into.
    let detailPane = ToolDetailPane()
    private var detail: ToolDetailScroll { detailPane.detail }
    private let splitter = ALSplitView()
    private let noticeLabel = NSTextField(labelWithString: "")
    private let progressBar = NSProgressIndicator()
    private let bottomRow = NSStackView()
    /// The panel draws at the app's zoom (`ToolPanelFont`); this is what tells
    /// it the zoom moved.
    private var zoomObserver: NSObjectProtocol?
    /// Settings ▸ Code Analysis switching the readiness circle on or off.
    private var readinessObserver: NSObjectProtocol?

    private enum Column {
        static let name = NSUserInterfaceItemIdentifier("name")
        static let type = NSUserInterfaceItemIdentifier("type")
        static let subtype = NSUserInterfaceItemIdentifier("subtype")
    }

    /// What each column was laid out at — a width for text at
    /// `ToolPanelFont.designSize`, scaled from there to the size the zoom is
    /// at.
    ///
    /// Type and Subtype are as wide as the words they hold and no wider: what
    /// they say is one short word on almost every row ("Volume", "Section",
    /// "Driver", "Free space"), and the few long ones — "FlashDeviceMap store"
    /// — are not worth two columns of empty space on every other row. Name is
    /// the column with something to say, so it gets the rest: the widest thing
    /// in the tree is a GUID or a catalogue name, and a truncated one is the
    /// row the reader came for.
    ///
    /// Both are as narrow as they can be and still hold the longest word a
    /// normal row puts in them — "Free space" and "Empty (FFh)", measured at
    /// the design size with the cell's own 2-point insets — so taking another
    /// few points off either would start truncating the rows that are there on
    /// every dump.
    private static let nameWidth: CGFloat = 319
    private static let typeWidth: CGFloat = 62
    private static let subtypeWidth: CGFloat = 69

    /// The size the widths on screen were scaled for. A zoom moves them by
    /// what has changed since, so a column the user dragged keeps the width
    /// they gave it rather than snapping back to the design's.
    private var columnWidthSize = ToolPanelFont.designSize

    /// `isInPart`: the panel is a part panel's, and its search starts shut.
    init(isInPart: Bool = false) {
        searchState = isInPart ? .forPart() : .forWindow()
        shownQuery = searchState.query
        super.init(nibName: nil, bundle: nil)
        searchBar.state = searchState
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 520))
        view.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = ToolPanelFont.body(weight: .medium)
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        // The title names the image, not a row: the one root the tree folded
        // into it is selected by a click as its row would. Without a root to
        // fold, the title is not clickable — the module guards.
        summaryLabel.addGestureRecognizer(
            NSClickGestureRecognizer(target: self, action: #selector(summaryClicked))
        )

        // Borderless and quiet, like every other icon control in a panel
        // header: the glyph carries the meaning, not a bezel.
        // help: panel.uefi.reveal
        revealButton.image = NSImage(
            systemSymbolName: "dot.scope",
            accessibilityDescription: L("Reveal node at caret")
        )
        revealButton.symbolConfiguration = NSImage.SymbolConfiguration(
            pointSize: 12, weight: .regular
        )
        revealButton.isBordered = false
        revealButton.imagePosition = .imageOnly
        revealButton.contentTintColor = .secondaryLabelColor
        ControlHelp.describe(revealButton, L("Show the node under the caret in the tree"))
        revealButton.target = self
        revealButton.action = #selector(revealClicked)
        revealButton.translatesAutoresizingMaskIntoConstraints = false

        // help: panel.uefi.filter
        filterButton.image = NSImage(
            systemSymbolName: "line.3.horizontal.decrease.circle",
            accessibilityDescription: L("Filter")
        )
        filterButton.symbolConfiguration = revealButton.symbolConfiguration
        filterButton.isBordered = false
        filterButton.imagePosition = .imageOnly
        ControlHelp.describe(filterButton, name: L("Filter"), tooltip: L("Choose what the tree lists"))
        filterButton.target = self
        filterButton.action = #selector(filterClicked)
        filterButton.translatesAutoresizingMaskIntoConstraints = false

        // help: panel.uefi.dmi-area
        ControlHelp.describe(dmiButton, name: L("Show DMI Area"),
                             tooltip: L("Show in the tree where the image keeps the board's serial number, UUID and model"))
        dmiButton.target = self
        dmiButton.action = #selector(dmiClicked)
        dmiButton.translatesAutoresizingMaskIntoConstraints = false
        dmiButton.isHidden = true

        // help: panel.uefi.search
        searchButton.image = NSImage(
            systemSymbolName: "magnifyingglass",
            accessibilityDescription: L("Search the tree")
        )
        searchButton.symbolConfiguration = revealButton.symbolConfiguration
        searchButton.isBordered = false
        searchButton.imagePosition = .imageOnly
        ControlHelp.describe(searchButton, name: L("Search the tree"),
                             tooltip: L("Look for a node by its name, its GUID or its type"))
        searchButton.target = self
        searchButton.action = #selector(searchClicked)
        searchButton.translatesAutoresizingMaskIntoConstraints = false
        searchBar.onSearch = { [weak self] direction in self?.search(direction) }
        searchBar.onStop = { [weak self] in self?.stopSearching() }
        searchBar.onFindAll = { [weak self] in self?.findAllContents() }
        searchBar.onClose = { [weak self] in self?.searchState.isOpen = false }
        contentResults.onChoose = { [weak self] index in self?.goToContentMatch(index) }
        contentResults.onOpen = { [weak self] index in self?.openContentMatch(index) }
        contentResults.onStop = { [weak self] in self?.stopSearching() }
        contentResults.onClose = { [weak self] in self?.closeContentResults() }

        paddingItem.target = self
        paddingItem.action = #selector(paddingItemClicked)
        ControlHelp.describe(paddingItem, L("List the padding nobody wrote to — erased bytes between structures"))
        // help: panel.uefi.superseded-entries
        supersededItem.target = self
        supersededItem.action = #selector(supersededItemClicked)
        ControlHelp.describe(supersededItem, L("List the copies of variables that later entries replaced — their history is in the detail of the copy that stands"))
        let filterMenu = NSMenu()
        filterMenu.autoenablesItems = false
        filterMenu.addItem(paddingItem)
        filterMenu.addItem(supersededItem)
        // A right click opens it too, as a button with a menu does.
        filterButton.menu = filterMenu
        updateFilter()
        // The title gives way: a long image name truncates before it runs
        // under the buttons.
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        configureOutline()

        outlineScroll.hasVerticalScroller = true
        outlineScroll.hasHorizontalScroller = true
        outlineScroll.autohidesScrollers = true
        outlineScroll.borderType = .bezelBorder
        outlineScroll.translatesAutoresizingMaskIntoConstraints = false
        outlineScroll.documentView = outline

        // Top: the tree. Bottom: the detail. The divider is the user's to
        // move. `ALSplitView` places its panes by frame from its own bounds, so
        // the third the detail starts with is a policy rather than a position
        // measured off a view that has not been laid out yet.
        splitter.isVertical = false
        splitter.dividerThickness = 1
        splitter.translatesAutoresizingMaskIntoConstraints = false
        treePane.translatesAutoresizingMaskIntoConstraints = false
        // The list over its legend, with the legend's edges breakable against
        // a pane that is still zero-sized while the panel opens.
        legend.install(below: outlineScroll, in: treePane)
        legend.onShowMarkingsChanged = { [weak self] _ in self?.updateRowMarks() }
        // The tree over the Contents search's results, shut to nothing until
        // a search opens them.
        treeSplit.isVertical = false
        treeSplit.dividerThickness = 1
        treeSplit.addPane(treePane)
        treeSplit.addPane(contentResults)
        treeSplit.setPaneLayout(.fill, at: 0)
        treeSplit.setPaneLayout(.fixed(0), at: 1)
        // Shut, it is hidden too: a pane of no height leaves its header and
        // list with no size the layout can solve.
        contentResults.isHidden = true
        splitter.addPane(treeSplit)
        splitter.addPane(detailPane)
        detailPane.attach(to: outline)
        // A match is a node of the tree, and its row shows that node's detail:
        // Space on the results opens it large as it does on the tree.
        detailPane.attach(also: contentResults.table)
        splitter.setPaneLayout(.fill, at: 0)
        splitter.setPaneLayout(.proportional(1.0 / 3), at: 1)

        noticeLabel.font = ToolPanelFont.body()
        noticeLabel.textColor = .secondaryLabelColor
        noticeLabel.lineBreakMode = .byWordWrapping
        noticeLabel.maximumNumberOfLines = 2
        noticeLabel.translatesAutoresizingMaskIntoConstraints = false
        noticeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        progressBar.style = .bar
        progressBar.isIndeterminate = true
        progressBar.controlSize = .small
        progressBar.translatesAutoresizingMaskIntoConstraints = false

        bottomRow.orientation = .horizontal
        bottomRow.alignment = .centerY
        bottomRow.spacing = 8
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        bottomRow.addArrangedSubview(noticeLabel)

        view.addSubview(summaryLabel)
        view.addSubview(dmiButton)
        view.addSubview(searchButton)
        view.addSubview(filterButton)
        view.addSubview(revealButton)
        view.addSubview(searchBar)
        view.addSubview(splitter)
        view.addSubview(bottomRow)

        // The app's server sign right after the image's name; the name
        // truncates before it, and it before the buttons at the right end.
        // help: panel.uefi.server
        let titleStatus = UEFIToolModule.makeTitleStatus?()
        if let titleStatus {
            titleStatus.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(titleStatus)
            self.titleStatus = titleStatus
        }
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // Hidden, the button takes no room and leaves no gap.
        let dmiWidth = dmiButton.widthAnchor.constraint(equalToConstant: 0)
        let dmiGap = dmiButton.trailingAnchor.constraint(equalTo: searchButton.leadingAnchor, constant: 0)
        dmiButtonWidth = dmiWidth
        dmiButtonGap = dmiGap
        let barWidth = progressBar.widthAnchor.constraint(equalToConstant: 150)
        barWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            summaryLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            summaryLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            // The button owns the title row's right end; a long image name
            // truncates before it rather than running under it.
            (titleStatus ?? summaryLabel).trailingAnchor.constraint(
                lessThanOrEqualTo: dmiButton.leadingAnchor, constant: -8
            ),
            dmiWidth,
            dmiGap,
            dmiButton.heightAnchor.constraint(equalToConstant: 18),
            dmiButton.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor),
            searchButton.widthAnchor.constraint(equalToConstant: 18),
            searchButton.heightAnchor.constraint(equalToConstant: 18),
            searchButton.trailingAnchor.constraint(equalTo: filterButton.leadingAnchor, constant: -4),
            searchButton.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor),
            filterButton.widthAnchor.constraint(equalToConstant: 18),
            filterButton.heightAnchor.constraint(equalToConstant: 18),
            filterButton.trailingAnchor.constraint(equalTo: revealButton.leadingAnchor, constant: -4),
            filterButton.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor),

            // A small square: the glyph is 12 point, and a button the size of
            // its image alone would be a needlessly thin thing to hit.
            revealButton.widthAnchor.constraint(equalToConstant: 18),
            revealButton.heightAnchor.constraint(equalToConstant: 18),
            revealButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            revealButton.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor),

            searchBar.topAnchor.constraint(equalTo: summaryLabel.bottomAnchor, constant: 8),
            searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            splitter.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            splitter.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            splitter.bottomAnchor.constraint(equalTo: bottomRow.topAnchor, constant: -6),

            bottomRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            bottomRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            bottomRow.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            barWidth
        ])
        if let titleStatus {
            NSLayoutConstraint.activate([
                titleStatus.leadingAnchor.constraint(equalTo: summaryLabel.trailingAnchor, constant: 6),
                titleStatus.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor)
            ])
        }

        // The tree starts under the title, or under the search bar while it is
        // open; one of the two is always in force.
        splitterBelowSummary = splitter.topAnchor.constraint(equalTo: summaryLabel.bottomAnchor, constant: 6)
        splitterBelowBar = splitter.topAnchor.constraint(equalTo: searchBar.bottomAnchor, constant: 10)
        applySearchVisibility()
        searchObserver = NotificationCenter.default.addObserver(
            forName: UEFISearchSettings.didChange, object: searchState, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.searchSettingsChanged() }
        }

        zoomObserver = ToolPanelFont.observeZoom { [weak self] in
            self?.applyPanelFont()
        }
        // The cells read the switch as they are drawn: the rows only have to
        // be drawn again.
        readinessObserver = CodeReadinessDisplay.observe { [weak self] in
            self?.redrawRows()
        }
    }

    deinit {
        if let readinessObserver {
            NotificationCenter.default.removeObserver(readinessObserver)
        }
        if let zoomObserver {
            NotificationCenter.default.removeObserver(zoomObserver)
        }
        if let searchObserver {
            NotificationCenter.default.removeObserver(searchObserver)
        }
    }

    /// Re-reads the panel's type size and puts everything on screen at it: the
    /// two lines around the splitter, the tree's rows and header, and the
    /// detail's own rows — which are views built per field, so they have to be
    /// rebuilt rather than restyled.
    private func applyPanelFont() {
        summaryLabel.font = ToolPanelFont.body(weight: .medium)
        noticeLabel.font = ToolPanelFont.body()
        searchBar.applyFont()
        contentResults.applyFont()
        ToolPanelTable.apply(to: outline)
        applyColumnWidths()
        redrawRows()
        renderDetail(detailShown, subject: detailSubject)
    }

    /// Draws the rows again — their cells and their row views — without
    /// asking the data source for the tree. What changed is how a row looks
    /// (the zoom, a display switch), not which rows there are.
    ///
    /// Not `reloadData()`: that re-reads the tree from the top and forgets
    /// every row the reader had opened, so a zoom step shut the whole tree and
    /// the reveal of the selection then opened its way back, one animated
    /// level at a time — more than a second on a real dump, with every other
    /// open branch lost. Only the rows on screen have views, so this costs what
    /// the screen holds, not what the tree holds.
    func redrawRows() {
        // The rows that have views, not every row: asking for all of them
        // walks the whole open tree (tens of milliseconds on a dump of a
        // thousand rows) to reach the few dozen a screen holds. A row with no
        // view yet is configured when it scrolls in, at the size then in force.
        var built = IndexSet()
        outline.enumerateAvailableRowViews { _, row in built.insert(row) }
        outline.reloadData(forRowIndexes: built,
                           columnIndexes: IndexSet(integersIn: 0..<outline.numberOfColumns))
        updateRowMarks()
    }

    /// Moves the columns to the size on screen — the widths grow and shrink
    /// with the type, since a column that does not is a column whose text no
    /// longer fits it.
    private func applyColumnWidths() {
        let size = ToolPanelFont.size
        guard size != columnWidthSize else { return }
        ToolPanelTable.scaleColumnWidths(of: outline, by: size / columnWidthSize)
        columnWidthSize = size
    }

    private func configureOutline() {
        outline.style = .inset
        // An opened row's indentation comes out of the Name column rather than
        // widening it: widened, the outline outgrows its scroll view, and the
        // inset style's margins — and the rounded selection — scroll off the
        // edges (the system's own behaviour, Finder's list view does the same).
        outline.autoresizesOutlineColumn = false
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = false
        // The column order is the design's, not a drag target.
        outline.allowsColumnReordering = false
        outline.dataSource = self
        outline.delegate = self
        // A right-click is answered here rather than with a `menu` assigned to
        // the view: a plain menu pops over a clean row too, and this panel's
        // whole contextual menu is the one item a flagged row earns.
        outline.onContextMenu = { [weak self] event in self?.contextMenu(for: event) }
        // A click on the row that is already the selection publishes its zone,
        // exactly as a click that moved the selection would — the outline only
        // reports that second kind itself (see `UEFIOutlineView`).
        outline.onRowReclick = { [weak self] row in self?.chooseNode(atRow: row) }
        // A double click opens what the row holds as a panel over the dump.
        outline.onRowDoubleClick = { [weak self] row in self?.openContent(atRow: row) }
        outline.holdsKey = { [weak self] event in self?.holdsKeyWhileChanging(event) ?? false }

        let name = NSTableColumn(identifier: Column.name)
        name.title = L("Name")
        name.width = Self.nameWidth
        // Draggable, and the one column that also takes the slack when the
        // panel is resized. Without `.userResizingMask` a column cannot be
        // dragged at all, whatever `allowsColumnResizing` says.
        name.resizingMask = [.autoresizingMask, .userResizingMask]
        outline.addTableColumn(name)
        outline.outlineTableColumn = name

        let type = NSTableColumn(identifier: Column.type)
        type.title = L("Type")
        type.width = Self.typeWidth
        type.resizingMask = .userResizingMask
        outline.addTableColumn(type)

        let subtype = NSTableColumn(identifier: Column.subtype)
        subtype.title = L("Subtype")
        subtype.width = Self.subtypeWidth
        subtype.resizingMask = .userResizingMask
        outline.addTableColumn(subtype)

        // The rows, the header and the widths — laid out just above for text at
        // `ToolPanelFont.designSize` — follow the app's zoom, so this comes
        // after the columns exist rather than with the rest of the tree's
        // setup.
        ToolPanelTable.apply(to: outline)
        applyColumnWidths()
    }

    // MARK: - A parse's progress

    /// Something is being read. Indeterminate on purpose: what the panel waits
    /// for now is a branch of the tree or a node's checksum, and neither
    /// reports a fraction of anything the reader would recognise.
    func showBusy() {
        guard progressBar.superview == nil else { return }
        bottomRow.addArrangedSubview(progressBar)
        progressBar.startAnimation(nil)
    }

    func endBusy() {
        guard progressBar.superview != nil else { return }
        progressBar.stopAnimation(nil)
        bottomRow.removeArrangedSubview(progressBar)
        progressBar.removeFromSuperview()
    }

    /// A line under the splitter — what happened, or what to do next.
    func say(_ text: String, asProblem: Bool = false) {
        noticeLabel.stringValue = text
        noticeLabel.textColor = asProblem ? SemanticColors.bad : SemanticColors.quiet
    }

    /// Everything the panel shows, in one call. `tree` is the pane's shared
    /// lazy tree — what the outline's rows are materialized from; `image` is
    /// the same tree as one value, which is what the summary line, the title
    /// fold and the detail panel read.
    ///
    /// `rowsChanged` says whether the *set* of rows can have moved. A branch
    /// arriving is not one of these — the panel opens that row itself, in one
    /// animation — so the common shows (a checksum pass, the GUID catalogue, a
    /// selection) only re-render what is already there.
    func show(
        image: UEFIImage?,
        tree: LazyUEFITree?,
        focus: NodeID?,
        detail: UEFINodeDetail,
        /// What the `?` in the detail list's corner explains: the glossary
        /// entry for the node in focus. Decided by the session, which is what
        /// holds the node — the panel is handed a `UEFINodeDetail`, which is
        /// fields and has no kind to ask about.
        helpTerm: HelpTermID? = nil,
        catalogue: GuidsCatalogue,
        badChecksums: [NodeID: Set<UEFIChecksumField>],
        codeAnalysis: [NodeID: ToolRowMarks.CodeReadiness] = [:],
        codeOrigins: [NodeID: ModuleOrigin] = [:],
        codeDescribed: Set<NodeID> = [],
        canWrite: Bool,
        isBuilding: Bool,
        rowsChanged: Bool,
        meRoots: [MEANode] = [],
        meFocus: [Int]? = nil
    ) {
        // A different tree is a different file: the rows standing for the old
        // one's paths mean nothing now, and the outline's memory of which of
        // them were open means nothing either. The ME sub-tree goes with it —
        // it is built from this file's ME region, and a new file has its own.
        if tree !== self.tree {
            rows.removeAll()
            loadingRows.removeAll()
            meRows.removeAll()
            // The loading latches are keyed by path, and a new file's rows have
            // the same paths: its ME region would inherit the last file's dead
            // "Loading…" row. Both go with the rows they stood for.
            showingPlaceholder.removeAll()
            meOpening = nil
            supersededByStore.removeAll()
            listedChildren = nil
            // A fold the last file's reader opened belongs to that file: every
            // table of this one starts as its definition says — the strap
            // tables, PCH and CPU alike, folded until asked for.
            unfoldedTables.removeAll()
            openTableSections.removeAll()
            // What the search opened was in the last file's tree.
            cancelSearch()
            searchOpenings.release()
            searchCursor = nil
            showContentMatches([], total: 0, scope: nil, in: nil)
        }
        self.image = image
        self.tree = tree
        self.focus = focus
        self.catalogue = catalogue
        self.badChecksums = badChecksums
        self.codeAnalysis = codeAnalysis
        self.codeOrigins = codeOrigins
        self.codeDescribed = codeDescribed
        self.canWrite = canWrite
        self.isBuilding = isBuilding
        self.meRoots = meRoots
        self.meFocus = meFocus
        // Without a tree there is nothing to reveal the caret into.
        revealButton.isEnabled = image != nil
        isShowingState = true
        defer { isShowingState = false }

        presented = image.map(UEFITreeDisplay.present)
            ?? UEFITreeDisplay.PresentedImage(title: nil, rows: [])
        summaryLabel.stringValue = UEFITreeDisplay.summary(of: image, in: Localization.appLanguage)
        searchBar.showsMENote = presented.rows.contains(where: isMERegion)
        updateSummaryEmphasis()
        // What the protected ranges in the summary cannot say (§8).
        if let ranges = image?.protectedRanges, !ranges.ranges.isEmpty {
            summaryLabel.toolTip = [summaryLabel.toolTip, UEFIDetail.protectionCaveat.text]
                .compactMap { $0 }.joined(separator: "\n\n")
        }
        detailTerm = helpTerm
        renderDetail(detail, subject: focus?.description ?? "")
        queueRefresh(rowsChanged: rowsChanged)
        // After the refresh just queued: the search walks the rows it lays out.
        if let search = pendingSearch, tree != nil, !isBuilding {
            pendingSearch = nil
            DispatchQueue.main.async { search() }
        }
    }

    /// A new focus, and nothing else: the detail is drawn for it and the
    /// title's emphasis follows it. The tree is not presented again and no
    /// row of the table is reloaded — a row draws nothing that depends on the
    /// focus, and the selection is already where the reader put it. Doing the
    /// whole of `show` on every step of an arrow key held down walked the
    /// whole image and rebuilt every row on screen, and the table stuttered.
    ///
    /// False, and nothing done, when the panel is not showing `tree` as it
    /// is: the caller shows it whole instead.
    func showSelection(of tree: LazyUEFITree, focus: NodeID?, detail: UEFINodeDetail,
                       helpTerm: HelpTermID?, meFocus: [Int]?) -> Bool {
        guard tree === self.tree, !isBuilding else { return false }
        self.focus = focus
        self.meFocus = meFocus
        detailTerm = helpTerm
        renderDetail(detail, subject: focus?.description ?? "")
        updateSummaryEmphasis()
        return true
    }

    /// The table half of a show, queued behind whatever the outline is
    /// animating. Everything it reads is already stored above, so a refresh
    /// that runs a moment later draws the latest state rather than the state
    /// its own show was called with — which is why several shows arriving
    /// during one animation collapse into one refresh.
    private func queueRefresh(rowsChanged: Bool) {
        if let already = queuedRefresh {
            queuedRefresh = already || rowsChanged
            return
        }
        queuedRefresh = rowsChanged
        enqueue(animated: false) { [weak self] in
            guard let self else { return }
            let rowsChanged = self.queuedRefresh ?? false
            self.queuedRefresh = nil
            self.refreshTheOutline(rowsChanged: rowsChanged)
            self.updateRowMarks()
        }
    }

    private func refreshTheOutline(rowsChanged: Bool) {
        isShowingState = true
        defer { isShowingState = false }

        if rowsChanged {
            outline.reloadData()
        } else {
            // Only what the rows *say* changed — a checksum pass landing, the
            // GUID catalogue arriving, a new selection. Re-rendering the cells
            // leaves the row set alone.
            outline.reloadData(
                forRowIndexes: IndexSet(integersIn: 0..<outline.numberOfRows),
                columnIndexes: IndexSet(integersIn: 0..<outline.numberOfColumns)
            )
        }

        bindScrollRequest()

        // The ME focus is the sub-tree's half of the selection: it reveals its
        // own row, not a UEFI node. The two focuses are apart, so only one is
        // in play at a time.
        if let meFocus {
            revealME(meFocus)
            return
        }

        // The focus is the root the tree folded into the title: it has no row
        // to select, and the title already stands for it in accent colour, so
        // there is nothing to do to the tree.
        if presented.title != nil, focus == presented.title?.id {
            scrollRequest = nil
            outline.deselectAll(nil)
            return
        }

        guard let focus, let tree, tree.node(focus) != nil else {
            scrollRequest = nil
            outline.deselectAll(nil)
            return
        }
        reveal(focus, in: tree)
    }

    /// The ME sub-tree's half of `reveal`: selects and scrolls to the row at
    /// `path`. Its ancestors are the ME region node and the rows above it in
    /// the sub-tree — opened on the way the UEFI reveal opens its own — so the
    /// row exists by the time a selection is asked to land on it.
    private func revealME(_ path: [Int]) {
        // Taken here rather than where the row is found: a reveal that ends
        // early still answers the request, which must not wait for a later
        // show to scroll for.
        let scrollsAnyway = takeScrollRequest(for: .me(path))
        guard !path.isEmpty else {
            deselectForShow()
            return
        }
        // Open every ME ancestor the row sits under. The sub-tree is a value,
        // so an ancestor's children are always in hand and each opens at once —
        // unlike a UEFI branch, which may still be reading.
        for depth in 1..<path.count {
            let index = outline.row(forItem: meRow(Array(path.prefix(depth))))
            guard index >= 0 else { return }
            let item = outline.item(atRow: index)
            if !outline.isItemExpanded(item) {
                panelExpands { outline.expandItem(item) }
            }
        }
        let row = outline.row(forItem: meRow(path))
        guard row >= 0 else {
            deselectForShow()
            return
        }
        // The same rule the UEFI half's `selectAndScroll` keeps: a show that
        // finds the row where it already was does not move the table — unless
        // the reader asked to be shown it.
        guard outline.selectedRow != row else {
            if scrollsAnyway { outline.scrollRowToVisible(row) }
            return
        }
        outline.scrollRowToVisible(row)
        // The selection is the panel's own doing, not the reader's, so it must
        // not read back as a click — the same reason `reveal` sets this around
        // its own selection. This reaches here from inside a scope that may
        // already hold it, so it is put back as it was found rather than
        // cleared.
        let wasShowingState = isShowingState
        isShowingState = true
        defer { isShowingState = wasShowingState }
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    /// Clears the outline's selection without the panel reading it back as the
    /// reader having picked nothing, which would drop the focus and publish an
    /// empty zone map off a path that merely stopped resolving.
    private func deselectForShow() {
        let wasShowingState = isShowingState
        isShowingState = true
        defer { isShowingState = wasShowingState }
        outline.deselectAll(nil)
    }

    /// The ME analysis has landed for the region node at `id`: open its row onto
    /// the sub-tree it presents, then settle the selection on the row `preferred`
    /// names while it resolves — else on the ME focus, else on the first root, so
    /// an open always lands somewhere. The region row is a UEFI row, so it opens
    /// through the UEFI path; the sub-tree it opens onto is the ME half, and the
    /// selection that follows it is a ME reveal.
    func openMERegion(_ id: NodeID, settlingOn preferred: [Int]? = nil) {
        expandRow(id, then: { [weak self] in
            guard let self else { return }
            let settled = [preferred, self.meFocus].compactMap { $0 }
                .first { self.meNode(of: self.meRow($0)) != nil }
                ?? self.meRoots.first?.path
            guard let settled else {
                // Nowhere to land: a reveal that asked to be shown its row is
                // over, and the next show is not it.
                if self.scrollRequest == .next { self.scrollRequest = nil }
                return
            }
            self.revealME(settled)
            // The panel chose this row, so the session is told outright rather
            // than the outline being asked. A selection read back off the
            // delegate is one the panel mistakes for a click; and guarding that
            // read-back the way the UEFI half's `reveal` does — which is what
            // `revealME` now does — would leave the row highlighted with no
            // detail and no zones behind it.
            self.onSelectME?(settled)
        })
    }

    // MARK: - One change to the table at a time

    /// A key that moves through the tree, pressed while the table is still
    /// changing — a row opening or folding, the scroll that goes with it —
    /// waits its turn behind the change and is pressed then, in order.
    ///
    /// Pressed at once, it moved from the table as it was: the row opening
    /// had not got its rows yet, so Down went past them to the next row, which
    /// by the time the change landed could be off the screen. A key is not
    /// dropped either — the reader pressed it — only put where it means what
    /// the reader meant.
    private func holdsKeyWhileChanging(_ event: NSEvent) -> Bool {
        guard !isPressingHeldKey, isAnimating || !queued.isEmpty,
              Self.navigationKeys.contains(event.keyCode) else { return false }
        enqueue(animated: false) { [weak self] in
            guard let self else { return }
            self.isPressingHeldKey = true
            defer { self.isPressingHeldKey = false }
            self.outline.keyDown(with: event)
        }
        return true
    }

    /// The arrows, Page Up and Down, Home and End.
    private static let navigationKeys: Set<UInt16> = [123, 124, 125, 126, 116, 121, 115, 119]

    private func enqueue(animated: Bool, _ body: @escaping @MainActor () -> Void) {
        queued.append((animated, body))
        runTheNextChange()
    }

    private func runTheNextChange() {
        guard !isAnimating, !queued.isEmpty else { return }
        let change = queued.removeFirst()
        isAnimating = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = change.animated ? Self.expandAnimation : 0
            change.body()
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isAnimating = false
                self.runTheNextChange()
            }
        }
    }

    /// Selects and scrolls to `nodeID`'s row, expanding every ancestor first —
    /// through the tree (materializing a closed volume or region) and then in
    /// the outline itself. An ancestor's expansion finishes later than this
    /// call; either way, the selection lands once the whole path is as
    /// expanded as it can be.
    private func reveal(_ nodeID: NodeID, in tree: LazyUEFITree) {
        // Only while the node is still the focus: a reveal queued behind a
        // branch that was being read must not open the rows above a node the
        // reader — or the tree's search — has since moved away from, after
        // they were shut.
        expandAncestors(of: nodeID, in: tree, while: { [weak self] in self?.focus == nodeID }) { [weak self] in
            // Still the focus at the end of the way, too: the branches on the
            // way are read off the main actor, and by the time they land the
            // search or the reader may have chosen another node. The reveal
            // that selected the old one then took the selection back from the
            // new one — what the full show after every selection used to
            // paper over, by revealing the focus again.
            guard let self else { return }
            guard self.focus == nodeID, tree.node(nodeID) != nil else {
                // The row this reveal was asked to show is not the focus any
                // more: the request for it goes with it.
                if self.scrollRequest == .uefi(nodeID) { self.scrollRequest = nil }
                return
            }
            // The selection is the panel's own doing, not the reader's, so it
            // must not read back as a click — that would publish a zone and
            // scroll the dump away from the byte a reveal was asked about.
            self.isShowingState = true
            defer { self.isShowingState = false }
            self.selectAndScroll(to: nodeID)
        }
    }

    /// A row the reader asked to be shown (`scrollToFocusOnNextShow`): armed
    /// until the show that follows says which row that is, then tied to it.
    /// Tied, it is answered by the reveal that lands on that row, or dropped
    /// when a show moves the focus elsewhere — never left over for a later
    /// show that only redraws, which would move the table nobody asked to.
    private enum ScrollRequest: Equatable {
        case next
        case uefi(NodeID)
        case me([Int])
    }

    private var scrollRequest: ScrollRequest?

    /// The reader asked to be shown a row — the reveal button, **Show in
    /// Tree**, the DMI button — rather than the panel showing its focus again
    /// after a change. The reveal that follows scrolls to the row even when it
    /// finds it already selected, which a passive show must not do.
    func scrollToFocusOnNextShow() {
        scrollRequest = .next
    }

    /// The show's focus is known: an armed request is tied to it, and one tied
    /// to a row the focus has left is dropped.
    private func bindScrollRequest() {
        guard let request = scrollRequest else { return }
        let current = meFocus.map(ScrollRequest.me) ?? focus.map(ScrollRequest.uefi)
        if request == .next {
            scrollRequest = current
        } else if request != current {
            scrollRequest = nil
        }
    }

    /// Whether the reveal landing on `target` is one the reader asked for —
    /// answered once.
    private func takeScrollRequest(for target: ScrollRequest) -> Bool {
        guard let request = scrollRequest, request == .next || request == target else { return false }
        scrollRequest = nil
        return true
    }

    private func selectAndScroll(to nodeID: NodeID) {
        var row = outline.row(forItem: row(nodeID))
        // A copy the tree leaves out is shown by the row of the copy it stands
        // behind; its own detail stays up.
        if row < 0, !showsSupersededEntries, !nodeID.path.isEmpty,
           let store = tree?.node(NodeID(Array(nodeID.path.dropLast()))),
           let standing = supersededCopies(in: store)[nodeID] {
            row = outline.row(forItem: self.row(standing))
        }
        let scrollsAnyway = takeScrollRequest(for: .uefi(nodeID))
        guard row >= 0 else { return }
        // A show that finds the focus where it already was — a branch opening,
        // the checksum pass that follows it, an edit — is not a reason to move
        // the table. The reader may have scrolled somewhere else to look at
        // something, and the row this would scroll to is already the selection,
        // so there is nothing to select. A reveal or the DMI button is the
        // reader asking to see the row, though, and that one brings it back on
        // screen even when it is the selection already.
        guard outline.selectedRow != row else {
            if scrollsAnyway { outline.scrollRowToVisible(row) }
            return
        }
        outline.scrollRowToVisible(row)
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    /// The rows that are open, by the place in the tree each stands for.
    var openRows: Set<NodeID> {
        var open: Set<NodeID> = []
        for row in 0..<outline.numberOfRows {
            guard let item = outline.item(atRow: row), outline.isItemExpanded(item),
                  let treeRow = item as? UEFITreeRow, !treeRow.isLoading
            else { continue }
            open.insert(treeRow.id)
        }
        return open
    }

    /// Puts back the rows that were open when the reader last looked at this
    /// file, outermost first — a row cannot be opened before the row holding
    /// it is, and a branch that has been dropped since is read again on the
    /// way. Each waits for the one before it, so every row exists by the time
    /// its own turn comes.
    /// Opens every row of the top level, one level deep — what a part taken
    /// out of another file's tree is opened to show.
    func openTopLevelRows() {
        restoreOpenRows(Set(UEFITreeDisplay.listed(presented.rows, showsEmptyPadding: showsEmptyPadding).map(\.id)))
    }

    func restoreOpenRows(_ rows: Set<NodeID>) {
        openInTurn(rows.sorted { $0.path.count < $1.path.count }, from: 0)
    }

    private func openInTurn(_ rows: [NodeID], from index: Int) {
        guard index < rows.count else { return }
        let id = rows[index]
        guard let tree, let node = tree.node(id) else {
            openInTurn(rows, from: index + 1)
            return
        }
        guard node.children.isEmpty, node.isExpandable else {
            expandRow(id, then: { [weak self] in self?.openInTurn(rows, from: index + 1) })
            return
        }
        tree.expand(id) { [weak self] _ in
            guard let self else { return }
            self.expandRow(id, then: { [weak self] in self?.openInTurn(rows, from: index + 1) })
        }
    }

    /// Opens `id`'s row, when it has one — animated, and behind whatever the
    /// outline is already animating.
    ///
    /// Through the outline's own item, resolved when the change runs rather
    /// than when it is queued: an outline recognises only the object it is
    /// itself holding, and by the time this runs the rows may have moved.
    private func expandRow(_ id: NodeID, while wanted: (@MainActor () -> Bool)? = nil,
                           then done: (@MainActor () -> Void)? = nil) {
        enqueue(animated: true) { [weak self] in
            guard let self else { return }
            if wanted?() ?? true, let item = self.outlineItem(for: id) {
                self.panelExpands { self.outline.animator().expandItem(item) }
            }
            // Inside the same step, so whatever follows an opening sees the
            // rows it opened. A caller that runs when the opening is merely
            // *queued* is a caller looking at a table that has not changed yet
            // — which is how a reveal came to open the tree and select nothing.
            done?()
        }
    }

    /// Expands, in order, every ancestor of `nodeID` that the tree has not
    /// already expanded — a volume synchronously, a region once its
    /// background scan completes — calling `completion` exactly once the
    /// whole path is as far along as it can go. Stops early, without calling
    /// `completion` again, if a step's node cannot be found (the path no
    /// longer resolves — an edit moved or removed it).
    private func expandAncestors(
        of nodeID: NodeID, in tree: LazyUEFITree, while wanted: (@MainActor () -> Bool)? = nil,
        completion: @escaping () -> Void
    ) {
        func step(_ index: Int) {
            guard index < nodeID.path.count - 1 else { completion(); return }
            let partialID = NodeID(Array(nodeID.path.prefix(index + 1)))
            guard let ancestor = tree.node(partialID) else { completion(); return }
            guard ancestor.isExpandable, ancestor.children.isEmpty else {
                expandRow(partialID, while: wanted) { step(index + 1) }
                return
            }
            tree.expand(partialID) { [weak self] _ in
                guard let self else { return }
                self.expandRow(partialID, while: wanted) { step(index + 1) }
            }
        }
        step(0)
    }

    /// The title reads as clickable only when it stands for a folded root, and
    /// reads as *selected* when that root is the focus — the accent colour is
    /// the row the root would have got.
    private func updateSummaryEmphasis() {
        guard presented.title != nil else {
            summaryLabel.toolTip = nil
            summaryLabel.textColor = .labelColor
            return
        }
        summaryLabel.toolTip = L("Show the whole image in the dump")
        summaryLabel.textColor = focus == presented.title?.id ? .controlAccentColor : .labelColor
    }

    /// Rebuilds the detail list from the fields the pure target decided.
    /// The popover a row's (i) opened, so the next one closes it.
    private weak var fieldHelpPopover: UEFIFieldHelpPopover?

    private func renderDetail(_ node: UEFINodeDetail, subject: String) {
        detailShown = node
        detailSubject = subject
        tableFolds.removeAll()
        // What the `?` in the list's corner explains. Set before the early
        // return too: a node with no fields to list is still a node whose kind
        // the glossary can name.
        detail.setTerm(detailTerm)
        guard !node.fields.isEmpty else {
            detail.showPlaceholder(node.title.isEmpty
                ? L("Select a node to see what it is.")
                : node.title)
            return
        }
        // help: panel.uefi.copy-name
        // The title is selectable, as the fields under it are: the name is what
        // gets copied out of here most.
        // The rows the FIT and ME panels are filled with (`showRows`), their
        // text selectable across them: a bench copies an offset or a GUID out
        // of here, and a value it cannot select is one it has to retype. A
        // value that carries a status is drawn by its tone, as the ME panel
        // draws its own, so a checksum that does not check out reads here the
        // way a "Configured" reads there.
        let rows = detail.showRows(subject: subject, title: node.title, fields: node.fields.map {
            .init(label: $0.label, value: $0.tone.attributedValue($0.value), help: $0.help)
        })
        let fields = node.fields
        rows.onHelp = { [weak self] help, anchor in
            self?.fieldHelpPopover?.close()
            let links = fields.first { $0.help == help }?.links ?? []
            self?.fieldHelpPopover = UEFIFieldHelpPopover.show(help, links: links, from: anchor) { target in
                self?.follow(target)
            }
        }

        // What is this panel's own, under the rows.
        for table in node.tables { addTable(table) }
        if let picture = node.picture { addPicture(picture) }
        if let sound = node.sound { addSound(sound) }
    }

    /// The sound a node is, with a player under its rows, as wide as the list
    /// (`SoundPlayerView`). Bytes AVFoundation cannot play leave the rows as
    /// they are.
    // help: panel.uefi.sound-player
    private func addSound(_ bytes: [UInt8]) {
        guard let view = SoundPlayerView(wav: bytes) else { return }
        view.translatesAutoresizingMaskIntoConstraints = false
        if let above = detail.content.arrangedSubviews.last {
            detail.content.setCustomSpacing(12, after: above)
        }
        detail.content.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: detail.content.widthAnchor).isActive = true
    }

    /// The picture a node is, drawn under its rows: as wide as the list at
    /// most, never larger than its own pixels, in its own proportions, on a
    /// background a click changes (`PicturePreviewView`). Bytes
    /// AppKit cannot decode leave the rows as they are — the fields have
    /// already said what the parser read.
    // help: panel.uefi.picture-preview
    private func addPicture(_ bytes: [UInt8]) {
        guard let image = NSImage(data: Data(bytes)),
              let pixels = image.representations.first,
              pixels.pixelsWide > 0, pixels.pixelsHigh > 0
        else { return }
        let view = PicturePreviewView(image: image, hasAlpha: pixels.hasAlpha)
        view.translatesAutoresizingMaskIntoConstraints = false
        // Its own size is the image's in points, which is not what decides
        // here: the list's width and the pixels do.
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        if let above = detail.content.arrangedSubviews.last {
            detail.content.setCustomSpacing(12, after: above)
        }
        detail.content.addArrangedSubview(view)
        let natural = view.widthAnchor.constraint(equalToConstant: CGFloat(pixels.pixelsWide))
        natural.priority = .defaultLow
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(lessThanOrEqualTo: detail.content.widthAnchor),
            view.widthAnchor.constraint(lessThanOrEqualToConstant: CGFloat(pixels.pixelsWide)),
            natural,
            view.heightAnchor.constraint(
                equalTo: view.widthAnchor,
                multiplier: CGFloat(pixels.pixelsHigh) / CGFloat(pixels.pixelsWide)
            ),
        ])
    }

    /// A table block under the rows: an icon and a heading, then the table —
    /// a header line and a view per row, its columns lined up whatever is in
    /// them rather than fixed-width text pretending to be a table
    /// (`DetailTableView`).
    private func addTable(_ table: UEFIDetailTable) {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: table.symbol,
                             accessibilityDescription: table.title)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(
                pointSize: ToolPanelFont.size, weight: .regular))
        icon.contentTintColor = .secondaryLabelColor
        icon.isHidden = icon.image == nil
        icon.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: table.title)
        title.font = ToolPanelFont.body(weight: .semibold)
        title.translatesAutoresizingMaskIntoConstraints = false

        let heading = NSStackView(views: [icon, title])
        heading.orientation = .horizontal
        heading.alignment = .firstBaseline
        heading.spacing = 5
        heading.translatesAutoresizingMaskIntoConstraints = false

        // A table that folds wears a disclosure triangle after its heading's
        // words, and the icon and the words are the switch too: the triangle
        // is a small target.
        var disclosure: NSButton?
        if table.startsFolded {
            // help: panel.uefi.folding-table
            let button = NSButton(title: "", target: self, action: #selector(tableFoldClicked(_:)))
            button.bezelStyle = .disclosure
            button.setButtonType(.onOff)
            button.state = unfoldedTables.contains(table.title) ? .on : .off
            button.identifier = NSUserInterfaceItemIdentifier(table.title)
            ControlHelp.describe(button, name: table.title, tooltip: L("Show or hide the table"))
            button.translatesAutoresizingMaskIntoConstraints = false
            heading.addArrangedSubview(button)
            heading.alignment = .centerY
            // On the icon and the words, not the whole heading: a recogniser
            // there would see the triangle's own click too, and fold the
            // table back the moment the button opened it.
            for part in [icon, title] as [NSView] {
                part.identifier = button.identifier
                part.addGestureRecognizer(
                    NSClickGestureRecognizer(target: self, action: #selector(tableHeadingClicked(_:))))
            }
            disclosure = button
        }
        // Set on whatever comes before rather than after each table, so the
        // first one is as clear of the rows above it as the next is of the
        // table above it.
        if let above = detail.content.arrangedSubviews.last {
            detail.content.setCustomSpacing(12, after: above)
        }
        detail.content.addArrangedSubview(heading)
        detail.content.setCustomSpacing(8, after: heading)

        guard let disclosure else {
            install(makeTableBody(table), after: heading)
            return
        }
        let fold = TableFold(button: disclosure, heading: heading, table: table)
        tableFolds[table.title] = fold
        if disclosure.state == .on {
            fold.grid = makeGrid(table)
            install(fold.grid!, after: heading)
        }
    }

    /// `grid` in the list right under `heading`, kept inside the list's width.
    private func install(_ grid: NSView, after heading: NSView) {
        let list = detail.content
        let index = (list.arrangedSubviews.firstIndex(of: heading) ?? list.arrangedSubviews.count - 1) + 1
        list.insertArrangedSubview(grid, at: index)
        list.setCustomSpacing(8, after: heading)
        // A table under it is as clear of this one as of any other.
        if index + 1 < list.arrangedSubviews.count { list.setCustomSpacing(12, after: grid) }
        // Inside the list, never past it: a table wider than the panel is
        // clipped at the edge rather than drawn over the dump.
        grid.trailingAnchor.constraint(lessThanOrEqualTo: list.trailingAnchor).isActive = true
    }

    /// The table and, where it has one, the line that sums it up under it —
    /// one view, so a folding table shows and hides both together. The line
    /// wraps inside the list and is not selectable: it is a reading of the
    /// rows, not a value to copy. It is drawn in the ordinary colour
    /// (`UEFIDetailTable.note`): it says what the rows show, and neither a
    /// tone nor a quieter grey of its own.
    private func makeTableBody(_ table: UEFIDetailTable) -> NSView {
        let grid = makeGrid(table)
        guard let note = table.note, !note.isEmpty else { return grid }
        let label = ToolWrappingLabel(string: note)
        label.font = ToolPanelFont.body()
        label.textColor = .labelColor
        let body = NSStackView(views: [grid, label])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 4
        body.translatesAutoresizingMaskIntoConstraints = false
        // Against the body, not the list: the body is not in the list yet, and
        // a constraint across two hierarchies throws. `install` keeps the
        // body inside the list, and so the line with it.
        label.widthAnchor.constraint(lessThanOrEqualTo: body.widthAnchor).isActive = true
        return body
    }

    /// The table's header line and rows, one view per row
    /// (`DetailTableView`); a row's link leads where its target says.
    private func makeGrid(_ table: UEFIDetailTable) -> NSView {
        DetailTableView(
            table: table, openSections: openTableSections[table.title] ?? [],
            onFollow: { [weak self] target in self?.follow(target) },
            onToggleSection: { [weak self] section, open in
                if open {
                    self?.openTableSections[table.title, default: []].insert(section)
                } else {
                    self?.openTableSections[table.title]?.remove(section)
                }
            },
            onInfo: { [weak self] info, anchor, zone in
                self?.fieldHelpPopover?.close()
                self?.fieldHelpPopover = UEFIFieldHelpPopover.show(info.help, links: info.links, from: anchor,
                                                                   rect: zone) { target in
                    self?.follow(target)
                }
            })
    }

    @objc private func tableFoldClicked(_ sender: NSButton) {
        guard let title = sender.identifier?.rawValue else { return }
        setTable(title, unfolded: sender.state == .on)
    }

    @objc private func tableHeadingClicked(_ click: NSClickGestureRecognizer) {
        guard let title = click.view?.identifier?.rawValue else { return }
        setTable(title, unfolded: !unfoldedTables.contains(title))
    }

    /// Opens or folds a folding table in place: its grid built the first
    /// time it is opened, shown or hidden after that; nothing else rebuilt.
    private func setTable(_ title: String, unfolded: Bool) {
        if unfolded { unfoldedTables.insert(title) } else { unfoldedTables.remove(title) }
        guard let fold = tableFolds[title] else { return }
        fold.button.state = unfolded ? .on : .off
        if unfolded, fold.grid == nil {
            let grid = makeTableBody(fold.table)
            fold.grid = grid
            install(grid, after: fold.heading)
        }
        fold.grid?.isHidden = !unfolded
        // Folded, the heading is the table's last line, and what follows it
        // keeps the gap a table keeps from the next.
        let list = detail.content
        if let index = list.arrangedSubviews.firstIndex(of: fold.heading),
           list.arrangedSubviews.dropFirst(index + 1).contains(where: { $0 !== fold.grid }) {
            list.setCustomSpacing(unfolded ? 8 : 12, after: fold.heading)
        }
    }

    /// The title names the image, not a row; the module decides what the fold
    /// stands for and does nothing when there is nothing to select.
    @objc private func summaryClicked() {
        onSelectTop?()
    }

    /// The reveal button: show the node the caret in the dump is in. The
    /// module reads the caret and decides; this is only the click.
    @objc private func revealClicked() {
        onRevealAtCaret?()
    }

    // MARK: - The board's identity

    /// The stores of the board's identity the image holds: the DMI button
    /// shows when there is one, and goes away for an image with none.
    func showDMIStores(_ stores: [DMIStore]) {
        dmiStores = stores
        dmiButton.title = UEFITreeDisplay.dmiButtonTitle(stores, in: Localization.appLanguage)
        dmiButton.isHidden = stores.isEmpty
        dmiButtonWidth?.constant = stores.isEmpty ? 0 : dmiButton.intrinsicContentSize.width
        dmiButtonGap?.constant = stores.isEmpty ? 0 : -4
    }

    /// One store is gone to at once; between several the reader picks from a
    /// menu under the button, each by what it is and where.
    @objc private func dmiClicked() {
        guard dmiStores.count > 1 else {
            if !dmiStores.isEmpty { onShowDMIStore?(0) }
            return
        }
        let menu = NSMenu()
        for (index, store) in dmiStores.enumerated() {
            let item = NSMenuItem(title: UEFITreeDisplay.dmiStoreTitle(store, in: Localization.appLanguage),
                                  action: #selector(dmiStoreChosen(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: dmiButton.bounds.height + 4), in: dmiButton)
    }

    @objc private func dmiStoreChosen(_ item: NSMenuItem) {
        onShowDMIStore?(item.tag)
    }

    /// For the tests: whether the DMI button is on screen, and its click.
    var isDMIButtonShownForTesting: Bool { !dmiButton.isHidden }
    func clickDMIButtonForTesting() { dmiClicked() }
    var dmiButtonTitleForTesting: String { dmiButton.title }
    /// For the tests: the titles of the tree's menu on the row of `id`.
    func nodeMenuTitlesForTesting(_ id: NodeID) -> [String] {
        tree?.node(id).map { nodeMenuItems(for: $0).map(\.title) } ?? []
    }
    /// For the tests: the whole right-click menu on the row of `id`.
    func treeMenuForTesting(_ id: NodeID) -> [NSMenuItem] {
        tree?.node(id).map { treeMenuItems(for: $0) } ?? []
    }
    /// For the tests: the name the row of `id` reads, as Copy Name copies it.
    func rowNameForTesting(_ id: NodeID) -> String? {
        tree?.node(id).map { text(for: $0, in: Column.name) }
    }

    // MARK: - Searching the tree

    /// What one search is: the walk, what it looks for, and which search it is.
    private final class SearchRun {
        var walk: UEFITreeSearch
        let query: UEFITreeQuery
        let token: Int
        /// The row the walk looked at last: what the progress bar places.
        var looking: NodeID?

        init(walk: UEFITreeSearch, query: UEFITreeQuery, token: Int) {
            self.walk = walk
            self.query = query
            self.token = token
        }
    }

    /// How long a search may hold the main thread before it lets go for a
    /// moment, so a long walk over rows already read still draws.
    private static let searchSlice: TimeInterval = 0.008
    /// How long a search runs before its bar shows a progress bar.
    private static let searchStatusDelay: TimeInterval = 0.2

    /// Edit ▸ Find with the keyboard in the tree or its details: the tree's
    /// search, not the dump's. The panel sits in the responder chain ahead of
    /// the window, so it answers the menu's action first; with the keyboard
    /// anywhere else the window's own Find bar opens as before.
    @objc func findPattern() {
        searchState.isOpen = true
        searchBar.focusField()
    }

    /// Edit ▸ Find Next (⌘G) and Find Previous (⇧⌘G) with the keyboard in the
    /// tree or its details: the tree's search, on the find pasteboard's string
    /// when another search put a new one there (`FindPasteboard`) — so bytes
    /// taken with ⌘E in the dump are looked for here. The name search steps to
    /// the next node or the previous; the Contents search, which has no step,
    /// lists every match.
    @objc func findNextMatch() { findAgain(.forward) }

    @objc func findPreviousMatch() { findAgain(.backward) }

    private func findAgain(_ direction: UEFITreeSearch.Direction) {
        searchState.isOpen = true
        searchBar.adoptFindPasteboard(intoEmptyField: true)
        if searchState.mode == .contents {
            findAllContents()
        } else {
            search(direction)
        }
    }

    @objc private func searchClicked() {
        searchState.isOpen.toggle()
        guard searchState.isOpen else { return }
        DispatchQueue.main.async { [weak self] in self?.searchBar.focusField() }
    }

    /// The bar open or shut, and the button saying so. Shutting it ends the
    /// search: what it opened is the reader's from here.
    private func applySearchVisibility() {
        let open = searchState.isOpen
        searchBar.isHidden = !open
        splitterBelowSummary?.isActive = !open
        splitterBelowBar?.isActive = open
        searchButton.contentTintColor = open ? .controlAccentColor : .secondaryLabelColor
        if !open {
            cancelSearch()
            searchOpenings.release()
        }
    }

    /// The stored query or the bar's state moved, in this panel or the other:
    /// a search for the old query is over, and what it opened is left as it is.
    private func searchSettingsChanged() {
        applySearchVisibility()
        let query = searchState.query
        guard query != shownQuery else { return }
        shownQuery = query
        cancelSearch()
        searchOpenings.release()
    }

    /// The row the search goes on from: the last match, unless the reader has
    /// chosen another row since; then the one selected — or, in the ME
    /// sub-tree, the ME region it hangs from. None when nothing is selected, or
    /// the title is.
    private func searchOrigin() -> NodeID? {
        if let searchCursor, tree?.node(searchCursor) != nil { return searchCursor }
        var item = outline.selectedRow >= 0 ? outline.item(atRow: outline.selectedRow) : nil
        while let current = item {
            if let row = current as? UEFITreeRow, !row.isLoading { return row.id }
            item = outline.parent(forItem: current)
        }
        return nil
    }

    private func search(_ direction: UEFITreeSearch.Direction) {
        let query = searchState.query
        guard !query.isEmpty, let tree else { return }
        // The string searched for is the Mac's find string from here on.
        searchBar.publishToFindPasteboard(query.text)
        guard !isBuilding else {
            waitForTree { [weak self] in self?.search(direction) }
            searchBar.status = .searching
            return
        }
        cancelSearch()
        searchBar.status = .none
        searchRun += 1
        let run = SearchRun(
            walk: UEFITreeSearch(origin: searchOrigin(), direction: direction),
            query: query, token: searchRun
        )
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.searchStatusDelay * 1_000_000_000))
            guard let self, self.searchRun == run.token else { return }
            self.searchBar.status = .searching
            self.showSearchProgress(run)
        }
        drive(run, in: tree)
    }

    // MARK: - The Contents search

    /// The node the reader has selected — or, in the ME sub-tree, the ME
    /// region it hangs from; nil for none, or the title.
    private func selectedNode() -> NodeID? {
        var item = outline.selectedRow >= 0 ? outline.item(atRow: outline.selectedRow) : nil
        while let current = item {
            if let row = current as? UEFITreeRow, !row.isLoading { return row.id }
            item = outline.parent(forItem: current)
        }
        return nil
    }

    /// What the Contents search asks for, in the order to look: the app's
    /// pattern controls' attempts — the encoding chosen, or Smart Search's one
    /// encoding after another — or, without them, a GUID's bytes when the text
    /// reads as one, hex bytes when it reads as bytes, and then the text in
    /// ASCII and in UTF-16, any case.
    private func contentAttempts() -> [ToolPatternAttempt]? {
        if let query = searchBar.query { return query.attempts() }
        let text = searchState.content.text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        searchBar.publishToFindPasteboard(text)
        var attempts: [ToolPatternAttempt] = []
        if let guid = try? MaskedPattern.guid(text) {
            attempts.append(ToolPatternAttempt(pattern: guid, encoding: "guid", encodingName: "GUID"))
        }
        let hexLike = text.split(separator: " ").allSatisfy { $0.count == 2 || $0.count % 2 == 0 }
        if hexLike, let hex = try? MaskedPattern.hex(text) {
            attempts.append(ToolPatternAttempt(pattern: hex, encoding: "hex", encodingName: "Hex"))
        }
        if let ascii = try? MaskedPattern.ascii(text, ignoringCase: true) {
            attempts.append(ToolPatternAttempt(pattern: ascii, encoding: "ascii", encodingName: "ASCII"))
        }
        if let wide = try? MaskedPattern.utf16LE(text, ignoringCase: true) {
            attempts.append(ToolPatternAttempt(pattern: wide, encoding: "utf16LE", encodingName: "UTF-16 LE"))
        }
        return attempts.isEmpty ? nil : attempts
    }

    /// Find All: every match of the pattern in the whole tree while the bar's
    /// box is ticked — in the node selected and under it when it is not, the
    /// whole tree again with nothing selected — in the results panel under the
    /// tree, which shows the search's progress while it runs and lists the
    /// matches once the walk is over. With more than one attempt the first
    /// that finds anything is the answer, as in the dump's Smart Search, and
    /// the controls are told which.
    func findAllContents() {
        guard let tree else { return }
        let content = searchState.content
        guard let attempts = contentAttempts(), !attempts.isEmpty else { return }  // said by the controls
        guard !isBuilding else {
            waitForTree { [weak self] in self?.findAllContents() }
            contentMatches = []
            contentResults.showSearching(0)
            showContentResults(true)
            return
        }
        let start = content.wholeTree ? .root : (selectedNode() ?? .root)
        cancelSearch()
        searchBar.status = .none
        contentMatches = []
        contentResults.showSearching(0)
        showContentResults(true)
        let token = searchRun
        contentSearch = Task { @MainActor [weak self] in
            var result: UEFIContentSearch.Result?
            for (index, attempt) in attempts.enumerated() {
                result = try? await UEFIContentSearch.run([attempt.pattern], from: start, in: tree) { share in
                    guard let self, self.searchRun == token else { return }
                    self.contentResults.showSearching((Double(index) + share) / Double(attempts.count))
                }
                guard let found = result, found.total == 0 else {
                    if result != nil, let self, self.searchRun == token { self.searchBar.query?.found(encoding: attempt.encoding) }
                    break
                }
            }
            guard let self, self.searchRun == token, tree === self.tree else { return }
            self.contentSearch = nil
            self.searchRun += 1
            guard let result else {
                self.contentResults.clear()
                return
            }
            let scope = start == .root ? nil : tree.node(start).map {
                UEFITreeDisplay.name(for: $0, catalogue: self.catalogue, in: self.image, language: Localization.appLanguage)
            }
            self.showContentMatches(result.matches, total: result.total, scope: scope, in: tree)
            self.onContentSearchDone?()
        }
    }

    /// Called when a Contents search has put its list on screen — the seam a
    /// test waits on.
    var onContentSearchDone: (() -> Void)?

    /// The app's pattern controls for the Contents search, in the bar's field's
    /// place: the Find bar's own, with its history and library.
    func installPatternQuery(_ query: any ToolPatternQuery) {
        searchBar.install(query)
    }

    /// Opens or shuts the results panel under the tree.
    private func showContentResults(_ shown: Bool) {
        searchBar.showsResults = shown
        let height = shown ? min(UEFIContentResultsView.panelHeight, max(80, treeSplit.bounds.height / 2)) : 0
        if case .fixed(let now) = treeSplit.paneLayouts[1], (now > 0) == shown { return }
        contentResults.isHidden = !shown
        treeSplit.setPaneLayout(.fixed(height), at: 1)
    }

    /// Whether the results panel is open.
    var showsContentResults: Bool {
        if case .fixed(let height) = treeSplit.paneLayouts[1] { return height > 0 }
        return true
    }

    /// The reader shut the results panel: the search, if one runs, ends.
    private func closeContentResults() {
        cancelSearch()
        contentMatches = []
        contentResults.clear()
        showContentResults(false)
    }

    private func showContentMatches(_ matches: [UEFIContentSearch.Match], total: Int, scope: String?,
                                    in tree: LazyUEFITree?) {
        contentMatches = matches
        contentMatchesTree = tree
        guard let tree else {
            contentResults.clear()
            showContentResults(false)
            return
        }
        let label = { [catalogue, image] (id: NodeID?) -> String in
            id.flatMap { UEFITreeDisplay.nameAfterParent(of: $0, in: tree, catalogue: catalogue, image: image, in: Localization.appLanguage) } ?? "—"
        }
        // The codecs a space's bytes came through, outermost first — the
        // compressions of the sections on its chain, each looked up once.
        var compressions: [ByteSpace: String] = [:]
        let codecs = { [image] (match: UEFIContentSearch.Match) -> [String] in
            var names = image.map { UEFIPresenter.codecNames(of: match.space, in: $0, known: &compressions, in: Localization.appLanguage) } ?? []
            if let key = match.decodedXORKey { names.append(String(format: "XOR %02X", key)) }
            return names
        }
        let name = { [catalogue, image] (id: NodeID?) -> String? in
            id.flatMap(tree.node).map { UEFITreeDisplay.name(for: $0, catalogue: catalogue, in: image, language: Localization.appLanguage) }
        }
        contentResults.show(matches.map { match in
            let address: String
            if let range = match.fileRange {
                address = match.decodedXORKey == nil ? range.lowerBound.hexNumber : L("%1$@, decoded", range.lowerBound.hexNumber)
            } else {
                address = L("%1$@ in %2$@", match.range.lowerBound.hexNumber, name(match.section) ?? "—")
            }
            return UEFIContentResultsView.Row(
                node: label(match.node),
                codecs: codecs(match),
                address: address,
                path: match.node.map { UEFIAgentQueries.path(to: $0, in: tree).joined(separator: " ▸ ") } ?? "",
                openTitle: match.decodedXORKey != nil ? L("Open Decoded Block")
                    : match.fileRange != nil ? nil
                    : match.section.flatMap(tree.node)?.kind == .biosGuardUpdate ? L("Open Assembled BIOS Region")
                    : L("Open Decompressed Body"),
                excerpt: match.excerpt,
                excerptMatch: match.excerptMatch)
        }, total: total, scope: scope)
    }

    /// Goes to the match on row `index`: its node in the tree, opened the way
    /// there as a search opens it, and its bytes in the dump — or, for a match
    /// in decompressed bytes, which are no bytes of the file, the compressed
    /// section in the file they came out of. The dump never keeps standing on
    /// the match before.
    func goToContentMatch(_ index: Int) {
        guard contentMatches.indices.contains(index), tree != nil, tree === contentMatchesTree else { return }
        goTo(contentMatches[index])
    }

    /// Goes to `match` as a click on its row does — for a row, and for a
    /// place named from outside the results, an agent's annotation.
    func goTo(_ match: UEFIContentSearch.Match) {
        guard let tree else { return }
        let inFile = match.fileRange ?? UEFIContentSearch.fileRange(of: match.node.flatMap(tree.node), in: tree)
        let reveal = { [weak self] in
            if let range = inFile { self?.onRevealMatch?(range) }
        }
        guard let id = match.node, tree.node(id) != nil else {
            reveal()
            return
        }
        searchCursor = id
        var way = (0..<id.path.count).map { NodeID(Array(id.path.prefix($0 + 1))) }
        if let node = tree.node(id), isMERegion(node) { way.removeLast() }
        openForSearch(way, from: 0) { [weak self] in
            guard let self, self.tree?.node(id) != nil else { return }
            self.onWillChoose?()
            self.selectSearchMatch(id)
            self.closeForSearch(self.searchOpenings.closings(whenLandingOn: id), keepingInView: id)
            reveal()
        }
    }

    /// Opens the match on row `index` where its bytes are read: a match in
    /// decompressed or decoded bytes, in a fragment panel of them with the
    /// match selected. A match in the file's own bytes is in the dump, where
    /// a click has selected it.
    func openContentMatch(_ index: Int) {
        guard contentMatches.indices.contains(index), tree === contentMatchesTree else { return }
        let match = contentMatches[index]
        guard match.fileRange == nil || match.decodedXORKey != nil else { return }
        onOpenMatch?(match)
    }

    /// The reader stopped a search that was reading branches.
    private func stopSearching() {
        cancelSearch()
    }

    /// Holds `search` until the tree is shown, in place of any search
    /// already waiting.
    private func waitForTree(_ search: @escaping () -> Void) {
        cancelSearch()
        pendingSearch = search
    }

    /// Ends the search in hand, if there is one — or the one waiting for the
    /// tree.
    private func cancelSearch() {
        searchRun += 1
        let waited = pendingSearch != nil
        pendingSearch = nil
        if contentSearch != nil || waited, case .searching = contentResults.state { contentResults.clear() }
        contentSearch?.cancel()
        contentSearch = nil
        if searchBar.status == .searching { searchBar.status = .none }
    }

    private var searchSource: UEFITreeSearchSource {
        UEFITreeSearchSource(
            topRows: { [weak self] in
                guard let self else { return [] }
                return UEFITreeDisplay.listed(self.presented.rows, showsEmptyPadding: self.showsEmptyPadding)
                    .map(\.id)
            },
            // Nil is "read this branch first", and means something else than
            // none: a view that has gone leaves nothing to look through.
            listedChildren: { [weak self] id in
                guard let self else { return [] }
                return self.listedChildIDs(of: id)
            }
        )
    }

    /// The rows listed under `id` as the outline would list them; nil for a
    /// branch not read yet. The ME region lists none: its sub-tree is another
    /// structure, which a name, a GUID and a type do not describe.
    private func listedChildIDs(of id: NodeID) -> [NodeID]? {
        guard let tree, let node = tree.node(id) else { return [] }
        if isMERegion(node) { return [] }
        guard node.children.isEmpty else {
            let hiding = showsSupersededEntries ? [] : Set(supersededCopies(in: node).keys)
            return UEFITreeDisplay.listed(node.children, showsEmptyPadding: showsEmptyPadding, hiding: hiding)
                .map(\.id)
        }
        return node.isExpandable ? nil : []
    }

    private func matches(_ id: NodeID, _ query: UEFITreeQuery) -> Bool {
        guard let node = tree?.node(id) else { return false }
        return query.matches(node, name: UEFITreeDisplay.name(for: node, catalogue: catalogue, in: image, language: Localization.appLanguage))
    }

    /// Walks on until a row matches, a branch has to be read, or every row has
    /// been seen. A branch is read in the background and the walk goes on when
    /// it is there; a long stretch of rows already read lets go of the main
    /// thread now and then.
    private func drive(_ run: SearchRun, in tree: LazyUEFITree) {
        guard run.token == searchRun, tree === self.tree else { return }
        let source = searchSource
        let began = Date()
        while true {
            switch run.walk.advance(in: source) {
            case .candidate(let id):
                run.looking = id
                if matches(id, run.query) {
                    land(on: id, run: run)
                    return
                }
                if Date().timeIntervalSince(began) > Self.searchSlice {
                    showSearchProgress(run)
                    DispatchQueue.main.async { [weak self] in self?.drive(run, in: tree) }
                    return
                }
            case .expand(let id):
                run.looking = id
                showSearchProgress(run)
                tree.expand(id) { [weak self] _ in self?.drive(run, in: tree) }
                return
            case .exhausted:
                searchRun += 1      // over: the late status timer finds itself stale
                        searchBar.status = .notFound
                return
            }
        }
    }

    /// Puts the progress bar at the place in the file of the row the walk is
    /// at: its own offset, or — inside a compressed section, whose bytes are
    /// no bytes of the file — the offset of the section it was unpacked from.
    private func showSearchProgress(_ run: SearchRun) {
        guard searchBar.status == .searching, let tree, let id = run.looking else { return }
        let size = tree.imageReader.count
        guard size > 0 else { return }
        for depth in stride(from: id.path.count, through: 1, by: -1) {
            if let offset = tree.node(NodeID(Array(id.path.prefix(depth))))?.fileRange?.lowerBound {
                searchBar.progress = Double(offset) / Double(size)
                return
            }
        }
    }

    /// The search found `id`: open the way to the match and one level under
    /// it, select it as a click on it would, and only then shut what the search
    /// opened for the last match and this one does not need.
    ///
    /// In that order because a branch read in the meantime makes the session
    /// show the node it still has in focus again — and showing it opens the
    /// rows above it. Shut first, the old match's volume would be opened again
    /// behind the search; shut after the new match is the focus, the rows that
    /// are shown are the new match's own.
    private func land(on id: NodeID, run: SearchRun) {
        searchCursor = id
        searchRun += 1
        searchBar.status = .none
        var way = (0..<id.path.count).map { NodeID(Array(id.path.prefix($0 + 1))) }
        // The ME region opens by running an analysis, which is not a search's
        // to start.
        if let node = tree?.node(id), isMERegion(node) { way.removeLast() }
        openForSearch(way, from: 0) { [weak self] in
            guard let self, self.tree?.node(id) != nil else { return }
            self.onWillChoose?()
            self.selectSearchMatch(id)
            self.closeForSearch(self.searchOpenings.closings(whenLandingOn: id), keepingInView: id)
            if run.walk.wrapped { self.onSearchWrapped?(run.walk.direction == .forward) }
        }
    }

    /// Shuts `ids`, deepest first, and brings `match` back into view: the rows
    /// above it have gone, and it has moved with them.
    private func closeForSearch(_ ids: [NodeID], keepingInView match: NodeID) {
        guard !ids.isEmpty else { return }
        for id in ids {
            searchOpenings.forget(id)
            enqueue(animated: false) { [weak self] in
                guard let self, let item = self.outlineItem(for: id),
                      self.outline.isItemExpanded(item) else { return }
                self.panelCollapses { self.outline.collapseItem(item) }
            }
        }
        enqueue(animated: false) { [weak self] in
            guard let self else { return }
            let row = self.outline.row(forItem: self.row(match))
            if row >= 0 { self.scrollToShowChildren(of: self.outline.item(atRow: row)) }
        }
    }

    /// Opens, in turn, each row of `way` that is shut, the search noting what it
    /// opened — a row the reader had open is theirs and is left alone.
    private func openForSearch(_ way: [NodeID], from index: Int, then done: @escaping () -> Void) {
        guard index < way.count, let tree, let node = tree.node(way[index]) else {
            done()
            return
        }
        let id = way[index]
        let open = { [weak self] in
            self?.enqueue(animated: false) { [weak self] in
                guard let self else { return }
                if let item = self.outlineItem(for: id), !self.outline.isItemExpanded(item),
                   self.outline.isExpandable(item) {
                    self.searchOpenings.record(id)
                    self.panelExpands { self.outline.expandItem(item) }
                }
                self.openForSearch(way, from: index + 1, then: done)
            }
        }
        if node.children.isEmpty, node.isExpandable {
            tree.expand(id) { _ in open() }
        } else {
            open()
        }
    }

    /// Selects `id` as a click on it would — the detail and the dump follow —
    /// without taking the keyboard from the search field.
    private func selectSearchMatch(_ id: NodeID) {
        let row = outline.row(forItem: self.row(id))
        guard row >= 0 else { return }
        let wasShowingState = isShowingState
        isShowingState = true
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        scrollToShowChildren(of: outline.item(atRow: row))
        isShowingState = wasShowingState
        chooseNode(atRow: row)
    }

    /// A row was shut. A row the search opened that the reader shuts is
    /// theirs from now on — shut, or opened again — and the search will not
    /// shut it. Only a shutting tells: the search shuts nothing it still
    /// owns, and a row it opened can be opened again only once shut — while
    /// the outline's notice of the search's own opening can come after the
    /// opening has returned, and tell nothing about who did it.
    private func noteCollapse(_ notification: Notification) {
        guard let row = notification.userInfo?["NSObject"] as? UEFITreeRow, !row.isLoading else { return }
        searchOpenings.forget(row.id)
    }
}

/// One row of the outline: the place in the tree it stands for, and nothing
/// else. Public because it is what an outline item *is* here — a caller
/// reading a row asks the tree what is at `id`, the way the panel does.
///
/// The outline is handed these rather than `UEFINode` values, and that is the
/// whole point of the type. An outline decides what it is looking at by
/// comparing the item it was handed, and a node is a value that *changes* as
/// its branch arrives: `children` fills in, `isExpandable` goes false. The row
/// drawn before the branch and the row drawn after are two different values,
/// so the outline drops everything it knew about the first — including the
/// fact that the reader had just opened it, which is how a click on a
/// disclosure triangle came to close itself again a moment later.
///
/// A path does not change. One instance per path, handed out by
/// `row(_:)`, so the outline sees the same object for the same node for as
/// long as the tree holds it.
public final class UEFITreeRow {
    public let id: NodeID
    /// True for the "Loading…" row standing in for a branch still being read.
    /// `id` is that branch's, so every opening branch gets a placeholder of its
    /// own — an outline needs each of its items to be a distinct object, and
    /// one shared placeholder under two branches opening at once is the same
    /// object in two places, which is a tree the outline cannot lay out.
    public let isLoading: Bool

    init(_ id: NodeID, isLoading: Bool = false) {
        self.id = id
        self.isLoading = isLoading
    }
}

/// One row of the ME sub-tree grafted under the ME region node: the place in
/// the presented ME tree it stands for, and nothing else. The node itself is a
/// value the panel resolves from the presented roots by `path`
/// (`MEATree.node`), so a re-parse that moves a row is picked up on the next
/// read rather than frozen into the row object.
///
/// Kept apart from `UEFITreeRow` (which stands for a `NodeID`) because the two
/// kinds of row resolve against different trees — the UEFI tree and the
/// presented ME tree — and the outline's data source switches on which it was
/// handed.
final class MEOutlineRow {
    /// The node's position in the presented ME tree, under the ME region node.
    let path: [Int]

    init(_ path: [Int]) {
        self.path = path
    }
}

extension UEFIToolViewController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    /// `item`'s children as the outline should see them right now: the ones
    /// the tree has, or the single "Loading…" row a branch slow enough to have
    /// earned one shows in their place.
    ///
    /// A row is not normally opened before its branch is there — that is
    /// `outlineView(_:shouldExpandItem:)`'s job — so this mostly answers with
    /// real children. The rest of it covers a row opened some other way.
    private func childrenList(for id: NodeID) -> [Any] {
        guard let tree, let node = tree.node(id) else { return [] }
        // The ME region node is not expandable in the UEFI tree, but it opens
        // the ME sub-tree: its children are the presented ME roots, not a raw
        // area scan. Empty until the analysis has run (or been cached) — and,
        // while a fresh analysis is slow enough to have earned one, the single
        // "Loading…" row that stands in for it, the way a UEFI branch shows.
        if isMERegion(node) {
            if showingPlaceholder.contains(id) { return [placeholder(under: id)] }
            return meRoots.map { meRow($0.path) }
        }
        if !node.children.isEmpty {
            // AppKit asks for a branch's children one index at a time, and
            // building the list each time made opening a branch of thousands
            // of rows — a Dell DVAR store has 3 300 — quadratic: seconds with
            // the window frozen. The list is kept for the branch last asked
            // about, as long as the node still has the very same children —
            // the same array storage, which the kept copy holds on to, so the
            // storage cannot be freed and reused for another array.
            if let listed = listedChildren, listed.id == id, listed.showsEmptyPadding == showsEmptyPadding,
               listed.showsSuperseded == showsSupersededEntries,
               Self.sameStorage(listed.children, node.children) {
                return listed.rows
            }
            let hiding = showsSupersededEntries ? [] : Set(supersededCopies(in: node).keys)
            let rows: [Any] = UEFITreeDisplay.listed(node.children, showsEmptyPadding: showsEmptyPadding, hiding: hiding)
                .map { row($0.id) }
            listedChildren = (id, node.children, showsEmptyPadding, showsSupersededEntries, rows)
            return rows
        }
        guard node.isExpandable else { return [] }
        if showingPlaceholder.contains(id) { return [placeholder(under: id)] }
        beginOpening(id)
        return showingPlaceholder.contains(id) ? [placeholder(under: id)] : []
    }

    /// The copies `store`'s rows leave out, read once per store and kept
    /// while it has the same children.
    private func supersededCopies(in store: UEFINode) -> [NodeID: NodeID] {
        if let known = supersededByStore[store.id], Self.sameStorage(known.children, store.children) {
            return known.copies
        }
        guard let reader = tree?.spaceReaders.reader(for: store.space) else { return [:] }
        let copies = NvramVariableHistory.supersededCopies(in: store, reader: reader)
        supersededByStore[store.id] = (store.children, copies)
        return copies
    }

    private static func sameStorage(_ a: [UEFINode], _ b: [UEFINode]) -> Bool {
        a.count == b.count && a.withUnsafeBufferPointer { left in
            b.withUnsafeBufferPointer { right in left.baseAddress == right.baseAddress }
        }
    }

    /// A row the reader clicked open whose branch has not been read yet stays
    /// shut, and the reading starts. The row opens in `branchArrived(_:)` —
    /// once, with what is actually in it.
    ///
    /// Except once the branch has been slow enough to earn a "Loading…" row:
    /// this is asked for a programmatic `expandItem` too, so refusing then
    /// would refuse the panel's own attempt to put that row up, and the branch
    /// would never open at all.
    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        if let meRow = item as? MEOutlineRow {
            let path = meRow.path
            return !opensAfterMakingRoom(item) { [weak self] in self?.meRow(path) }
        }
        guard let row = item as? UEFITreeRow, !row.isLoading, let tree,
              let node = tree.node(row.id)
        else { return true }
        let id = row.id
        let resolve = { @MainActor [weak self] () -> Any? in self?.outlineItem(for: id) }
        // The ME region node is not expandable in the UEFI tree, but opening it
        // runs the ME analysis and opens the row on the sub-tree it presents —
        // so it is answered here rather than left to the tree, which would scan
        // a raw area and find nothing.
        //
        // This is asked both when the reader clicks the triangle and when the
        // panel's own `expandItem` runs the open — AppKit asks on the way in
        // either way. Until the sub-tree is presented there is nothing to open
        // onto, so the first ask starts the analysis and holds the row shut;
        // once the roots are in hand the same ask lets the open through, or the
        // panel's `expandItem` would re-ask and re-start the analysis forever.
        //
        // The "Loading…" row is the one exception to holding the row shut: it
        // is put up by the panel's own `expandItem`, and refusing that ask would
        // refuse the panel's attempt to show it.
        if isMERegion(node) {
            guard meRoots.isEmpty else { return !opensAfterMakingRoom(item, resolve) }
            guard !showingPlaceholder.contains(row.id) else { return true }
            // An open already in flight is not asked for a second time. The
            // analysis is reading, the panel has its clock on the row but no
            // placeholder yet, and a second ask would be a second full read of
            // the region — two passes where the session means to make one.
            guard meOpening != row.id else { return false }
            meRegionOpening(row.id)
            onOpenMERegion?(row.id)
            return false
        }
        guard node.children.isEmpty, node.isExpandable,
              !showingPlaceholder.contains(row.id)
        else { return !opensAfterMakingRoom(item, resolve) }
        if !isPanelExpanding { openedByReader.insert(row.id) }
        beginOpening(row.id)
        return false
    }

    /// Starts reading a branch, and — only if it turns out to be slow — puts a
    /// "Loading…" row up to say so.
    private func beginOpening(_ id: NodeID) {
        guard let tree, opening[id] == nil else { return }
        opening[id] = Date()
        tree.expand(id) { [weak self] _ in self?.branchArrived(id) }
        guard opening[id] != nil else { return }   // it was already in hand

        Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(Self.placeholderDelay * 1_000_000_000)
            )
            guard let self, self.opening[id] != nil else { return }
            self.showingPlaceholder.insert(id)
            self.expandRow(id)
        }
    }

    /// The branch is there. A row that never showed a placeholder simply opens
    /// now, in one animation, with its real children in it. A row that did has
    /// them put in its place — but not while the outline is still animating the
    /// placeholder in.
    private func branchArrived(_ id: NodeID) {
        guard opening.removeValue(forKey: id) != nil else { return }
        let resolve = { @MainActor [weak self] () -> Any? in self?.outlineItem(for: id) }
        guard showingPlaceholder.remove(id) != nil else {
            if openedByReader.contains(id) { makeRoom(for: resolve) }
            expandRow(id, then: { [weak self] in self?.showBranchIfAsked(id) })
            return
        }
        if openedByReader.contains(id) { makeRoom(for: resolve) }
        enqueue(animated: true) { [weak self] in
            guard let self, let item = self.outlineItem(for: id) else { return }
            self.outline.reloadItem(item, reloadChildren: true)
            self.showBranchIfAsked(id)
        }
    }

    /// Runs `open` as the panel's own opening of a row, not the reader's.
    private func panelExpands(_ open: () -> Void) {
        let was = isPanelExpanding
        isPanelExpanding = true
        open()
        isPanelExpanding = was
    }

    /// Runs `fold` as the panel's own folding of a row, not the reader's.
    private func panelCollapses(_ fold: () -> Void) {
        let was = isPanelCollapsing
        isPanelCollapsing = true
        fold()
        isPanelCollapsing = was
    }

    /// The row's own item, found again when a later change runs: the rows may
    /// have moved by then, and an outline knows only the object it holds.
    private func resolver(for item: Any) -> @MainActor () -> Any? {
        if let meRow = item as? MEOutlineRow {
            let path = meRow.path
            return { [weak self] in self?.meRow(path) }
        }
        if let row = item as? UEFITreeRow, !row.isLoading {
            let id = row.id
            return { [weak self] in self?.outlineItem(for: id) }
        }
        return { item }
    }

    /// Whether a row the reader folds is folded by the panel instead — first
    /// the fold, then the scroll — and if so, does both, in that order.
    ///
    /// Folded near the end of the table, a row takes away rows the view was
    /// showing, the table comes up short of the view, and the scroll had to
    /// move with the rows still sliding away: the fold drew torn. So the
    /// table keeps its height while the row folds, then scrolls up to its new
    /// end, then lets the height go. A fold that leaves the scroll where it
    /// is, an Option-click and a fold of the panel's own fold at once, as
    /// before.
    private func foldsBeforeScrolling(_ item: Any) -> Bool {
        guard !isPanelCollapsing, NSApp.currentEvent?.modifierFlags.contains(.option) != true,
              let clip = outline.enclosingScrollView?.contentView else { return false }
        let row = outline.row(forItem: item)
        guard row >= 0 else { return false }
        let level = outline.level(forRow: row)
        var end = row + 1
        while end < outline.numberOfRows, outline.level(forRow: end) > level { end += 1 }
        guard end > row + 1 else { return false }
        let removed = outline.rect(ofRow: end - 1).maxY - outline.rect(ofRow: row).maxY
        let rowsAfter = outline.rect(ofRow: outline.numberOfRows - 1).maxY - removed
        // Only a fold that would move the scroll: one that leaves the clip
        // past the table's new end.
        let insets = clip.contentInsets
        let lowestAfter = max(rowsAfter + insets.bottom - clip.bounds.height, -insets.top)
        guard clip.bounds.minY > lowestAfter + 0.5 else { return false }

        let resolve = resolver(for: item)
        outline.heldHeight = outline.frame.height
        enqueue(animated: true) { [weak self] in
            guard let self, let item = resolve() else { return }
            self.panelCollapses { self.outline.animator().collapseItem(item) }
        }
        enqueue(animated: true) { [weak self] in
            guard let self else { return }
            let rows = self.outline.numberOfRows > 0
                ? self.outline.rect(ofRow: self.outline.numberOfRows - 1).maxY : 0
            let lowest = rows + insets.bottom - clip.bounds.height
            let top = max(min(clip.bounds.minY, lowest), -insets.top)
            guard top != clip.bounds.minY else { return }
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: top))
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        enqueue(animated: false) { [weak self] in self?.outline.heldHeight = 0 }
        return true
    }

    /// A branch the reader asked for is there: show it.
    private func showBranchIfAsked(_ id: NodeID) {
        guard openedByReader.remove(id) != nil else { return }
        // Behind the opening's animation, which a scroll inside it is lost to.
        enqueue(animated: false) { [weak self] in
            guard let self, let item = self.outlineItem(for: id) else { return }
            self.scrollToShowChildren(of: item)
        }
    }

    /// Scrolls so that `item`'s rows are on screen — as many as fit — without
    /// taking `item` itself off the top: one scroll to the stretch from the row
    /// to its last child, or, when that is taller than the view, to the row at
    /// the top.
    private func scrollToShowChildren(of item: Any?) {
        guard let item, let move = roomMove(for: item, beforeOpening: false) else { return }
        move.clip.scroll(to: move.origin)
        move.clip.enclosingScrollView?.reflectScrolledClipView(move.clip)
    }

    /// Whether a row the reader opens is held shut while the table first
    /// makes room for what it holds — and if so, does both, in that order.
    ///
    /// Scrolled while the rows open, the table moved under an animation that
    /// was sliding the new rows in, and they came in torn. So the table moves
    /// first, to where the row and its rows will be in view, and the row opens
    /// once it stands still. A row whose rows are in view already, an opening
    /// of the panel's own, and an Option-click — which opens everything under
    /// the row, too many rows to make room for — open at once, as before.
    private func opensAfterMakingRoom(_ item: Any, _ resolve: @escaping @MainActor () -> Any?) -> Bool {
        guard !isPanelExpanding, NSApp.currentEvent?.modifierFlags.contains(.option) != true,
              roomMove(for: item, beforeOpening: true) != nil else { return false }
        makeRoom(for: resolve)
        enqueue(animated: true) { [weak self] in
            guard let self, let item = resolve() else { return }
            self.panelExpands { self.outline.animator().expandItem(item) }
        }
        return true
    }

    /// Scrolls, animated and as one of the panel's changes to the table, to
    /// where the row `resolve` finds and the rows it is about to show will be
    /// in view. Resolved when the change runs: the rows may have moved.
    private func makeRoom(for resolve: @escaping @MainActor () -> Any?) {
        enqueue(animated: true) { [weak self] in
            guard let self, let item = resolve(),
                  let move = self.roomMove(for: item, beforeOpening: true) else { return }
            // The rows are not there yet, so neither is the table's height
            // for them, and a scroll past its end stops at the end. The
            // opening that follows sizes the table to its rows again.
            let needed = move.origin.y + move.clip.bounds.height
            if needed > self.outline.frame.height {
                self.outline.setFrameSize(NSSize(width: self.outline.frame.width, height: needed))
            }
            move.clip.animator().setBoundsOrigin(move.origin)
            move.clip.enclosingScrollView?.reflectScrolledClipView(move.clip)
        }
    }

    /// Where the clip has to stand for `item`'s row and its rows to be in
    /// view, or nil when they are. `beforeOpening`, the rows are the ones the
    /// row will show once open — its children, a row each, below it; after,
    /// the ones it shows.
    private func roomMove(for item: Any, beforeOpening: Bool) -> (clip: NSClipView, origin: NSPoint)? {
        let row = outline.row(forItem: item)
        guard row >= 0 else { return nil }
        // The table as tall as its rows now: right after an opening it still
        // has the height it had, and a scroll past that stops at its end.
        outline.tile()
        let rowRect = outline.rect(ofRow: row)
        var target = rowRect
        if beforeOpening {
            let count = outline.dataSource?.outlineView?(outline, numberOfChildrenOfItem: item) ?? 0
            target.size.height += CGFloat(count) * rowRect.height
        } else {
            let count = outline.isItemExpanded(item) ? outline.numberOfChildren(ofItem: item) : 0
            if count > 0 {
                let last = outline.row(forItem: outline.child(count - 1, ofItem: item))
                if last >= 0 { target = rowRect.union(outline.rect(ofRow: last)) }
            }
        }
        // Moved through the clip view itself: asked of the table, a scroll
        // made inside one of the panel's changes is not carried out.
        guard let clip = outline.enclosingScrollView?.contentView else { return nil }
        // The column header lies over the top of the clip: what is seen
        // starts under it. Placed at the clip's own top, the row would sit
        // under the header — one row off the screen.
        let header = outline.headerView?.frame.height ?? 0
        let visible = clip.documentVisibleRect
        let seenTop = visible.minY + header
        let seenHeight = visible.height - header
        var top = seenTop
        if target.maxY > seenTop + seenHeight { top = target.maxY - seenHeight }
        if rowRect.minY < top { top = rowRect.minY }
        guard top != seenTop else { return nil }
        return (clip, NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + (top - seenTop)))
    }

    /// The ME region's analysis is about to run: hold the row shut and — only
    /// if it turns out to be slow — put a "Loading…" row up, the way
    /// `beginOpening` does for a UEFI branch. The reading itself is the
    /// session's (`onOpenMERegion`), so this only keeps the placeholder's clock.
    func meRegionOpening(_ id: NodeID) {
        guard meOpening == nil else { return }
        meOpening = id
        Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(Self.placeholderDelay * 1_000_000_000)
            )
            guard let self, self.meOpening == id else { return }
            self.showingPlaceholder.insert(id)
            self.expandRow(id)
        }
    }

    /// The ME region's analysis has landed — or failed. The row's placeholder
    /// gives way: a row that never earned one simply opens now (the open
    /// `openMERegion(_:)` makes, a moment later); a row that did has its
    /// "Loading…" row replaced by the sub-tree, or shut again on a failure.
    func meRegionLoading(_ id: NodeID) {
        guard meOpening == id else { return }
        meOpening = nil
        guard showingPlaceholder.remove(id) != nil else { return }
        enqueue(animated: true) { [weak self] in
            guard let self, let item = self.outlineItem(for: id) else { return }
            if self.meRoots.isEmpty {
                self.panelCollapses { self.outline.collapseItem(item) }
            } else {
                self.outline.reloadItem(item, reloadChildren: true)
            }
        }
    }

    /// The one "Loading…" row standing in for `id`'s branch.
    private func placeholder(under id: NodeID) -> UEFITreeRow {
        if let row = loadingRows[id] { return row }
        let row = UEFITreeRow(id, isLoading: true)
        loadingRows[id] = row
        return row
    }

    /// The outline's own item for this path, when it has a row.
    private func outlineItem(for id: NodeID) -> Any? {
        let row = outline.row(forItem: row(id))
        guard row >= 0 else { return nil }
        return outline.item(atRow: row)
    }

    /// The one row object standing for this place in the tree.
    private func row(_ id: NodeID) -> UEFITreeRow {
        if let row = rows[id] { return row }
        let row = UEFITreeRow(id)
        rows[id] = row
        return row
    }

    /// The node an outline item stands for, as the tree has it now. A
    /// "Loading…" row stands for no node at all — its `id` is the branch it is
    /// waiting on, not something to select, name or publish.
    private func node(of item: Any) -> UEFINode? {
        guard let row = item as? UEFITreeRow, !row.isLoading else { return nil }
        return tree?.node(row.id)
    }

    /// Whether a node of the UEFI tree is the ME region — the graft point the
    /// ME sub-tree opens under. The descriptor names it by its region type
    /// (0x02), and it is the one region the UEFI tree does not scan as a raw
    /// area: opening it runs the ME analysis instead (`Design/ME_REGION_IN_UEFI_TREE_PLAN.md`).
    private func isMERegion(_ node: UEFINode) -> Bool {
        node.kind == .region && node.subtype == UInt8(FlashRegionType.me.rawValue)
    }

    /// The one row object standing for this place in the presented ME tree, the
    /// way `row(_:)` does for the UEFI tree.
    private func meRow(_ path: [Int]) -> MEOutlineRow {
        if let row = meRows[path] { return row }
        let row = MEOutlineRow(path)
        meRows[path] = row
        return row
    }

    /// The presented ME node an outline item stands for, as the last show laid
    /// it out. Resolved by path from the presented roots, so a re-parse that
    /// moves a row is picked up on the next read rather than frozen into the
    /// row object.
    private func meNode(of row: MEOutlineRow) -> MEANode? {
        MEATree.node(at: row.path, in: meRoots)
    }

    /// What an ME row's cell reads in each column: the name for the Name
    /// column, nothing for Type and Subtype — the ME sub-tree is a semantic
    /// tree, not a structural one, and has no UEFI type or subtype to show.
    private func text(for node: MEANode, in column: NSUserInterfaceItemIdentifier) -> String {
        column == Column.name ? node.title : ""
    }

    /// The marks an outline item of either kind wears: a UEFI row's, worked out
    /// from the tree, or an ME row's, carried by the node itself.
    private func marks(of item: Any) -> ToolRowMarks {
        if let meRow = item as? MEOutlineRow {
            return meNode(of: meRow)?.marks ?? .none
        }
        return node(of: item).map { marks(for: $0) } ?? .none
    }

    /// The outline's own top level: one "Loading…" row while the tree is still
    /// working out what the top level is, and the presented rows once it has.
    private var topLevelRows: [Any] {
        isBuilding
            ? [placeholder(under: .root)]
            : UEFITreeDisplay.listed(presented.rows, showsEmptyPadding: showsEmptyPadding).map { row($0.id) }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item else {
            countedTopLevelRows = topLevelRows
            return countedTopLevelRows.count
        }
        if let meRow = item as? MEOutlineRow {
            return meNode(of: meRow)?.children.count ?? 0
        }
        guard let row = item as? UEFITreeRow, !row.isLoading else { return 0 }
        return childrenList(for: row.id).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let row = item as? MEOutlineRow {
            let children = meNode(of: row)?.children ?? []
            return meRow(children[index].path)
        }
        guard let item, let row = item as? UEFITreeRow, !row.isLoading
        else { return countedTopLevelRows[index] }
        return childrenList(for: row.id)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        if let meRow = item as? MEOutlineRow {
            return meNode(of: meRow)?.isExpandable ?? false
        }
        guard let node = node(of: item) else { return false }
        // The ME region node offers the triangle even though the UEFI tree
        // marks it non-expandable: it opens the ME sub-tree, not a raw area.
        if isMERegion(node) { return true }
        // A branch read to nothing but empty padding has nothing to open on
        // while that padding is hidden.
        return node.isExpandable
            || !UEFITreeDisplay.listed(node.children, showsEmptyPadding: showsEmptyPadding).isEmpty
    }

    /// The loading row is a placeholder, not a node — nothing to select, no
    /// zone to publish, no menu to offer. An ME row is always selectable: it is
    /// a real row of the sub-tree, and selecting it is what reads its detail.
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        if item is MEOutlineRow { return true }
        return (item as? UEFITreeRow)?.isLoading == false
    }

    /// A row's cell, view-based and with its text centred.
    ///
    /// Not `objectValueFor`: that is the cell-based path, and an
    /// `NSTextFieldCell` draws its text against the TOP of the row rather than
    /// down the middle of it, which reads as every row in the tree sitting too
    /// high. Every other table in the project is view-based for the same
    /// reason.
    func outlineView(
        _ outlineView: NSOutlineView,
        viewFor tableColumn: NSTableColumn?,
        item: Any
    ) -> NSView? {
        guard let identifier = tableColumn?.identifier else { return nil }
        if (item as? UEFITreeRow)?.isLoading == true {
            // Built the same way a real row's cell is, warning view included:
            // cells go back into one reuse pool per column, and a placeholder
            // that made a Name cell without the warning would hand it on to
            // the next flagged row, which then has nowhere to draw its
            // triangle.
            let cell = outlineView.makeView(withIdentifier: identifier, owner: self)
                as? NSTableCellView
                ?? ToolPanelTable.makeCell(identifier: identifier,
                                           warning: identifier == Column.name,
                                       badges: identifier == Column.name)
            cell.textField?.stringValue = identifier == Column.name ? L("Loading…") : ""
            cell.textField?.font = ToolPanelFont.body()
            // The colour too: cells share one pool per column, so a cell that
            // was grey for an empty ME section would hand its grey on to a
            // placeholder that has nothing to do with it.
            cell.textField?.textColor = .labelColor
            if identifier == Column.name {
                ToolPanelTable.dress(cell, with: .none)
            }
            return cell
        }
        if let meRow = item as? MEOutlineRow {
            guard let node = meNode(of: meRow) else { return nil }
            let cell = outlineView.makeView(withIdentifier: identifier, owner: self)
                as? NSTableCellView
                ?? ToolPanelTable.makeCell(identifier: identifier,
                                           warning: identifier == Column.name,
                                           badges: identifier == Column.name)
            cell.textField?.stringValue = text(for: node, in: identifier)
            cell.textField?.font = ToolPanelFont.body()
            // A section that holds nothing reads grey — the whole row, name
            // included, every column: it is a place in the layout rather than
            // something to go and look at. The ME Analyzer draws it this way,
            // and greying the value alone left the row reading as loud as a
            // real one, with the quiet half looking like a rendering slip.
            cell.textField?.textColor = node.isEmptySection
                ? .secondaryLabelColor
                : .labelColor
            // The Name column wears the row's marks, the way a UEFI row does —
            // the rail and badges the ME node was built with.
            if identifier == Column.name {
                ToolPanelTable.dress(cell, with: node.marks)
            }
            return cell
        }
        guard let node = node(of: item) else { return nil }
        let cell = outlineView.makeView(withIdentifier: identifier, owner: self)
            as? NSTableCellView
            ?? ToolPanelTable.makeCell(identifier: identifier,
                                       warning: identifier == Column.name,
                                       badges: identifier == Column.name)
        // The (i) answers here, wherever the window's focus is: up the
        // responder chain it reached this controller only from its own panel.
        (cell.viewWithTag(ToolPanelTable.codeInfoTag) as? NSButton)?.target = self
        (cell.viewWithTag(ToolPanelTable.codeInfoTag) as? ToolPanelModuleInfoButton)?.isECImage =
            UEFICodeCandidates.isECImage(node)
        cell.textField?.stringValue = text(for: node, in: identifier)
        // Set per row, not once when the cell is made: a reused cell carries
        // the font it was made with, and the zoom moves under it.
        cell.textField?.font = ToolPanelFont.body()
        // The colour too, for the same reason. Empty padding, free space and
        // an erased pad file read grey, the whole row, the way an empty ME section does; every
        // other row is back to the label colour, whatever the cell wore last.
        // A record of Insyde's `$DMI` that a later one replaced reads grey as
        // well: it is history, not the value in force.
        let replaced = node.kind == .insydeDMIRecord
            && tree?.spaceReaders.reader(for: node.space).map { UEFIInsydeDMIDetail.isReplaced(node, reader: $0) } == true
        cell.textField?.textColor = UEFITreeDisplay.isEmptySpace(node) || replaced
            ? .secondaryLabelColor
            : .labelColor
        // The Name column wears the row's icons: its problem, with what is
        // wrong under the pointer, and its badges (`Design/ROW_MARKS.md`).
        if identifier == Column.name {
            ToolPanelTable.dress(cell, with: marks(for: node))
        }
        return cell
    }

    /// What a row wears besides its name, decided in the pure target.
    private func marks(for node: UEFINode) -> ToolRowMarks {
        guard let image else { return .none }
        // The bytes, only for a row whose marks are read off them.
        let reader = node.kind == .lenvBlock ? tree?.spaceReaders.reader(for: node.space) : nil
        let isOpen = outline.isItemExpanded(row(node.id))
        return UEFITreeMarks.marks(for: node, in: image, badChecksums: badChecksums[node.id] ?? [],
                                   isOpen: isOpen, reader: reader,
                                   code: codeAnalysis[node.id],
                                   codeModule: UEFITreeMarks.codeModule(node, analyzed: codeAnalysis, in: image),
                                   origin: UEFITreeMarks.origin(of: node, origins: codeOrigins,
                                                                analyzed: Set(codeAnalysis.keys), in: image),
                                   moduleInfo: UEFITreeMarks.summaryImage(of: node, described: codeDescribed,
                                                                          in: image) != nil,
                                   in: Localization.appLanguage)
    }

    /// One row's marks again, on its row view and its Name cell — what a row
    /// opening or shutting changes: a compressed section wears the rail only
    /// while it is open on its subtree.
    private func updateMarks(ofItem item: Any?) {
        guard let item, let node = node(of: item) else { return }
        let index = outline.row(forItem: item)
        guard index >= 0 else { return }
        let marks = marks(for: node)
        (outline.rowView(atRow: index, makeIfNecessary: false) as? ToolPanelRowView)?.marks = marks
        let column = outline.column(withIdentifier: Column.name)
        if column >= 0,
           let cell = outline.view(atColumn: column, row: index, makeIfNecessary: false) as? NSTableCellView {
            ToolPanelTable.dress(cell, with: marks)
        }
    }

    /// The row views that are on screen, given their background and rail
    /// again. Reloading cells does not reach a row view, so a show that only
    /// re-renders the cells — a checksum pass, a branch opening — ends here.
    private func updateRowMarks() {
        outline.enumerateAvailableRowViews { rowView, row in
            guard let rowView = rowView as? ToolPanelRowView else { return }
            rowView.showsMarkings = legend.showsMarkings
            rowView.marks = outline.item(atRow: row).map { marks(of: $0) } ?? .none
        }
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView = outlineView.makeView(withIdentifier: Self.rowViewIdentifier, owner: self)
            as? ToolPanelRowView ?? {
                let created = ToolPanelRowView()
                created.identifier = Self.rowViewIdentifier
                return created
            }()
        rowView.showsMarkings = legend.showsMarkings
        rowView.marks = marks(of: item)
        return rowView
    }

    private func text(
        for node: UEFINode, in column: NSUserInterfaceItemIdentifier
    ) -> String {
        switch column {
        case Column.type:
            return UEFITreeDisplay.typeText(for: node)
        case Column.subtype:
            return UEFITreeDisplay.subtypeText(for: node, in: Localization.appLanguage)
        default:
            // A variable's row says its value, which is bytes in the node's
            // space; a VSS one is read by its store's format, and the store
            // is in the tree as it has been opened, not in the image.
            let reader = UEFITreeDisplay.showsValue(node) ? tree?.spaceReaders.reader(for: node.space) : nil
            let store = (node.kind == .vssEntry || node.kind == .lenvEntry || node.kind == .ldbgEntry)
                && !node.id.path.isEmpty
                ? tree?.node(NodeID(Array(node.id.path.dropLast()))) : nil
            return UEFITreeDisplay.name(for: node, catalogue: catalogue, in: image, reader: reader, store: store, language: Localization.appLanguage)
        }
    }

    /// The menu a right-click asks for, from what the node under the pointer
    /// offers: Fix Checksum when its checksum is wrong, an export when it is —
    /// or is inside — a compressed section that opened; then, on every UEFI
    /// row, Copy Name and Add Annotation…. Fix greys out on a read-only file
    /// rather than vanishing, so the menu still says what fixing would do. It
    /// is never offered inside a compressed section: the file holds those
    /// bytes compressed.
    private func contextMenu(for event: NSEvent) -> NSMenu? {
        let point = outline.convert(event.locationInWindow, from: nil)
        let row = outline.row(at: point)
        guard row >= 0, let clicked = outline.item(atRow: row), let node = node(of: clicked) else {
            return nil
        }
        let items = treeMenuItems(for: node)
        guard !items.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach(menu.addItem)
        return menu
    }

    /// The right-click menu's items on a UEFI row.
    private func treeMenuItems(for node: UEFINode) -> [NSMenuItem] {
        var items = nodeMenuItems(for: node)
        // help: panel.uefi.copy-name
        // The name as the row reads it: what a technician pastes into a
        // search, a report or a message.
        if !items.isEmpty { items.append(.separator()) }
        let copyName = NSMenuItem(title: L("Copy Name"), action: #selector(copyNodeNameClicked(_:)), keyEquivalent: "")
        copyName.target = self
        copyName.representedObject = text(for: node, in: Column.name)
        items.append(copyName)
        // help: panel.uefi.annotate-node
        if onAnnotateNode != nil {
            if !items.isEmpty { items.append(.separator()) }
            let item = NSMenuItem(title: L("Add Annotation…"), action: #selector(annotateNodeClicked(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = node.id
            items.append(item)
        }
        return items
    }

    /// Turns the empty padding rows on or off, and remembers the choice.
    func setShowsEmptyPadding(_ shows: Bool) {
        guard shows != showsEmptyPadding else { return }
        showsEmptyPadding = shows
        ToolPanelFont.defaults.set(shows, forKey: Self.showsEmptyPaddingKey)
        updateFilter()
        outline.reloadData()
        updateRowMarks()
    }

    /// The reveal reached empty padding, which the tree hides: asks whether to
    /// show it, and runs `then` once it is shown.
    func askToShowEmptyPadding(then: @escaping () -> Void) {
        let answer: (Bool) -> Void = { [weak self] yes in
            guard yes, let self else { return }
            self.setShowsEmptyPadding(true)
            then()
        }
        if let question = emptyPaddingQuestion { question(answer); return }
        let alert = NSAlert()
        alert.messageText = L("The node under the caret is empty padding")
        alert.informativeText = L("Empty padding is hidden in the tree. Show it?")
        alert.addButton(withTitle: L("Show Empty Padding"))
        alert.addButton(withTitle: L("Cancel"))
        if let window = view.window {
            alert.beginSheetModal(for: window) { answer($0 == .alertFirstButtonReturn) }
        } else {
            answer(alert.runModal() == .alertFirstButtonReturn)
        }
    }

    @objc private func paddingItemClicked() {
        setShowsEmptyPadding(!showsEmptyPadding)
    }

    /// The filter's menu, under its icon.
    @objc private func filterClicked() {
        filterButton.menu?.popUp(
            positioning: nil, at: NSPoint(x: 0, y: filterButton.bounds.maxY + 4), in: filterButton
        )
    }

    /// The menu's ticks, and the icon tinted while the tree lists more than
    /// it does by default.
    private func updateFilter() {
        paddingItem.state = showsEmptyPadding ? .on : .off
        supersededItem.state = showsSupersededEntries ? .on : .off
        filterButton.contentTintColor = showsEmptyPadding || showsSupersededEntries
            ? .controlAccentColor : .secondaryLabelColor
    }

    // help: panel.uefi.variable-history
    // help: panel.uefi.map-regions
    /// A table row's link was clicked: where it leads.
    private func follow(_ target: UEFIDetailTable.Target) {
        // A link followed from the large view closes it first: where it goes
        // is the dump or the tree, and the card would stand in front of both.
        detailPane.closeQuickLook()
        switch target {
        case .node(let node): onFollowNode?(node)
        case .range(let range, let name): onOutlineRange?(range, name)
        case .code(let image, let address): onOpenCodeAt?(image, address)
        }
    }

    /// Turns the superseded copies' rows on or off, and remembers the choice.
    func setShowsSupersededEntries(_ shows: Bool) {
        guard shows != showsSupersededEntries else { return }
        showsSupersededEntries = shows
        ToolPanelFont.defaults.set(shows, forKey: Self.showsSupersededEntriesKey)
        updateFilter()
        outline.reloadData()
        updateRowMarks()
    }

    @objc private func supersededItemClicked() {
        setShowsSupersededEntries(!showsSupersededEntries)
    }

    /// What the tree's menu offers for one node.
    private func nodeMenuItems(for node: UEFINode) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if !(badChecksums[node.id]?.isEmpty ?? true), node.space == .file {
            let item = NSMenuItem(
                title: L("Fix Checksum"),
                action: #selector(fixChecksumClicked(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.isEnabled = canWrite
            // The node the click was on, read back when the item fires — by id,
            // not by node: a parse between the click and the action re-reads
            // the tree, and the id is what still points at the node.
            item.representedObject = node.id
            items.append(item)
        }
        // A LENV block, or an entry in one: the block it opens decoded, and
        // whether the file holds it encoded — which is what tells the bytes
        // as stored from the bytes decoded, in every item below.
        let lenv = image.flatMap { image in
            tree?.spaceReaders.reader(for: .file).flatMap {
                UEFILenovoDMIDetail.decodableBlock(for: node, image: image, reader: $0)
            }
        }
        let encoded = lenv?.block.encoding == .encoded
        let hasCode = (codeAnalysis[node.id] != nil)
        // Every node can be taken out and read as a file of its own, and a
        // node with a header can have its body taken out without it. An
        // analyzed image is the one exception: Open with Code holds the body
        // and more, so the body item is not offered.
        for body in [false, true] {
            guard !body || UEFIPresenter.offersBodyOpen(for: node, hasCode: hasCode),
                  let title = UEFIPresenter.nodeOpenTitle(for: node, body: body, encoded: encoded),
                  !body || !node.header.isEmpty
            else { continue }
            let item = NSMenuItem(title: title.text, action: #selector(openNodeClicked(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = NodeOpenTarget(id: node.id, body: body)
            // A block stored in the clear is its bytes as they read: opening
            // it is opening the block, which goes back with its checksum
            // recomputed — one item, not two that open the same bytes.
            if !body, node.kind == .lenvBlock, lenv != nil, !encoded {
                item.action = #selector(openDecodedBlockClicked(_:))
                item.representedObject = node.id
            }
            items.append(item)
        }
        if hasCode {
            // help: panel.uefi.open-with-code
            let item = NSMenuItem(
                title: L("Open with Code"), action: #selector(openWithCodeClicked(_:)),
                keyEquivalent: "")
            item.target = self
            item.representedObject = node.id
            items.append(item)
        }
        // The same bytes, saved to a file rather than opened.
        for body in [false, true] {
            guard let title = UEFIPresenter.nodeSaveTitle(for: node, body: body, encoded: encoded),
                  !body || !node.header.isEmpty
            else { continue }
            let item = NSMenuItem(title: title.text, action: #selector(saveNodeClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NodeOpenTarget(id: node.id, body: body)
            items.append(item)
        }
        // A node of either Top Swap block steps to its twin in the other, so
        // the reader sees which copy of a volume or file stands for which.
        if let image, let counterpart = UEFITopSwap.counterpart(of: node, in: image) {
            let item = NSMenuItem(
                title: counterpart.menuTitle.text,
                action: #selector(goToTopSwapCounterpartClicked(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = node.id
            items.append(item)
        }
        if let decompressed = UEFIPresenter.decompressedBody(for: node) {
            let open = NSMenuItem(
                title: decompressed.openTitle.text,
                action: #selector(openDecompressedClicked(_:)),
                keyEquivalent: ""
            )
            open.target = self
            open.representedObject = node.id
            items.append(open)
            let item = NSMenuItem(
                title: decompressed.saveTitle.text,
                action: #selector(saveDecompressedClicked(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = node.id
            items.append(item)
        }
        // A LENV block encoded, or an entry in one, opens the block decoded:
        // the entries read as text and can be typed over, and go back
        // encoded. From an entry the block opens on that entry. In a block
        // stored in the clear — one already opened decoded — there is
        // nothing to decode, and the items above are the whole of it.
        // help: panel.uefi.open-decoded-block
        if lenv != nil, encoded {
            let open = NSMenuItem(
                title: L("Open Decoded “%1$@”", node.name),
                action: #selector(openDecodedBlockClicked(_:)),
                keyEquivalent: ""
            )
            open.target = self
            open.representedObject = node.id
            items.append(open)
        }
        if UEFIPresenter.isBZip2Variable(node) {
            let open = NSMenuItem(
                title: L("Open Decompressed Variable"),
                action: #selector(openUnpackedClicked(_:)),
                keyEquivalent: ""
            )
            open.target = self
            open.representedObject = node.id
            items.append(open)
        }
        // Offered on a read-only file too: comparing writes nothing, and the
        // sheet says that writing is what it cannot do.
        if UEFIPresenter.isBIOSRegion(node) {
            let item = NSMenuItem(
                title: L("Compare with PFAT Update File…"),
                action: #selector(compareWithUpdateClicked(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = node.id
            items.append(item)
        }
        // What a double click on the row opens comes first, so the reader
        // sees which of the items that is (`UEFIToolSession.openNodeContent`).
        if let first = items.firstIndex(where: { opensAsDoubleClick($0, node: node,
                                                                       decodable: lenv != nil && (encoded || node.kind == .lenvBlock)) }),
           first > 0 {
            items.insert(items.remove(at: first), at: 0)
        }
        return items
    }

    /// Whether `item` opens what a double click on `node`'s row opens: the
    /// block decoded for a LENV block or entry, otherwise what the node's
    /// content is (`UEFIPresenter.content(of:)`).
    private func opensAsDoubleClick(_ item: NSMenuItem, node: UEFINode, decodable: Bool) -> Bool {
        if decodable { return item.action == #selector(openDecodedBlockClicked(_:)) }
        switch UEFIPresenter.openChoice(for: node, hasCode: (codeAnalysis[node.id] != nil)) {
        case .code:
            return item.action == #selector(openWithCodeClicked(_:))
        case .decompressedBody:
            return item.action == #selector(openDecompressedClicked(_:))
        case .body:
            return item.action == #selector(openNodeClicked(_:)) && (item.representedObject as? NodeOpenTarget)?.body == true
        case .node:
            return item.action == #selector(openNodeClicked(_:)) && (item.representedObject as? NodeOpenTarget)?.body == false
        }
    }

    @objc private func compareWithUpdateClicked(_ sender: NSMenuItem) {
        guard let nodeID = sender.representedObject as? NodeID else { return }
        onCompareWithUpdate?(nodeID)
    }

    /// Which node an Open item means, and whether it means its body. Carried by
    /// id rather than by node: a parse between the click and the action re-reads
    /// the tree, and the id is what still points at the node.
    private struct NodeOpenTarget {
        let id: NodeID
        let body: Bool
    }

    @objc private func openNodeClicked(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? NodeOpenTarget else { return }
        onOpenNode?(target.id, target.body)
    }

    /// Shows the summary popover of module `name` beside `view` at once;
    /// what is still loading fills it as it comes.
    func showModuleSummary(name: String, beside view: NSView) -> ToolPanelModuleSummaryPopover {
        moduleSummaryPopover?.close()
        let popover = ToolPanelModuleSummaryPopover(name: name)
        moduleSummaryPopover = popover
        popover.show(relativeTo: view.bounds, of: view)
        return popover
    }

    @objc private func openWithCodeClicked(_ sender: NSMenuItem) {
        guard let nodeID = sender.representedObject as? NodeID else { return }
        onOpenCode?(nodeID)
    }

    @objc private func saveNodeClicked(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? NodeOpenTarget else { return }
        onSaveNode?(target.id, target.body)
    }

    @objc private func goToTopSwapCounterpartClicked(_ sender: NSMenuItem) {
        guard let nodeID = sender.representedObject as? NodeID else { return }
        onGoToTopSwapCounterpart?(nodeID)
    }

    @objc private func fixChecksumClicked(_ sender: NSMenuItem) {
        guard let nodeID = sender.representedObject as? NodeID else { return }
        onFixChecksum?(nodeID)
    }

    @objc private func saveDecompressedClicked(_ sender: NSMenuItem) {
        guard let nodeID = sender.representedObject as? NodeID else { return }
        onSaveDecompressed?(nodeID)
    }

    @objc private func copyNodeNameClicked(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(name, forType: .string)
    }

    @objc private func annotateNodeClicked(_ sender: NSMenuItem) {
        guard let nodeID = sender.representedObject as? NodeID else { return }
        onAnnotateNode?(nodeID)
    }

    @objc private func openDecodedBlockClicked(_ sender: NSMenuItem) {
        guard let nodeID = sender.representedObject as? NodeID else { return }
        onOpenDecodedBlock?(nodeID)
    }

    @objc private func openUnpackedClicked(_ sender: NSMenuItem) {
        guard let nodeID = sender.representedObject as? NodeID else { return }
        onOpenUnpacked?(nodeID)
    }

    @objc private func openDecompressedClicked(_ sender: NSMenuItem) {
        guard let nodeID = sender.representedObject as? NodeID else { return }
        onOpenDecompressed?(nodeID)
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        // Before the guard: a row the panel opens itself changes its rail too.
        updateMarks(ofItem: notification.userInfo?["NSObject"])
        // A row the reader opened brings what it holds into view.
        if !isPanelExpanding, let item = notification.userInfo?["NSObject"] {
            DispatchQueue.main.async { [weak self] in self?.scrollToShowChildren(of: item) }
        }
        guard !isShowingState else { return }
        onOpenRowsChanged?()
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        !foldsBeforeScrolling(item)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        updateMarks(ofItem: notification.userInfo?["NSObject"])
        noteCollapse(notification)
        guard !isShowingState else { return }
        onOpenRowsChanged?()
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        // Where the Contents search would start, whoever moved the selection.
        searchBar.selectedNodeName = selectedNode().flatMap { id in
            tree?.node(id).map { UEFITreeDisplay.name(for: $0, catalogue: catalogue, in: image, language: Localization.appLanguage) }
        }
        guard !isShowingState else { return }
        // The reader went somewhere else: what the search opened stays as it is.
        searchOpenings.release()
        // A row chosen is where the next search starts. A selection that went
        // because its branch was shut is not a choice: the search goes on from
        // where it was.
        if outline.selectedRow >= 0 { searchCursor = nil }
        if outline.isHandlingClick { onWillChoose?() }
        isReportingReadersSelection = true
        defer { isReportingReadersSelection = false }
        chooseNode(atRow: outline.selectedRow)
    }

    /// A row was chosen — by a selection that moved, or by a click on the row
    /// that was already the selection. Both publish the row's zone; the outline
    /// only reports the second kind itself (see `UEFIOutlineView`).
    /// A double click: the node's content opens as a panel. A row that is no
    /// UEFI node — an ME row, a Loading row — has none to open.
    private func openContent(atRow row: Int) {
        guard row >= 0, let item = outline.item(atRow: row) else { return }
        // An ME row opens through the ME tree, by its path there.
        if let meRow = item as? MEOutlineRow {
            onOpenME?(meRow.path)
            return
        }
        guard let node = node(of: item) else { return }
        if UEFIPresenter.openChoice(for: node, hasCode: (codeAnalysis[node.id] != nil)) == .code {
            onOpenCode?(node.id)
        } else {
            onOpenContent?(node.id)
        }
    }


    private func chooseNode(atRow row: Int) {
        let item = row >= 0 ? outline.item(atRow: row) : nil
        // The panel's own focus moves with the row at once. The session
        // follows a reader's choice a moment later, and a refresh of the table
        // in between — a checksum pass landing — would otherwise reveal the
        // focus the panel still held, and take the row back to it.
        // An ME row resolves against the presented ME tree, not the UEFI tree,
        // so it is published on its own callback with its ME path.
        if let meRow = item as? MEOutlineRow {
            meFocus = meRow.path
            focus = nil
            onSelectME?(meRow.path)
            return
        }
        focus = (item as? UEFITreeRow)?.id
        meFocus = nil
        onSelect?((item as? UEFITreeRow)?.id)
    }
}

/// The tree, with two behaviours past NSOutlineView's.
///
/// It answers a right-click itself: a plain outline given a `menu` pops it
/// over every row — a flagged node's Fix Checksum item and a clean row's empty
/// menu alike — but AppKit asks `menu(for:)` first and shows nothing when it
/// answers nil, which is how a clean row gets no popup at all. The controller
/// decides per row.
///
/// And it reports a plain click on the row that is already the one selection.
/// AppKit treats that click as a change of nothing and posts no
/// `selectionDidChange`, so it would answer nothing — though a click that moved
/// the selection would publish the row's zone. A row the reveal chose sits in
/// exactly that state: shown and selected, but deliberately not published (the
/// dump does not move). A click on it is how the user asks for the zone, so it
/// chooses the row afresh. The disclosure triangle, a double click and a
/// modifier click keep their own meanings.
private final class UEFIOutlineView: ToolPanelOutlineView {
    /// What a right-click on this outline offers, decided on the main actor.
    var onContextMenu: ((NSEvent) -> NSMenu?)?
    /// A plain click landed on the row that was already selected.
    var onRowReclick: ((Int) -> Void)?
    /// A plain double click landed on a row, not on its disclosure triangle.
    var onRowDoubleClick: ((Int) -> Void)?
    /// The least height the table keeps, whatever its rows: held while a row
    /// folds, so the rows going away do not pull the table's end up past the
    /// view mid-fold. Let go, the table is sized to its rows again.
    var heldHeight: CGFloat = 0 {
        didSet { if heldHeight < oldValue { tile() } }
    }

    /// Asked first of every key press: true when the panel has taken it to
    /// press again later — the table is still changing, and the row it would
    /// move from is not where it will be.
    var holdsKey: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if holdsKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(NSSize(width: newSize.width, height: max(newSize.height, heldHeight)))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenu?(event)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        let clickedItem = clickedRow >= 0 ? item(atRow: clickedRow) : nil
        let wasSelected = clickedRow >= 0 && selectedRowIndexes.contains(clickedRow)
        let wasExpanded = clickedItem.map { isItemExpanded($0) }
        // The triangle folds or unfolds on every click, however quick.
        let onDisclosure = clickedRow >= 0
            && frameOfOutlineCell(atRow: clickedRow).insetBy(dx: -2, dy: -2).contains(point)
            && !frameOfOutlineCell(atRow: clickedRow).isEmpty
        super.mouseDown(with: event)

        if event.clickCount == 2, clickedRow >= 0, !onDisclosure,
           event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty {
            onRowDoubleClick?(clickedRow)
            return
        }

        // A click that moved the selection needs no help — the outline reports
        // it. Only the click on the row that was already selected is answered
        // here (see the class doc).
        guard wasSelected, let clickedItem, let wasExpanded else { return }
        guard clickedRow == selectedRow,
              event.clickCount == 1,
              event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
              // Not the disclosure triangle: that click folds or unfolds, and
              // keeps meaning what it always meant.
              !frameOfOutlineCell(atRow: clickedRow).insetBy(dx: -2, dy: -2).contains(point),
              isItemExpanded(clickedItem) == wasExpanded
        else { return }
        onRowReclick?(clickedRow)
    }
}

// help: panel.uefi.module-summary
extension UEFIToolViewController: ToolPanelModuleInfoResponder {
    /// A module file's (i): the row it sits in names the file, and the file's
    /// described image is the one whose summary shows.
    func showModuleInfo(_ sender: NSButton) {
        let row = outline.row(for: sender)
        guard row >= 0, let node = node(of: outline.item(atRow: row) as Any), let image else { return }
        // help: panel.uefi.ec-image
        if UEFICodeCandidates.isECImage(node) {
            onECImageInfo?(node.id, sender)
            return
        }
        guard let module = UEFITreeMarks.summaryImage(of: node, described: codeDescribed, in: image)
        else { return }
        onModuleInfo?(module, sender)
    }
}
