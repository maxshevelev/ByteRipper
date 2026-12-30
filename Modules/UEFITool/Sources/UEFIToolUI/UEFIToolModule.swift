import Analytics
import AgentKit
import AppKit
import CodeAnalysis
import ECImage
import ECRuntimeData
import ECRuntimeTables
import HelpBook
import LenovoDMI
import Localization
import PartCodec
import MEFirmware
import MEPresentation
import MEReads
import ToolModuleKit
import UEFIContentSource
import UEFIImage
import UEFITool

/// The structure of a UEFI firmware image, read and shown
/// (`Design/UEFI_STRUCTURE_TOOL.md`).
///
/// A bench opens a dump and wants to see what is in it — the volumes, the files
/// in them, the sections in those — and, for the one node it is looking at,
/// where it is and what its header says. It answers by reading, never by
/// assuming: the tree is the parser's, and the detail is the node's header read
/// back through the same reader.
public enum UEFIToolModule: ToolModule {
    // help: panel.uefi
    public static let identifier = "dev.maxik.tool.uefi-structure"
    public static let title = L("UEFI Structure")
    public static let helpTopic: HelpTopicID? = .toolUEFI
    /// Three columns — name, type, subtype — and a list of label/value fields:
    /// the same room the FIT table takes, more than the minimap's 120.
    public static let preferredPanelWidth: CGFloat = 480

    /// Where stored code analyses are read from. Nil until the app configures
    /// it, or a test points it at a temporary store: a panel with no store is a
    /// panel with no code badges, not an error. The app sets it to the skill's
    /// own Application Support folder at launch.
    public static var codeAnalysisRoot: URL? {
        didSet {
            guard codeAnalysisRoot != oldValue else { return }
            NotificationCenter.default.post(name: CodeAnalysisPaths.rootDidChange, object: nil)
        }
    }

    /// Use the local store the Ghidra skill writes to
    /// (`~/Library/Application Support/ByteRipper/Analysis`).
    public static func useDefaultCodeAnalysisStore() {
        codeAnalysisRoot = CodeAnalysisPaths.defaultRoot
    }

    /// How long a branch may take to be read before the row waiting on it says
    /// "Loading…". Under this the row simply opens when it is ready, and no
    /// placeholder is drawn at all — which is what keeps a fast branch from
    /// costing two animations over the same rows.
    ///
    /// Settable so a test can take the timing out of the picture and drive the
    /// slow path on demand.
    @MainActor public static var loadingRowDelay: TimeInterval = 0.2

    /// The choice a session parked into the workspace, for one starting at
    /// the next launch.
    public static func restoredState(from data: Data) -> (any ToolSessionState)? {
        UEFIParkedState.decoded(from: data)
    }

    @MainActor public static func makeSession(host: any ToolHost) -> any ToolSession {
        UEFIToolSession(host: host)
    }

    /// The tree, a node, a search, an address — answered with the panel
    /// open or not (`UEFIAgentQueries`, `Design/AGENT_PLAN.md`).
    public static var agentQueries: [ToolAgentQuery] {
        UEFIAgentQueries.all(catalogue: agentCatalogue) + UEFIAgentChecksums.all + UEFIAgentRegions.all + UEFIAgentDMI.all
            + UEFIAgentVariables.queries
            + UEFIAgentNodeData.all
    }

    /// The GUID catalogue for an agent's `uefi_node`: the one the panel holds,
    /// or the download — waited for a few seconds at most, so a bench with no
    /// network answers without the catalogue's names rather than late.
    @Sendable public static func agentCatalogue() async -> GuidsCatalogue {
        let source = await MainActor.run { UEFIToolSession.guidsSource }
        return await withTaskGroup(of: GuidsCatalogue?.self) { group in
            group.addTask { try? await source.guids() }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .empty
        }
    }

    /// The variables of two dumps, set side by side by name and GUID.
    public static var agentComparisons: [ToolAgentComparison] { UEFIAgentVariables.comparisons }

    /// A node's checksum put right, applied by the app if the person allows.
    public static var agentEdits: [ToolAgentEdit] { UEFIAgentEdits.all }

    /// Where a range of the file is in the tree, for a byte comparison's runs.
    public static var agentLocator: ToolAgentLocator? { UEFIAgentLocator.locator }

    /// Choosing a node in the open panel, and saying which one the reader
    /// chose.
    public static var agentActions: [ToolAgentAction] { [selectAction, selectionAction] }

    static let selectAction = ToolAgentAction(
        name: "uefi_select",
        title: "Choose a UEFI node in the panel",
        description: """
            Chooses a node in the open UEFI Structure panel, as a click would: the tree opens down to it \
            and selects it, the detail shows its fields, and the dump scrolls to its bytes with them \
            outlined. A step of the navigation history, so the person's Back returns. Needs the panel open \
            in the document's tab — `open_panel` opens it. The id is the one listed on the document the call \
            goes to: a part has its own ids, not its parent's.
            """,
        properties: ["node": AgentSchema.string("The node's id, e.g. \"0.2.5\".")],
        required: ["node"],
        changesView: true
    ) { session, arguments in
        guard let session = session as? UEFIToolSession else { throw AgentToolError("Not a UEFI Structure panel.") }
        return .json(try await session.agentSelect(UEFIAgentQueries.nodeID(arguments.string("node"))))
    }

    static let selectionAction = ToolAgentAction(
        name: "uefi_selection",
        title: "The UEFI node the reader chose",
        description: """
            The node chosen in the open UEFI Structure panel — what the person means by "this node" — \
            or null when nothing is chosen. Needs the panel open in the document's tab.
            """,
        changesView: false
    ) { session, _ in
        guard let session = session as? UEFIToolSession else { throw AgentToolError("Not a UEFI Structure panel.") }
        return .json(session.agentSelection())
    }
}

/// What the window's navigation history keeps of the panel: the row in
/// focus, one of the two halves of the selection.
enum UEFINavigationMark: Hashable {
    case node(NodeID)
    case me([Int])
}

/// What a parked session hands back: the node the user was looking at, and
/// nothing else. The tree itself is the pane's, not the session's — parking
/// costs it nothing and reactivating finds it exactly as it was left
/// (`ToolSession.parkedState`).
struct UEFIParkedState: PersistableToolSessionState {
    var focus: NodeID?
    /// The ME row the user was looking at, as its path under the ME region
    /// node. Kept apart from `focus` (a UEFI `NodeID`) because the two resolve
    /// against different trees, and only one is the active focus at a time.
    var meFocus: [Int]?
}

/// What one checksum pass hands back: for every node it read, the fields that
/// are wrong and the writes that would put them right — read together off the
/// main actor, because a pass reads every file body it covers and must never
/// run on show or in a table callback. The repairs are the half that makes a
/// wrong field say what it should be; the fields are the half the warning and
/// the icon key on.
///
/// A pass covers only the nodes that have just been materialized, never the
/// whole image: the tree grows a branch at a time, and each branch is read
/// once, as it appears.
private struct ChecksumPass: Sendable {
    let nodeRepairs: [NodeID: [ChecksumRepair]]
    let badChecksums: [NodeID: Set<UEFIChecksumField>]
}

/// The running instrument: read the pane's shared tree, show it, publish the
/// one zone for the node in focus, and say what that node is.
///
/// It never parses the image. Opening the panel yields the top level; a row
/// the reader opens materializes that one branch, off the main actor, with a
/// "Loading…" row in its place while it does; the address mapping is one
/// descent to the last node. Everything it materializes stays in the pane's
/// tree, so the next tool-module to want the same branch finds it open.
@MainActor public final class UEFIToolSession: ToolSession {
    private let host: any ToolHost
    private let controller: UEFIToolViewController

    /// The pane's one shared lazy tree — everything this panel shows is read
    /// through it: the outline's rows, the summary line, the detail's fields,
    /// and the mapping the Address row needs. Kept across every `show()`, and
    /// across every activation of this tool-module, so a panel switch costs
    /// nothing: whatever an earlier session (or MEA, or FIT) already opened is
    /// still open.
    private var tree: LazyUEFITree?
    /// Our subscription to that tree, so a branch someone else materialized
    /// reaches this panel's rows and its checksum pass too.
    private var observation: LazyUEFITree.ObserverToken?
    /// The tree this session built for itself, under a host that offers none —
    /// a test double. Dropped whenever the content changes, since it is over a
    /// frozen snapshot rather than the live file.
    private var ownTree: LazyUEFITree?

    /// Which nodes' checksums have been read so far, so each branch is read
    /// once as it appears rather than the whole image over again every time
    /// one more branch does.
    private var checkedIDs: Set<NodeID> = []
    /// How many checksum passes are running, and who is waiting for the last
    /// of them to land — what makes "the panel is showing this file" mean the
    /// flags on it are settled.
    private var checksumPassesInFlight = 0
    private var checksumWaiters: [() -> Void] = []
    /// Whether the mapping has been asked for since the last edit, so a second
    /// selection does not start a second descent to the Volume Top File.
    private var askedForAddresses = false
    /// Which nodes' checksums were found wrong, keyed by node id. Readable
    /// from outside so the app's tests can assert on it without reaching into
    /// a view.
    public private(set) var checksumProblems: [NodeID: Set<UEFIChecksumField>] = [:]
    /// The same passes' repairs, keyed by node id — what a wrong field should
    /// read, carried so the detail can quote it without re-reading the body.
    private var nodeRepairs: [NodeID: [ChecksumRepair]] = [:]

    /// The analyses the store holds, and what has been hashed against them.
    /// The index is a value reloaded when the tree or the store may have
    /// changed; `checked` keeps a branch from being hashed again, and `nodes`
    /// is what the tree dresses.
    private var codeAnalysisIndex = CodeAnalysisIndex.empty
    private var codeAnalysisChecked: Set<NodeID> = []
    /// The image nodes with a usable analysis, readable so the app's tests can
    /// assert on the badge's input without reaching into a view.
    public private(set) var codeAnalysisNodes: Set<NodeID> = []
    /// What each of those nodes opens: the newest readable analysis at the
    /// last scan. The tree draws only the ids; the menu and the panel need the
    /// manifest.
    private var codeAnalysisManifests: [NodeID: AnalysisManifest] = [:]
    /// How far each analyzed node's review has got, as the tree's badge draws it.
    private var codeReadiness: [NodeID: ToolRowMarks.CodeReadiness] {
        Dictionary(uniqueKeysWithValues: codeAnalysisNodes.map { node in
            (node, ToolRowMarks.CodeReadiness(codeAnalysisManifests[node]?.reviewProgress ?? .mechanical))
        })
    }
    /// Whose code each analyzed node's module is, as its review set it.
    private var codeOrigins: [NodeID: ModuleOrigin] {
        codeAnalysisManifests.compactMapValues { $0.reading?.origin }
            .filter { codeAnalysisNodes.contains($0.key) }
    }
    /// The analyzed nodes whose stored analysis carries a description.
    private var codeDescribed: Set<NodeID> {
        Set(codeAnalysisManifests.filter { $0.value.reading?.description != nil }.keys)
            .intersection(codeAnalysisNodes)
    }
    private var codeAnalysisRequest: Task<Void, Never>?
    /// Which scan is current; a result from an older reading is dropped.
    private var codeAnalysisGeneration = 0
    /// How many refreshes are opening the branches analyses name. An expansion
    /// then is that refresh's own work; refreshing again from `.expanded`
    /// would cancel the task that is about to scan.
    private var codeSourceMaterializationDepth = 0
    /// Says when the store changed. The store is written by the Ghidra skill,
    /// not by this app; the watcher's file-system events are what make a new
    /// analysis appear without the reader reopening the panel, and an idle
    /// store costs nothing at all.
    private var codeStoreWatcher: CodeStoreWatcher?
    private var codeStoreRootObserver: NSObjectProtocol?
    /// The store changed while a scan was running. The scan is not cancelled
    /// for it — a long one would never finish under a stream of writes — and
    /// runs again from the top once it is done.
    private var codeStoreChangedDuringScan = false
    /// The safety net under `CodeStoreWatcher`: a slow poll catches a change
    /// FSEvents missed while the Mac slept, and keeps a session honest if the
    /// stream could not be started at all.
    private var codeAnalysisFallback: Task<Void, Never>?
    /// App activation and system wake are the two moments FSEvents may have
    /// missed something; either asks for one refresh.
    private var codeStoreActivationObserver: NSObjectProtocol?
    private var codeStoreWakeObserver: NSObjectProtocol?
    /// Rare on purpose: the watcher is the trigger, this only catches up.
    private static let codeAnalysisFallbackInterval: Duration = .seconds(30)
    /// The node the user is looking at. Nil before a choice, and after an edit
    /// that lost it.
    private var focus: NodeID?
    /// What the latest selection drives, waiting for the run loop to come
    /// round (`followSelection`), and whether it is already on its way.
    private var followWork: (@MainActor () -> Void)?
    private var isFollowPending = false
    /// Which reading of the file is the current one. A file edited twice in
    /// quick succession has checksum passes in flight against both, and the
    /// one that finishes second is not necessarily the one that read the newer
    /// bytes.
    private var generation = 0
    /// The GUID catalogue the tree names are read from: empty until a fresh
    /// download lands, which then names the GUIDs for the rest of the session.
    /// A node with a GUID shows the GUID itself in the meantime.
    private var guids: GuidsCatalogue = .empty
    /// Which catalogue download is the current one, so a slow one does not
    /// overwrite a fresh one.
    private var guidsGeneration = 0

    // MARK: - The ME sub-tree

    /// The one engine instance this session keeps: `MEFirmwareAnalyzer` holds
    /// the data source, whose in-memory single-flight cache of MEA.dat is what
    /// makes re-reading the same dump cheap. The ME branch of the structure
    /// tree is built from its analysis, presented through the shared
    /// `MEPresentation` tree (`Design/ME_REGION_IN_UEFI_TREE_PLAN.md`).
    private let analyzer: MEFirmwareAnalyzer
    /// Where the fresh firmware database comes from. A test installs its own so
    /// the suite does not reach GitHub — the same public seam as
    /// `MEAToolSession.dataSource`, for the app-suite tests that drive this
    /// session end to end.
    ///
    /// The storage is the shared reads' (`MEReads`), so this and the ME
    /// Analyzer's seam are one source and a test that installs one covers both
    /// panels. The name is kept because this is the name this module's tests
    /// and doc comments use.
    static var dataSource: any MEADataSource {
        get { MEReads.dataSource }
        set { MEReads.dataSource = newValue }
    }
    /// The analysis the presented sub-tree was built from, kept so the lazy
    /// reads — the file names, the Checksums group's digests — can re-present
    /// the sub-tree from a fuller analysis once they land. Nil until the first
    /// analysis.
    private var meAnalysis: FirmwareAnalysis?
    /// What the presented analysis was read without, while the full reading
    /// is on the way (`MEAPending`).
    private var mePending: MEAPending = .nothing
    /// The presented ME sub-tree of the last analysis — the rows the ME region
    /// node opens onto. Empty until the analysis has run (or was cached), which
    /// is why the region's row is shut on first paint.
    private var meRoots: [MEANode] = []
    /// The ME row the user is looking at, as its path under the ME region node.
    /// Kept apart from `focus` (a UEFI `NodeID`): the two resolve against
    /// different trees, and only one is the active focus at a time.
    private var meFocus: [Int]?
    /// The in-flight ME analysis. Cancelling it stops nothing — the reading runs
    /// detached — so it is kept for the identity a landing is judged by
    /// (`meRun`), not as a way to stop the work.
    private var meTask: Task<Void, Never>?
    /// Which analysis is the current one. `generation` catches a landing whose
    /// file has since been re-read; this catches one a later open has already
    /// superseded within the same reading. The newer analysis owns the panel's
    /// "Loading…" row and the sub-tree it will present, so the older landing
    /// must end neither.
    private var meRun = 0
    /// The region node whose "Loading…" row an in-flight analysis put up, so the
    /// one place that takes the row down knows which row it is ending. Nil when
    /// no row is up.
    private var meLoadingID: NodeID?
    /// The status line while the ME region is read: the databases still
    /// downloading, then the analysis itself.
    private var meReadingStatus: MEAReadingStatus?
    /// The file names the ME sub-tree's rows are named with — the MFS volume's,
    /// the EFS volume's, and the ID-keyed Configuration records' — fetched from
    /// the firmware database the same way the ME Analyzer fetches them. The
    /// sub-tree is presented from these, so a re-present after a fetch fills the
    /// rows in with their names.
    private var meMfsNames: MFSFileNames = .none
    private var meEfsNames: EFSFileNames = .none
    private var meConfigPaths: ConfigRecordPaths = .none
    /// The in-flight file-name fetch, so a re-present asks once.
    private var meFileTableTask: Task<Void, Never>?
    /// Whether that fetch has been made for this reading, answered or not. A
    /// reading that could not reach the database — offline, rate-limited, a
    /// table that does not describe this volume — is not worth asking again:
    /// the answer would be the same, and each attempt costs the repository's
    /// own timeout while the reader waits behind it. Reset with the reading
    /// (`bind`), because a new analysis is a new question.
    private var askedForFileNames = false
    /// The in-flight digest computation for the Checksums group, so selecting
    /// the row twice asks once.
    private var meChecksumsTask: Task<Void, Never>?

    /// Listening for a newer `guids.csv`. Cancelled in `stop()`.
    private var guidsWatch: Task<Void, Never>?
    /// Listening for a newer firmware database. Cancelled in `stop()`.
    private var databaseWatch: Task<Void, Never>?
    /// The protected ranges asked for, a moment after an edit. Cancelled by the
    /// next edit, and in `stop()`.
    private var rangesRequest: Task<Void, Never>?
    /// Whether the line under the tree is an answer to something the user asked
    /// for — a fix that wrote, or a refusal. Such a line survives the re-read
    /// its own write caused and is wiped by the next re-read that is not its
    /// own (the check in `bind()`).
    private var noticeAnswersTheUser = false

    /// Where the fresh catalogue comes from. A test installs its own so the
    /// suite does not reach GitHub.
    public static var guidsSource: any GuidsSource = LongSoftGuidsRepository()

    /// Called on the main actor once the tree's top level is there and the
    /// panel has been shown. The build runs off the main actor, so a test that
    /// waited for it on the clock would be a test that fails on a busy
    /// machine. The image it is handed is the tree as materialized so far —
    /// the top level, plus whatever anything has since opened.
    public var onDisplay: ((UEFIImage?) -> Void)?

    /// Called on the main actor each time a checksum pass has landed and its
    /// findings are on screen. A branch's checksums are read after the branch
    /// itself arrives, so this is the seam a test waits on when what it is
    /// about is a flag rather than a row.
    public var onChecksums: (() -> Void)?

    public init(host: any ToolHost) {
        self.host = host
        controller = UEFIToolViewController(isInPart: host.isPart)
        self.analyzer = MEFirmwareAnalyzer(data: Self.dataSource)
        // The Contents search asks the way the dump's Find bar does, with its
        // recent queries and its pattern library, when the host has them.
        if let query = host.makePatternQuery() {
            controller.installPatternQuery(query)
        }
        controller.onSelect = { [weak self] nodeID in self?.select(nodeID) }
        controller.onWillChoose = { [weak self] in self?.host.noteNavigationStep() }
        controller.onSelectTop = { [weak self] in self?.showTopNode() }
        controller.onRevealAtCaret = { [weak self] in self?.revealNodeAtCaret() }
        controller.onShowDMIStore = { [weak self] index in self?.showDMIStore(index) }
        controller.onFollowNode = { [weak self] nodeID in self?.followLink(to: nodeID) }
        controller.onFixChecksum = { [weak self] nodeID in
            self?.fixChecksum(for: nodeID)
        }
        controller.onSaveDecompressed = { [weak self] nodeID in
            self?.saveDecompressed(for: nodeID)
        }
        controller.onOpenContent = { [weak self] nodeID in
            self?.openNodeContent(for: nodeID)
        }
        controller.onOpenCode = { [weak self] nodeID in
            self?.openCode(for: nodeID)
        }
        controller.onModuleInfo = { [weak self] nodeID, view in
            self?.showModuleSummary(for: nodeID, beside: view)
        }
        controller.onECImageInfo = { [weak self] nodeID, view in
            self?.showECImageInfo(for: nodeID, beside: view)
        }
        controller.onOpenDecompressed = { [weak self] nodeID in
            self?.openDecompressedInNewTab(for: nodeID)
        }
        controller.onOpenUnpacked = { [weak self] nodeID in
            self?.openUnpackedInNewTab(for: nodeID)
        }
        controller.onOpenDecodedBlock = { [weak self] nodeID in
            self?.openDecodedBlock(for: nodeID)
        }
        controller.onCompareWithUpdate = { [weak self] nodeID in
            self?.compareWithUpdate(for: nodeID)
        }
        if host.canAnnotate {
            controller.onAnnotateNode = { [weak self] nodeID in self?.annotateNode(nodeID) }
        }
        controller.onOpenNode = { [weak self] nodeID, body in
            self?.openNodeInPanel(for: nodeID, body: body)
        }
        controller.onSaveNode = { [weak self] nodeID, body in
            self?.saveNode(for: nodeID, body: body)
        }
        controller.onGoToTopSwapCounterpart = { [weak self] nodeID in
            self?.goToTopSwapCounterpart(of: nodeID)
        }
        controller.onOpenCodeAt = { [weak self] image, address in
            self?.openCode(for: image, at: CodeLocation(address: CodeAddress(address)))
        }
        controller.onOutlineRange = { [weak self] range, name in
            self?.outline(range, named: name)
        }
        controller.onOpenRowsChanged = { [weak self] in self?.rememberOpenRows() }
        controller.onSearchWrapped = { [weak self] forward in
            self?.host.showNotice(symbol: SearchWrapSigns.sign(forward: forward), lines: [])
        }
        controller.onRevealMatch = { [weak self] range in self?.host.reveal(range, select: true) }
        controller.onOpenMatch = { [weak self] match in self?.openContentMatch(match) }
        controller.onSelectME = { [weak self] path in self?.selectME(path) }
        controller.onOpenME = { [weak self] path in self?.openME(path) }
        controller.onOpenMERegion = { [weak self] id in self?.openMERegion(id) }
        controller.onMERegionLoading = { [weak self] id, loading in
            self?.meRegionLoading(id, loading: loading)
        }
    }

    public var viewController: NSViewController { controller }

    public func start() {
        bind()
        refreshGuids()
        watchTheGuids()
        watchTheDatabase()
        watchCodeAnalysis()
    }

    /// A firmware database that has been replaced makes the names the presented
    /// sub-tree wears describe a world that is gone. The pane's own cache drops
    /// the analysis on that event; what is left here is this panel's work —
    /// reading the region again, against the new database, so that what is on
    /// screen stops being an answer from the old one.
    ///
    /// Only while the sub-tree is on screen. A panel that never opened the region
    /// has nothing to refresh, and the cache it would fill has already been
    /// dropped, so a later open reads fresh regardless.
    private func watchTheDatabase() {
        guard databaseWatch == nil else { return }
        let source = Self.dataSource
        databaseWatch = Task { [weak self] in
            for await _ in await source.databaseChanges() {
                guard let self else { return }
                guard !self.meRoots.isEmpty, let id = self.meRegionID else { continue }
                self.runMEAnalysis(id, ignoringCache: true) { [weak self] in
                    self?.controller.openMERegion(id)
                }
            }
        }
    }

    /// The local store is written by the Ghidra skill, outside this app. While
    /// the panel is up its folder is watched; a change reloads the index, and
    /// only a changed index resets what was already hashed.
    private func watchCodeAnalysis() {
        if codeStoreWatcher == nil, let root = UEFIToolModule.codeAnalysisRoot {
            codeStoreWatcher = CodeStoreWatcher(root: root) { [weak self] in
                MainActor.assumeIsolated { self?.codeStoreChanged() }
            }
        }
        if codeStoreRootObserver == nil {
            // The analyses moved — to a server's mirror, or back to this Mac.
            codeStoreRootObserver = NotificationCenter.default.addObserver(
                forName: CodeAnalysisPaths.rootDidChange, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.codeStoreWatcher?.stop()
                    self.codeStoreWatcher = nil
                    self.watchCodeAnalysis()
                    self.codeStoreChanged()
                }
            }
        }
        if codeAnalysisFallback == nil {
            codeAnalysisFallback = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.codeAnalysisFallbackInterval)
                    guard !Task.isCancelled, let self else { return }
                    self.codeStoreChanged()
                }
            }
        }
        if codeStoreActivationObserver == nil {
            codeStoreActivationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.codeStoreChanged() }
            }
        }
        if codeStoreWakeObserver == nil {
            codeStoreWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.codeStoreChanged() }
            }
        }
    }

    private func codeStoreChanged() {
        guard tree != nil else { return }
        if codeAnalysisRequest != nil {
            codeStoreChangedDuringScan = true
        } else {
            refreshCodeAnalysis()
        }
    }

    /// A scan finished, or gave way to a newer one. The newest scan clears the
    /// request, and runs again if the store changed while it ran.
    private func codeAnalysisRequestEnded(_ generation: Int) {
        guard codeAnalysisGeneration == generation else { return }
        codeAnalysisRequest = nil
        if codeStoreChangedDuringScan {
            codeStoreChangedDuringScan = false
            refreshCodeAnalysis()
        }
    }

    /// `guids.csv` is re-checked once a day, behind whatever is being read at
    /// the time, so the names a tree is drawn with can be superseded while it
    /// is on screen. When that happens the tree is drawn again — the same thing
    /// `refreshGuids` does when the first download lands, and for the same
    /// reason: a better name is worth showing the moment it exists.
    private func watchTheGuids() {        guard guidsWatch == nil else { return }
        let source = Self.guidsSource
        guidsWatch = Task { [weak self] in
            for await fresh in await source.guidsChanges() {
                guard let self else { return }
                self.guids = fresh
                self.show()
            }
        }
    }

    /// Any change is a reason to read again — but not to read the file again.
    /// The pane's tree has already been told which of its branches the edit
    /// made stale (`PaneUEFIState.invalidate`), so all this has to do is show
    /// what is left and let the reader re-open whatever they want back. The
    /// selection is kept by path, so it survives an edit that left its node
    /// where it was and is dropped when the node is gone.
    public func contentChanged(_ change: ToolContentChange) {
        // A tree of our own is over a frozen snapshot and cannot be told about
        // an edit; the shared one can, and was.
        ownTree = nil
        // An edit invalidates the pane's cached analysis when it lands inside
        // the ME region (`PaneUEFIState.invalidate`), and the sub-tree this
        // session presented from it goes with it either way.
        meRoots = []
        meFocus = nil
        meAnalysis = nil
        mePending = .nothing
        meMfsNames = .none
        meEfsNames = .none
        meConfigPaths = .none
        // Whatever the analysis was doing, its landing is not the current one
        // any more — the reading it was made from is gone. The row it put up is
        // the panel's, so it comes down here rather than waiting on a landing
        // that the generation guard below will drop.
        endMERegionLoading()
        endMEReadingStatus()
        meTask?.cancel()
        meTask = nil
        meFileTableTask?.cancel()
        meFileTableTask = nil
        meChecksumsTask?.cancel()
        meChecksumsTask = nil
        // A reload is another file, or this one replaced: the row picked in the
        // old tree names nothing in the new one — the same path is another
        // node — so the selection goes, as on a first open. An edit keeps it.
        if change == .reloaded {
            focus = nil
            meFocus = nil
        }
        // An edit leaves the dump as it is: the zones on screen stay until the
        // tree is read again, and a focus whose zone the dump was not showing
        // — a node shown in the tree without being published — is not
        // published by the reading. Published then, the node's zone would read
        // to the host as a focus just given, and the dump would select it and
        // scroll from the byte being typed to the node's start.
        isRereadingAfterEdit = change != .reloaded
        bind()
    }

    /// True from an edit until the tree is read again.
    private var isRereadingAfterEdit = false

    /// Whether the zones the dump shows are the focused node's: true once a
    /// show has published them, false while the focus is one a reveal moved
    /// to without publishing.
    private var dumpShowsFocus = false

    /// Whether a show of the reading after an edit publishes: only what the
    /// dump was already showing.
    private var republishes: Bool { !isRereadingAfterEdit || dumpShowsFocus }

    public func stop() {
        endMEReadingStatus()
        if let tree, let observation { tree.removeObserver(observation) }
        observation = nil
        guidsWatch?.cancel()
        guidsWatch = nil
        databaseWatch?.cancel()
        databaseWatch = nil
        rangesRequest?.cancel()
        rangesRequest = nil
        // The ME reads are this session's own, and a parked panel is not going to
        // show what they find. The row an analysis put up goes with them: the
        // pane is not rebuilt on a restore, so a latch left here would still be
        // holding the region shut the next time the tool is brought back.
        endMERegionLoading()
        meTask?.cancel()
        meTask = nil
        meFileTableTask?.cancel()
        meFileTableTask = nil
        meChecksumsTask?.cancel()
        meChecksumsTask = nil
        codeAnalysisRequest?.cancel()
        codeAnalysisRequest = nil
        codeStoreWatcher?.stop()
        codeStoreWatcher = nil
        if let observer = codeStoreRootObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        codeStoreRootObserver = nil
        codeAnalysisFallback?.cancel()
        codeAnalysisFallback = nil
        if let observer = codeStoreActivationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        codeStoreActivationObserver = nil
        if let observer = codeStoreWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        codeStoreWakeObserver = nil
        codeStoreChangedDuringScan = false
    }

    public var parkedState: (any ToolSessionState)? {
        UEFIParkedState(focus: focus, meFocus: meFocus)
    }

    public func restore(_ state: any ToolSessionState) {
        guard let state = state as? UEFIParkedState else { return }
        focus = state.focus
        meFocus = state.meFocus
    }

    /// The row in focus — a node of the tree, or a row of the ME sub-tree —
    /// for the window's navigation history.
    public var navigationMark: AnyHashable? {
        if let meFocus { return AnyHashable(UEFINavigationMark.me(meFocus)) }
        return focus.map { AnyHashable(UEFINavigationMark.node($0)) }
    }

    /// Back or Forward came to a place where `mark` was the row in focus: it
    /// is chosen again and its zones drawn, the way a click would.
    public func showNavigationMark(_ mark: AnyHashable) {
        guard let mark = mark.base as? UEFINavigationMark else { return }
        switch mark {
        case .node(let id):
            guard currentImage?.node(id) != nil else { return }
            focus = id
            meFocus = nil
        case .me(let path):
            guard MEATree.node(at: path, in: meRoots) != nil else { return }
            meFocus = path
            focus = nil
        }
        show(publish: true)
    }

    public func focusChoice() {
        controller.focusTree()
    }

    // MARK: - Reading

    /// The seam a UEFI-aware tool-module reaches through for the pane's one
    /// shared tree — the same protocol `MEATool` casts `host` for, defined in
    /// `UEFIImage` so neither side has to depend on the other or on the app.
    private var treeProvider: (any UEFITreeProviding)? { host as? any UEFITreeProviding }

    /// Points this session at the tree it should be reading, subscribes to it,
    /// and shows what it has.
    ///
    /// Nothing here parses. The shared tree is fetched — built, if this is the
    /// first thing to ask for it — and everything after that is on demand:
    /// the outline asks for a branch when a row is opened, the checksum pass
    /// reads a branch when one appears, and the mapping is worked out by
    /// walking to the last node rather than through the whole image. Opening
    /// this panel on a file another tool-module has already looked at costs
    /// one `show()`.
    private func bind() {
        // Re-subscribed unconditionally, even to the tree already in hand: a
        // session that was stopped and started again — parked and brought back
        // — dropped its subscription on the way out.
        if let tree, let observation { tree.removeObserver(observation) }
        observation = nil
        tree = currentTree()
        observation = tree?.addObserver { [weak self] change in
            self?.treeChanged(change)
        }

        generation += 1
        checkedIDs = []
        nodeRepairs = [:]
        checksumProblems = [:]
        // A new reading is a new tree; every module must be hashed again.
        codeAnalysisGeneration += 1
        codeAnalysisRequest?.cancel()
        codeAnalysisRequest = nil
        codeAnalysisIndex = .empty
        ecRuntimeStates = [:]
        codeAnalysisChecked = []
        codeAnalysisNodes = []
        codeAnalysisManifests = [:]
        // A new reading is a new sub-tree; the presented roots of the last one
        // mean nothing here, and neither do the names and digests the last
        // one's rows were filled with. The ME focus is kept — it may be a
        // parked selection this bind is restoring.
        meRoots = []
        meAnalysis = nil
        mePending = .nothing
        meMfsNames = .none
        meEfsNames = .none
        meConfigPaths = .none
        askedForFileNames = false
        meFileTableTask?.cancel()
        meFileTableTask = nil
        meChecksumsTask?.cancel()
        meChecksumsTask = nil
        // The last file's stores are not this one's.
        controller.showDMIStores(tree?.dmiStores ?? [])

        guard let tree else {
            controller.endBusy()
            controller.say(L("Could not read the file."), asProblem: true)
            show(publish: true)
            return
        }

        // Only the top level of a chip dump with no descriptor costs a wait —
        // it is a signature scan of the whole file, and until it lands there
        // is nothing to draw. An Intel image is there before the bar is drawn.
        if !tree.isReady, !noticeAnswersTheUser {
            controller.say(L("Reading UEFI…"))
            controller.showBusy()
        }
        show(publish: republishes, rowsChanged: true)

        tree.whenReady { [weak self] in
            guard let self, self.tree === tree else { return }
            self.controller.endBusy()
            if self.noticeAnswersTheUser {
                self.noticeAnswersTheUser = false
            } else {
                self.controller.say("")
            }
            // What the reader had open on this file, put back before anything
            // is announced — coming back to a panel and finding the tree shut
            // is coming back to a panel that forgot.
            let remembered = self.treeProvider?.openUEFIRows() ?? []
            if remembered.isEmpty, self.treeProvider?.takeOpensTopLevelUEFIRows() == true {
                // A part opened out of another tree: its first level is what
                // the reader opened it to see.
                self.controller.openTopLevelRows()
            } else {
                self.controller.restoreOpenRows(remembered)
            }
            // A parked ME focus is the sub-tree's half of the selection: run
            // the analysis (reusing the pane's cache) and open the region onto
            // it, so the row the reader was looking at is back on screen.
            if self.meFocus != nil, let regionID = self.meRegionID {
                self.openMERegion(regionID)
            }
            self.requestProtectedRanges(after: 0)
            self.requestDMIStores()
            // `onDisplay` means "the panel is showing this file": the top
            // level, and its own checksums read. A branch opened later brings
            // its own pass, announced through `onChecksums`.
            self.verifyNewChecksums {
                self.show(publish: self.republishes, rowsChanged: true)
                self.isRereadingAfterEdit = false
                self.isAwaitingFirstShow = false
                if let pending = self.pendingShow {
                    self.pendingShow = nil
                    pending()
                }
                self.onDisplay?(self.currentImage)
            }
            self.refreshCodeAnalysis()
        }
    }

    /// The tree to read: the pane's shared one, or — under a host that offers
    /// none, which in practice means a test double — one of our own over a
    /// frozen snapshot, kept until the content changes.
    private func currentTree() -> LazyUEFITree? {
        if let shared = treeProvider?.uefiTree() { return shared }
        if let ownTree { return ownTree }
        guard let snapshot = try? host.snapshot() else { return nil }
        let tree = LazyUEFITree(ToolContentByteSource(reader: snapshot))
        ownTree = tree
        return tree
    }

    /// The tree grew, or was cut back. Either way the rows on screen are out
    /// of date, and a branch that has just appeared has checksums nobody has
    /// read yet.
    private func treeChanged(_ change: LazyUEFITree.Change) {
        switch change {
        case .built, .invalidated:
            if case .invalidated = change {
                generation += 1
                checkedIDs = []
                nodeRepairs = [:]
                checksumProblems = [:]
                askedForAddresses = false
                // Every module's bytes may have moved or changed.
                codeAnalysisGeneration += 1
                codeAnalysisRequest?.cancel()
                codeAnalysisRequest = nil
                codeAnalysisIndex = .empty
                codeAnalysisChecked = []
                codeAnalysisNodes = []
                codeAnalysisManifests = [:]
                // Not on every keystroke: a reading opens every volume's files.
                requestProtectedRanges(after: 0.5)
                // The stores went with the edit; the button waits for them.
                controller.showDMIStores([])
                requestDMIStores()
            }
            verifyNewChecksums()
            // An edit republishes only zones the dump was showing: a focus a
            // reveal moved to without publishing stays unpublished, or the
            // dump would select the node and scroll to its start under the
            // byte being typed.
            if case .invalidated = change {
                show(publish: dumpShowsFocus, rowsChanged: true)
            } else {
                show(publish: true, rowsChanged: true)
            }
            refreshCodeAnalysis()
        case .dmiStoresRead:
            controller.showDMIStores(tree?.dmiStores ?? [])
            // Lenovo's store names its entries by key; which drivers read
            // each is a search of every driver, decompressed — behind the
            // store, which is worth reading before that is done.
            if tree?.dmiStores?.contains(where: { $0.kind == .lenovoDMIStore }) == true {
                tree?.resolveLenovoDMIReaders()
            }
        case .lenovoDMIReadersRead:
            show(rowsChanged: false)
        case .expanded:
            // A branch appearing does not move the rows on screen: the panel
            // opens the row it was asked to open, itself, when the branch is
            // there. What changes here is what the rows *say* — including the
            // code badge a newly materialized image may wear.
            verifyNewChecksums()
            show(rowsChanged: false)
            // A refresh opening the branches its analyses name is already
            // going to scan what those expansions added; refreshing from here
            // would cancel it.
            if codeSourceMaterializationDepth == 0 { refreshCodeAnalysis() }
        case .addressesResolved, .protectedRangesRead, .dvarSettingsRead:
            verifyNewChecksums()
            show(rowsChanged: false)
        }
    }

    /// The protected ranges the rows are marked with
    /// (`BOOT_GUARD_PROTECTED_RANGES.md` §9.3), and what Dell's Setup forms
    /// call the DVAR variables — both read by the tree off the main actor.
    /// When each lands the tree says so, and the rows are drawn again.
    private func requestProtectedRanges(after delay: TimeInterval) {
        rangesRequest?.cancel()
        guard let tree else { return }
        rangesRequest = Task { [weak self, weak tree] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self, let tree, self.tree === tree else { return }
            tree.resolveProtectedRanges {}
            tree.resolveDvarSettings()
        }
    }

    /// Where the image keeps the board's identity, found by the tree off the
    /// main actor; the DMI button appears when it lands.
    private func requestDMIStores() {
        tree?.resolveDMIStores()
    }

    /// What the reader has open, written through to where the tree lives. It
    /// is about the file, not about this session: the panel is built again on
    /// every activation, and the branches are still read.
    private func rememberOpenRows() {
        treeProvider?.setOpenUEFIRows(controller.openRows)
    }

    /// The image as the tree has it right now — the top level plus whatever
    /// has been opened, with the mapping if it has been resolved.
    private var currentImage: UEFIImage? {
        guard let tree, tree.isReady else { return nil }
        return tree.image()
    }

    /// The catalogue download: in the background, so it never blocks a reading
    /// or the UI. On success it improves the names for the rest of the session
    /// and re-shows the tree with them; on failure the baseline the build ships
    /// stays, and the tree keeps the names it already shows. A download failure
    /// is not a problem worth saying in red — the names are still there, just
    /// older.
    private func refreshGuids() {
        guidsGeneration += 1
        let generation = guidsGeneration
        Task { [weak self] in
            do {
                let fresh = try await Self.guidsSource.guids()
                guard let self, self.guidsGeneration == generation else { return }
                self.guids = fresh
                self.show()
            } catch {
                // The baseline stays. Nothing to say: the tree is not wrong, it
                // is just not as up to date as it could be.
            }
        }
    }

    /// Reads the checksums of every node that has appeared since the last
    /// time, and of no others.
    ///
    /// A checksum pass reads whole file bodies, so it never runs on show or in
    /// a table callback — and, with a tree that grows a branch at a time, it
    /// never runs over the whole image either: each branch is read once, when
    /// it appears, and a reader who never opens a volume never pays for its
    /// files.
    private func verifyNewChecksums(then completion: (() -> Void)? = nil) {
        // A completion waits for every pass that is running, not only for the
        // one this call starts: the tree announces a new branch to its
        // observers before it answers whoever asked for it, so the pass over
        // that branch is already in flight by the time the asker gets here and
        // finds nothing left to read.
        if let completion { checksumWaiters.append(completion) }
        defer { if checksumPassesInFlight == 0 { drainChecksumWaiters() } }

        guard let tree, tree.isReady else { return }
        let image = tree.image()
        let candidates = image.allNodes.filter(UEFIChecksumCheck.carriesChecksum)
        let fresh = Set(candidates.map(\.id)).subtracting(checkedIDs)
        guard !fresh.isEmpty else { return }
        checkedIDs.formUnion(fresh)

        let readers = tree.spaceReaders
        let generation = self.generation
        checksumPassesInFlight += 1
        Task { [weak self] in
            let pass = await UEFIToolSession.checksums(in: image, only: fresh, readers: readers)
            guard let self else { return }
            self.checksumPassesInFlight -= 1
            defer { if self.checksumPassesInFlight == 0 { self.drainChecksumWaiters() } }
            guard self.generation == generation else { return }
            self.nodeRepairs.merge(pass.nodeRepairs) { _, new in new }
            self.checksumProblems.merge(pass.badChecksums) { _, new in new }
            self.show()
            self.onChecksums?()
        }
    }

    private func drainChecksumWaiters() {
        let waiting = checksumWaiters
        checksumWaiters.removeAll()
        for waiter in waiting { waiter() }
    }

    // MARK: - Code analyses

    /// Finds the image nodes whose bytes have a usable analysis. The store is
    /// read off the main actor, and only bodies whose length an analysis was
    /// made from are read and hashed.
    ///
    /// Called when the tree is ready, when a branch is materialized, and after
    /// an edit. A branch added while a scan is in flight starts a new scan; the
    /// older result is dropped by `codeAnalysisGeneration`.
    private func refreshCodeAnalysis() {
        codeAnalysisRequest?.cancel()
        codeAnalysisRequest = nil
        guard let tree, tree.isReady, let root = UEFIToolModule.codeAnalysisRoot else {
            clearCodeAnalysis()
            return
        }

        codeAnalysisGeneration += 1
        let generation = codeAnalysisGeneration
        let readers = tree.spaceReaders
        let treeGeneration = tree.generation
        let document = host.fileName
        let previousIndex = codeAnalysisIndex
        let checked = codeAnalysisChecked

        codeAnalysisRequest = Task { [weak self] in
            defer { self?.codeAnalysisRequestEnded(generation) }
            let index = await Task.detached(priority: .utility) {
                CodeAnalysisIndex.load(from: root)
            }.value
            guard !Task.isCancelled, let self,
                  self.codeAnalysisGeneration == generation,
                  self.tree === tree
            else { return }

            // An analysis names the node it was made from. Open just those
            // branches before the scan: a PEI image inside a compressed Boot
            // FV is not in `allNodes` until its containers are materialized,
            // and the badge must not wait for the reader to expand them. The
            // body's SHA-256 below still decides whether the analysis applies;
            // the path is only where to look.
            let sourceNodes = UEFICodeScan.sourceNodeIDs(in: index, document: document)
            if !sourceNodes.isEmpty {
                self.codeSourceMaterializationDepth += 1
                defer { self.codeSourceMaterializationDepth -= 1 }
                for id in sourceNodes where tree.node(id) == nil {
                    await self.materialize(id, in: tree)
                    guard !Task.isCancelled,
                          self.codeAnalysisGeneration == generation,
                          self.tree === tree, tree.generation == treeGeneration
                    else { return }
                }
            }

            let image = tree.image()
            let changed = index != previousIndex
            let alreadyChecked: Set<NodeID> = changed ? [] : checked
            self.codeAnalysisIndex = index
            self.codeAnalysisChecked = alreadyChecked
            // A review read before the scan found it, or an older one.
            self.ecRuntimeStates = [:]

            let candidates = image.allNodes.filter {
                UEFICodeCandidates.isCandidate($0) && !alreadyChecked.contains($0.id)
            }
            guard !candidates.isEmpty else {
                if changed {
                    self.codeAnalysisNodes = []
                    self.codeAnalysisManifests = [:]
                    self.show(rowsChanged: false)
                }
                return
            }

            let only = Set(candidates.map(\.id))
            let bytesOf: @Sendable (UEFINode) -> Data? = { node in
                guard let reader = readers.reader(for: node.space),
                      let bytes = reader.bytes(node.body)
                else { return nil }
                return Data(bytes)
            }
            let found = await Task.detached(priority: .utility) {
                UEFICodeScan.scan(in: image, index: index, only: only, bytesOf: bytesOf)
            }.value
            guard !Task.isCancelled,
                  self.codeAnalysisGeneration == generation,
                  self.tree === tree, tree.generation == treeGeneration
            else { return }

            self.codeAnalysisChecked.formUnion(only)
            if changed {
                self.codeAnalysisManifests = found
                self.codeAnalysisNodes = Set(found.keys)
            } else {
                self.codeAnalysisManifests.merge(found) { _, new in new }
                self.codeAnalysisNodes.formUnion(found.keys)
            }
            self.show(rowsChanged: false)
        }
    }

    /// Waits for the containers on the way to `id` to be materialized. The
    /// `LazyUEFITree` callback is the completion; an edit that abandons the
    /// expansion calls it with no node, so the continuation always resumes.
    private func materialize(_ id: NodeID, in tree: LazyUEFITree) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            tree.materialize(id) { _ in continuation.resume() }
        }
    }

    /// No store, or no tree: the rows wear no code badge. Calling this when
    /// there is nothing to clear keeps a bind from causing a second show.
    private func clearCodeAnalysis() {
        guard !codeAnalysisNodes.isEmpty || !codeAnalysisChecked.isEmpty
                || !codeAnalysisIndex.isEmpty else { return }
        codeAnalysisGeneration += 1
        codeAnalysisIndex = .empty
        codeAnalysisChecked = []
        codeAnalysisNodes = []
        codeAnalysisManifests = [:]
        show(rowsChanged: false)
    }

    /// Off the main actor: the pass reads every file body it covers.
    private nonisolated static func checksums(
        in image: UEFIImage,
        only ids: Set<NodeID>,
        readers: SpaceReaders
    ) async -> ChecksumPass {
        await Task.detached(priority: .utility) {
            let nodeRepairs = UEFIChecksumCheck.repairs(in: image, only: ids, readers: readers)
            return ChecksumPass(
                nodeRepairs: nodeRepairs,
                badChecksums: UEFIChecksumCheck.fields(of: nodeRepairs, in: image)
            )
        }.value
    }

    /// Everything the panel shows, in one call: the tree, the detail for the
    /// node in focus, and — unless told not to — the one zone that node
    /// publishes. A reveal answers with the tree and nothing else: the dump is
    /// where the user is standing, so it shows without publishing, because a
    /// newly published focus would make the host scroll the dump to the node's
    /// start and away from the caret that asked.
    ///
    /// `rowsChanged` says whether the *set* of rows can have moved, which is
    /// what decides between rebuilding the table and re-rendering what is
    /// already in it (`UEFIToolViewController.show`).
    ///
    /// Publishing is off by default, and deliberately: most shows are redraws
    /// — a branch arriving, a checksum pass landing, the GUID catalogue —
    /// and republishing on one of those would move the dump under a reader who
    /// did nothing. Only a show that follows a change of focus, or a fresh
    /// reading of the file, says what the dump should be drawing.
    /// `selectionOnly`: only the focus moved, and the tree is as the panel
    /// already shows it — the detail and the dump follow, the tree is not
    /// presented again (`UEFIToolViewController.showSelection`).
    private func show(publish: Bool = false, rowsChanged: Bool = false, selectionOnly: Bool = false) {
        guard let tree, tree.isReady else {
            controller.show(
                image: nil, tree: tree, focus: nil, detail: .empty, catalogue: guids,
                badChecksums: checksumProblems, codeAnalysis: codeReadiness, codeOrigins: codeOrigins,
                codeDescribed: codeDescribed,
                canWrite: !host.isReadOnly,
                isBuilding: tree != nil, rowsChanged: true,
                meRoots: meRoots, meFocus: meFocus
            )
            if publish, !isRereadingAfterEdit { host.publish(.empty) }
            return
        }
        // The mapping is asked for the first time a node is in focus, and not
        // before: it is the detail's Address row that wants it, and working it
        // out means opening the containers on the way to the Volume Top File.
        // A panel nobody has clicked in has no address to show and pays for
        // none. When it lands the tree says so, and this runs again.
        if focus != nil, !askedForAddresses, !tree.addressesResolved {
            askedForAddresses = true
            tree.resolveAddresses {}
        }
        let image = tree.image()
        let readers = tree.spaceReaders
        let node = focus.flatMap { image.node($0) }
        // The ME focus is the sub-tree's half of the selection, kept apart
        // from the UEFI focus, so at most one is in play. An ME row's detail
        // is the node's own curated fields; a UEFI node's is its header read
        // back through the node's own space.
        let meNode = meFocus.flatMap { MEATree.node(at: $0, in: meRoots) }
        var detail: UEFINodeDetail
        if let meNode {
            // An ME row's detail is its own curated fields. They render through
            // the UEFI detail's label/value rows; a field whose tone is a failed
            // check is the one worth the red the UEFI detail reserves for a bad
            // checksum. The full tone rendering (the green done-mark, the brown
            // caution) is the ME Analyzer's — this is the sub-tree's view of it.
            detail = UEFINodeDetail(
                title: meDetailTitle(of: meNode),
                fields: meNode.fields.map {
                    UEFIDetailField($0.label, $0.value, tone: $0.tone)
                },
                tables: []
            )
        } else {
            detail = node.map {
                // From the node's own space. A section on the way in that no
                // longer decodes leaves nothing to read, and the header fields
                // go with it rather than being read off the file at buffer
                // offsets.
                UEFIDetail.build(
                    for: $0, image: image,
                    reader: readers.reader(for: $0.space) ?? ImageReader([UInt8]()),
                    repairs: nodeRepairs[$0.id] ?? [],
                    catalogue: guids,
                    lenovoDMIReaders: tree.lenovoDMIReaders, in: Localization.appLanguage
                )
            } ?? .empty
        }
        if meNode == nil, let node {
            detail.tables += ecRuntimeTables(for: node)
        }
        // An ME row carries its own term (the curator named it); a UEFI
        // node's comes from its kind. Whichever of the two is in focus.
        let helpTerm = meNode?.helpTerm ?? node.flatMap {
            UEFIHelpTerms.term(for: $0, in: image, reader: readers.reader(for: $0.space))
        }
        if !selectionOnly || !controller.showSelection(
            of: tree, focus: focus, detail: detail, helpTerm: helpTerm, meFocus: meFocus
        ) {
            controller.show(
                image: image, tree: tree, focus: focus, detail: detail,
                helpTerm: helpTerm,
                catalogue: guids,
                badChecksums: checksumProblems, codeAnalysis: codeReadiness, codeOrigins: codeOrigins,
                codeDescribed: codeDescribed,
                canWrite: !host.isReadOnly, isBuilding: false,
                rowsChanged: rowsChanged,
                meRoots: meRoots, meFocus: meFocus
            )
        }
        if publish {
            // An ME focus zones the node's own byte range, the way the ME
            // Analyzer does; a UEFI focus zones the node as before. The two are
            // kept apart, so at most one is published.
            host.publish(meNode.map(MEAZones.build)
                         ?? UEFIPresenter.zones(for: node, in: image, language: Localization.appLanguage))
            dumpShowsFocus = true
        }
    }

    // MARK: - What the panel asks for

    /// The user picked a node in the tree. Publishing again is what moves the
    /// outline in the dump, and the host brings a newly focused zone on screen
    /// by itself.
    private func select(_ nodeID: NodeID?) {
        focus = nodeID
        // A UEFI node and an ME row are two halves of one selection: picking a
        // node in the UEFI tree drops whatever ME row was in focus, and
        // `selectME` does the reverse.
        meFocus = nil
        followSelection()
    }

    /// Everything the reader's selection drives — the detail, the dump's
    /// zones, the minimap's gutter, the dump's scroll — runs after the table
    /// has moved, never inside its move.
    ///
    /// The table's own work is the selection and the scroll that keeps it in
    /// view; done inside the selection's notification, the rest held them
    /// back, and a held arrow key ran ahead of what was on screen. So a
    /// selection is handed on at once and followed once the table's frame is
    /// on screen — on every step of a held key, as fast as the follow-up
    /// keeps up.
    /// Selections that arrive while one is still waiting replace it: the
    /// follow-up draws the row the table is on when it runs, never a row the
    /// table has already left.
    private func followSelection(then done: (@MainActor () -> Void)? = nil) {
        followWork = { [weak self] in
            self?.show(publish: true, selectionOnly: true)
            done?()
        }
        // A selection the panel made — a search match, a reveal — is followed
        // at once: it reports itself in the middle of its own work, and what
        // comes after it there counts on the detail and the dump being in
        // step.
        guard controller.isReportingReadersSelection else {
            runFollowWork()
            return
        }
        guard !isFollowPending else { return }
        isFollowPending = true
        // A timer, not the main queue. The run loop serves the main queue
        // before it commits the frame, so a follow-up queued there landed in
        // the table's own frame: the table's move reached the screen only
        // together with the dump redrawn for the new zone, and the scroll
        // trailed the selection. A timer fires after that commit — the table
        // is on screen first, and the dump follows in the next frame.
        let timer = Timer(timeInterval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.runFollowWork() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func runFollowWork() {
        isFollowPending = false
        let work = followWork
        followWork = nil
        work?()
    }

    /// Runs what the last selection drives now rather than on its turn — a
    /// test reading the detail or the dump right after selecting a row.
    func followSelectionNowForTesting() {
        runFollowWork()
    }

    /// A row of the detail named bytes that are not one node: they are
    /// outlined in the dump beside the focused node's own zones, and the host
    /// brings the newly focused zone on screen. The tree and the detail stay
    /// where they are; the next selection publishes over it.
    private func outline(_ range: Range<UInt64>, named name: String) {
        let node = focus.flatMap { currentImage?.node($0) }
        host.publish(UEFIPresenter.zones(
            outlining: range, named: name,
            over: UEFIPresenter.zones(for: node, in: currentImage, language: Localization.appLanguage)
        ))
    }

    /// The user picked a row of the ME sub-tree, or cleared it. The ME focus
    /// and the UEFI focus are kept apart, so picking an ME row drops the UEFI
    /// focus. A row that stands for bytes reveals them the way a UEFI node's
    /// does; a row that is only a summary of its children has nothing to
    /// reveal and says nothing in the dump.
    private func selectME(_ path: [Int]?) {
        meFocus = path
        focus = nil
        followSelection { [weak self] in self?.loadChecksumsIfShown(path) }
    }

    /// A double-click on an ME row opens it in a fragment panel, as the ME
    /// Analyzer does (`MEAParts`): a copy of its bytes, or an MFS or EFS file
    /// gathered from its chunks. The ME region is the file's own bytes, so
    /// it opens as an image like any other part of the file.
    ///
    /// Public because a double-click cannot be simulated.
    // help: panel.uefi.open-me
    public func openME(_ path: [Int]) {
        guard let node = MEATree.node(at: path, in: meRoots), let part = MEAParts.open(node) else { return }
        openPart(named: part.name, linkedTo: part.source, layout: .image, codec: part.codec)
    }

    /// The ME half of `showUEFIFocus`: a row the panel picked rather than the
    /// reader, so the table has not moved to it yet. `selectME` follows a
    /// reader who already put the selection there and only draws the detail;
    /// a reveal or a zone click through it left the table on whatever row it
    /// was on.
    private func showMEFocus(_ path: [Int]) {
        meFocus = path
        focus = nil
        show(publish: true)
        loadChecksumsIfShown(path)
    }

    /// Looking at the checksums row is what asks for the checksums: the engine
    /// leaves them out of a parse because they are three passes over the whole
    /// region, and until now nothing was going to read them.
    private func loadChecksumsIfShown(_ path: [Int]?) {
        guard let path, path == MEACurator.checksumsPath(in: meRoots) else { return }
        loadChecksums()
    }

    // MARK: - The ME sub-tree

    /// The id of the ME region node in the tree, when there is one — the graft
    /// point the ME sub-tree opens under. Nil for a file with no ME region.
    ///
    /// A walk that stops at the first match rather than `image.allNodes`, which
    /// builds a fresh array for every node it has — and, because `flattened`
    /// rebuilds each subtree on the way out, copies a node once per level above
    /// it. The ME region is a sibling of the descriptor near the top of the
    /// tree, so this looks at a handful of nodes where that walked the image.
    private var meRegionID: NodeID? {
        guard let image = currentImage else { return nil }
        func find(in nodes: [UEFINode]) -> NodeID? {
            for node in nodes where node.kind == .region
                && node.subtype == UInt8(FlashRegionType.me.rawValue) {
                return node.id
            }
            for node in nodes {
                if let found = find(in: node.children) { return found }
            }
            return nil
        }
        return find(in: image.roots)
    }

    /// The pane's own whole-region cache of the last `FirmwareAnalysis`, reached
    /// through the host: the same seam `MEATool` casts for, so the UEFI
    /// Structure and the ME Analyzer share one analysis rather than each
    /// re-reading the region. Nil under a host that offers none (a test double).
    private var analysisProvider: (any MEAAnalysisProviding)? { host as? any MEAAnalysisProviding }

    /// The ME region node was opened: run the ME analysis (reusing the pane's
    /// cache) and, once the sub-tree is presented, open the region row onto it,
    /// settling on `settlingOn` when it resolves. The node is not expandable in
    /// the UEFI tree, so this is the only thing that opens it.
    private func openMERegion(_ id: NodeID, settlingOn path: [Int]? = nil) {
        runMEAnalysis(id) { [weak self] in
            self?.controller.openMERegion(id, settlingOn: path)
        }
    }

    /// A reveal that stopped at the ME region: the rows that could place the
    /// caret are not presented yet, so the region is opened for it — the panel's
    /// own open, its "Loading…" row and all, because that is what opening a
    /// region is — and the reveal lands on the row that owns the byte once the
    /// sub-tree is there.
    private func openMERegionForReveal(_ id: NodeID, at offset: UInt64) {
        runMEAnalysis(id) { [weak self] in
            guard let self else { return }
            self.controller.scrollToFocusOnNextShow()
            self.controller.openMERegion(id, settlingOn: self.mePath(covering: offset))
        } onFailure: { [weak self] in
            // The sub-tree is not coming, so the region node is the nearest
            // thing above the caret the panel can still show. It covers the
            // caret — that is how the reveal got here — so landing on it is the
            // same answer one level up. Why it failed has already been said.
            self?.controller.scrollToFocusOnNextShow()
            self?.showUEFIFocus(id)
        }
    }

    /// Read the ME region and run the engine's analysis over it, reusing the
    /// pane's cached analysis when the ME Analyzer has already fetched it, and
    /// present the sub-tree when it lands. The reading runs off the main actor
    /// behind an indeterminate bar, because `MEFirmwareAnalyzer.analyze`
    /// reports no fractions of its own.
    ///
    /// `id` is the region node the panel opened: while a fresh analysis runs,
    /// the panel shows a "Loading…" row for it, the way a slow UEFI branch
    /// does, and the start and finish are signalled through
    /// `controller.onMERegionLoading`. A cached analysis is instant, so it is
    /// presented and opened with no placeholder in between.
    ///
    /// `ignoringCache` is for the one caller that knows the cache is wrong: a
    /// firmware database that has just been replaced makes every analysis made
    /// against the old one a description of a world that is gone, and the rows
    /// have to be named from the new one. The pane's own holder drops that
    /// analysis on the same event — this is not a consequence of that, it is
    /// this panel not depending on which of the two arrives first.
    ///
    /// `onFailure` is for a caller with something to fall back on: the sub-tree
    /// is not coming, and the region node is where it can still land. A landing
    /// that a re-read or a later open superseded does not call it — that is not
    /// a failure, and the newer analysis owns the outcome.
    private func runMEAnalysis(
        _ id: NodeID,
        ignoringCache: Bool = false,
        then completion: @escaping @MainActor () -> Void,
        onFailure failed: (@MainActor () -> Void)? = nil
    ) {
        let meRegion = treeProvider?.uefiTree()?.region(.me)
        let provider = analysisProvider
        // A cached analysis is instant: the pane's holder only drops it when an
        // edit lands inside the region, so a re-open is a re-present, not a
        // second full analysis of data nothing changed — and it is asked for
        // before the file is touched at all, since what another panel read is
        // the whole point of the cache. The "Loading…" clock the panel started
        // on the open is stopped here, or its placeholder task would fire a
        // moment later and put a row up for an analysis that is already in hand.
        if !ignoringCache, let cached = provider?.cachedMEAnalysis() {
            presentME(cached, pending: .nothing)
            controller.onMERegionLoading?(id, false)
            completion()
            return
        }
        guard let snapshot = try? host.snapshot() else {
            controller.say(L("Could not read the file."), asProblem: true)
            // The panel holds the region's row shut on the open that brought us
            // here, and has its "Loading…" clock on it besides. Nothing is going
            // to land, so the open is over and the row is released.
            controller.onMERegionLoading?(id, false)
            failed?()
            return
        }
        meTask?.cancel()
        meRun += 1
        let run = meRun
        let generation = self.generation
        let analyzer = self.analyzer
        // The line says which databases are still downloading, then that the
        // region is read.
        endMEReadingStatus()
        meReadingStatus = MEAReadingStatus { [weak self] in self?.controller.say($0) }
        controller.showBusy()
        // The analysis is about to run: the region's row earns a "Loading…" row
        // if it is slow enough, the way a UEFI branch does.
        controller.onMERegionLoading?(id, true)
        meLoadingID = id
        let source = Self.dataSource
        meTask = Task { [weak self] in
            // Read the way every panel reads the region (`MEReads.read`): a
            // first reading opens the row at once, its database-dependent rows
            // saying "Loading…", and the full one replaces it — through the
            // pane's cache, so the ME Analyzer re-parsing on a switch to it in
            // the same moment reads the region once with this. A caller that
            // knows the cache is wrong reads past it: it would hand back the
            // very analysis this re-reading exists to replace.
            var opened = false
            let result = await MEReads.read(
                snapshot, meRegion: meRegion, analyzer: analyzer, source: source,
                provider: ignoringCache ? nil : provider
            ) { [weak self] analysis, pending in
                guard let self, self.generation == generation, self.meRun == run else { return }
                // The row opens onto what is known; the bar and the line stay,
                // since the reading goes on.
                self.endMERegionLoading()
                self.presentME(analysis, pending: pending)
                opened = true
                completion()
            }
            guard let self else { return }
            // Two ways a landing is not the current one, and neither may touch
            // the panel. A re-read has replaced the file this analysis was made
            // from, and the row went with it (`contentChanged`). A later open
            // has superseded it, and that analysis owns the row now — ending it
            // from here would take down a "Loading…" that is still true.
            guard self.generation == generation, self.meRun == run else { return }
            self.meTask = nil
            self.endMERegionLoading()
            self.endMEReadingStatus()
            self.controller.endBusy()
            switch result {
            case .success(let analysis):
                self.controller.say("")
                provider?.setCachedMEAnalysis(analysis, meRegion: meRegion)
                self.presentME(analysis, pending: .nothing)
                // Opened already on the first reading: this only says more.
                if !opened { completion() }
            case .failure(let error):
                self.controller.say(MEReads.describe(error), asProblem: true)
                if !opened { failed?() }
            }
        }
    }

    /// A successful analysis lands here: present the curated sub-tree and show
    /// it, keeping whatever ME selection still resolves after the re-parse.
    ///
    /// `pending` is what it was read without (`MEAPending`): a first reading
    /// is presented with it, the reading that follows with `.none`, and every
    /// other re-presentation — names landing, digests — keeps what it was.
    private func presentME(_ analysis: FirmwareAnalysis, pending: MEAPending? = nil) {
        if let pending { mePending = pending }
        meAnalysis = analysis
        // What the sub-tree held before this presentation, by path. A
        // re-presentation that follows a fetch changes what the rows *say* —
        // a file gains its name, a digest appears — and the outline only has to
        // redraw their cells for that. One that changes which rows there are
        // needs the outline to ask for the children again, or a row that left
        // the tree stays on screen: the Checksums group goes when the digests
        // come back with nothing in them, and it used to keep its row anyway.
        let rowsBefore = Self.meRowPaths(meRoots)
        meRoots = MEACurator.present(analysis, mfsNames: meMfsNames, efsNames: meEfsNames,
                                     configPaths: meConfigPaths, pending: mePending, in: Localization.appLanguage)
        if let path = meFocus, MEATree.node(at: path, in: meRoots) == nil {
            meFocus = nil
        }
        show(publish: meFocus != nil, rowsChanged: rowsBefore != Self.meRowPaths(meRoots))
        // The sub-tree is on screen; the file names it still lacks are fetched
        // behind it, the way the ME Analyzer fetches them, and re-present the
        // rows with their names when they land.
        loadFileNames()
    }

    /// Takes the region's "Loading…" row down, if one is up. Only a landing that
    /// still owns the row reaches here (`meRun`), or `contentChanged`, where the
    /// reading the row stood for is gone. The row is the panel's, so the panel
    /// is what is told — and telling it twice is what the id being cleared first
    /// rules out.
    /// The ME reading is over, or another has taken its place: the status line
    /// is no longer its to keep.
    private func endMEReadingStatus() {
        meReadingStatus?.stop()
        meReadingStatus = nil
    }

    private func endMERegionLoading() {
        guard let id = meLoadingID else { return }
        meLoadingID = nil
        controller.onMERegionLoading?(id, false)
    }

    /// The region's analysis started or finished: forward it to the panel,
    /// which shows a "Loading…" row for the region while a fresh analysis runs
    /// and opens the row onto the sub-tree when it lands.
    private func meRegionLoading(_ id: NodeID, loading: Bool) {
        if loading {
            controller.meRegionOpening(id)
        } else {
            controller.meRegionLoading(id)
        }
    }

    /// Names the files of an FTBL-mode MFS volume, of the EFS volume beside it,
    /// and of the ID-keyed Configuration records either carries — the same
    /// reading the ME Analyzer makes after an analysis, and for the same reason:
    /// it costs a fetch, and most dumps never need it. The sub-tree is
    /// re-presented with the names when they land, so a row that read `File 63`
    /// gains its name in place. Silent on failure: offline, rate-limited, or a
    /// table that does not describe this volume all leave the rows reading their
    /// numbers, which is what the flash says about them.
    private func loadFileNames() {
        guard let analysis = meAnalysis, meFileTableTask == nil,
              !askedForFileNames else { return }
        let volume = analysis.mfsVolume
        let wantsMFS = volume?.usesFTBL == true && volume?.files.isEmpty == false
            && meMfsNames.resolution == nil
        let wantsEFS = analysis.efsVolume != nil && meEfsNames.resolution == nil
        // Every ID-keyed Configuration record in the analysis, wherever it came
        // from: the FITC partition's payload and a newer volume's own 6/7
        // streams are keyed into the same table.
        let configIDs = (analysis.oemConfiguration?.recordsByID ?? []).map(\.fileID)
            + (volume?.configurationsByID ?? []).flatMap { $0.records.map(\.fileID) }
        let wantsConfig = !configIDs.isEmpty && meConfigPaths.resolution == nil
        guard wantsMFS || wantsEFS || wantsConfig else { return }
        // Asked, whatever comes back: this is the one attempt for this reading.
        askedForFileNames = true
        let generation = self.generation
        meFileTableTask = Task { [weak self] in
            let names = await MEReads.fileNames(
                mfs: wantsMFS ? volume : nil,
                efs: wantsEFS ? analysis.efsVolume : nil,
                configIDs: wantsConfig ? configIDs : [],
                platform: volume?.ftblPlatform ?? -1,
                dictionary: volume?.ftblDictionary ?? -1)
            guard let self, self.generation == generation else { return }
            self.meFileTableTask = nil
            guard let names, let analysis = self.meAnalysis else { return }
            self.meMfsNames = names.mfs ?? self.meMfsNames
            self.meEfsNames = names.efs ?? self.meEfsNames
            self.meConfigPaths = names.config ?? self.meConfigPaths
            self.presentME(analysis)
        }
    }

    /// Compute the region's digests off the main actor and put them into the
    /// analysis the sub-tree was built from. The Checksums group is the one
    /// whose values `analyze` leaves out — three passes over the whole region
    /// for three rows — so looking at it is what asks for them, the way the ME
    /// Analyzer asks. The bytes are read again rather than kept alive between
    /// parses: this path runs once per file, if at all.
    private func loadChecksums() {
        guard let analysis = meAnalysis, analysis.checksums == nil,
              meChecksumsTask == nil, let snapshot = try? host.snapshot() else { return }
        let meRegion = treeProvider?.uefiTree()?.region(.me)
        let analysisProvider = self.analysisProvider
        let generation = self.generation
        meChecksumsTask = Task { [weak self] in
            let checksums = await MEReads.checksums(snapshot, meRegion: meRegion)
            guard let self, self.generation == generation else { return }
            self.meChecksumsTask = nil
            // The cache is read here rather than taken from this session's own
            // snapshot: the other panel may have put a fuller analysis there
            // while the digests were being computed, and writing this session's
            // copy back would undo it. Nothing awaits between this read and the
            // write below, so on the main actor the two are one step.
            guard let current = analysisProvider?.cachedMEAnalysis() ?? self.meAnalysis,
                  current.checksums == nil else { return }
            var updated = current
            updated.checksums = checksums
            analysisProvider?.setCachedMEAnalysis(updated, meRegion: meRegion)
            self.presentME(updated)
        }
    }

    /// The title names the image, not a row: the one root the tree folded into
    /// it is selected by a click exactly as its row would — its zone, its
    /// detail. A file with nothing folded into the title — one with several
    /// roots, or a single leaf — has nothing to select, so it does nothing
    /// rather than clear a focus the user set.
    ///
    /// Public because a click on the title is driven the same way the panel's
    /// other clicks are — through the session, not a simulated mouse.
    public func showTopNode() {
        guard let image = currentImage,
              let title = UEFITreeDisplay.present(image).title
        else { return }
        focus = title.id
        // The two focuses are halves of one selection, so a UEFI focus drops
        // whatever ME row was in focus — the same thing `select` and
        // `zoneSelected` do. Kept, it would win in `refreshTheOutline` and this
        // click would read as broken.
        meFocus = nil
        show(publish: true)
    }

    /// The user picked one of our zones in the dump. The bytes are already
    /// selected; what is left is to bring the node it stands for to the front —
    /// expand the tree to it and select it, which is the half only this side
    /// knows how to do.
    ///
    /// The zone on screen belongs to whichever focus is active. An ME focus and
    /// a UEFI focus are kept apart, so the id is routed by which one is set —
    /// not by the id's shape, which a one-level ME path ("0") and a UEFI node
    /// ("0") cannot tell apart.
    public func zoneSelected(_ id: Zone.ID) {
        if meFocus != nil {
            let path = id.split(separator: "/").compactMap { Int($0) }
            guard !path.isEmpty, MEATree.node(at: path, in: meRoots) != nil else { return }
            showMEFocus(path)
            return
        }
        guard let nodeID = UEFIPresenter.nodeID(ofZone: id) else { return }
        focus = nodeID
        meFocus = nil
        show(publish: true)
    }

    /// The node the caret in the dump stands in, shown in the tree: expanded,
    /// its row selected, its detail up. The offset is where the user is
    /// pointing — the start of a selection when there is one, else the caret —
    /// and the innermost node whose range covers it is the one that owns the
    /// byte.
    ///
    /// A byte of the ME region is owned by a row of the ME sub-tree, which the
    /// UEFI walk cannot see: its rows are `MEANode`s presented under the region
    /// rather than parsed into the tree, so the deepest node the walk finds
    /// inside the region is the region itself. The sub-tree is asked first, and
    /// a region it has not been given yet is opened for the reveal rather than
    /// answered for by the node above it.
    ///
    /// The dump is where the user is standing, so nothing a reveal does moves
    /// it. That is also why a reveal that moves off an ME row clears the zone
    /// map rather than republishing: the zones on screen belong to the tree just
    /// left, and a zone click after it would route by a focus that is no longer
    /// set — while drawing the new node's own zone would scroll the dump to the
    /// start of it.
    ///
    /// Public because a click on the title-row button is driven the same way
    /// the panel's other clicks are — through the session, not a simulated
    /// mouse.
    /// Answers the question the reveal asks when the caret is in hidden empty
    /// padding, in place of the alert.
    public var emptyPaddingQuestionForTesting: ((@escaping (Bool) -> Void) -> Void)? {
        get { controller.emptyPaddingQuestion }
        set { controller.emptyPaddingQuestion = newValue }
    }

    public func revealNodeAtCaret() {
        revealNode(at: host.selection?.lowerBound ?? host.caret)
    }

    /// The dump's own way to the same reveal: right-click a byte, **UEFI
    /// Structure ▸ Show in Tree**. It answers for the byte that was clicked
    /// rather than for the caret, which is what a reader pointing at a byte
    /// means — and what the button in the title row cannot know.
    // help: menu.offset.uefi-show-in-tree
    public func dumpActions(at offset: UInt64) -> [ToolDumpAction] {
        [ToolDumpAction(title: L("Show in Tree"), isEnabled: tree?.isReady ?? false) { [weak self] in
            Analytics.shared.record(tool: UEFIToolModule.identifier, "reveal_in_tree", option: "dump_menu")
            self?.revealNode(at: offset)
        }]
    }

    /// What to show once the tree is shown: asked for before the panel had
    /// read the file — a part opened on a search match, a place an agent
    /// annotated in a file whose panel has just come up.
    private var pendingShow: (() -> Void)?
    /// True until the panel has shown its file for the first time: a reveal
    /// before then would land in rows about to be laid out again.
    private var isAwaitingFirstShow = true

    /// The node holding the byte at `offset`, shown as soon as the tree is
    /// there — now, or once the panel has shown the file.
    public func showItem(at offset: UInt64) {
        whenShown { [weak self] in self?.revealNode(at: offset) }
    }

    /// The node holding the byte at `offset` made the focus, as a click on
    /// its row would — opened, selected, and its zone published — as soon as
    /// the tree is there (`ToolSession.focusItem`).
    public func focusItem(at offset: UInt64) { focusItem(at: offset, enlarged: false) }

    public func showItemDetails(at offset: UInt64) { focusItem(at: offset, enlarged: true) }

    private func focusItem(at offset: UInt64, enlarged: Bool) {
        whenShown { [weak self] in
            guard let self, let tree = self.tree, tree.isReady else { return }
            tree.materialize(containing: offset) { [weak self] chain in
                guard let self, let node = chain.last else { return }
                self.focus = node.id
                self.meFocus = nil
                // A whole show: the outline opens the branches on the way to
                // the row and selects it.
                if enlarged { self.controller.scrollToFocusOnNextShow() }
                self.show(publish: true)
                if enlarged { self.controller.enlargeDetails() }
            }
        }
    }

    /// Goes to `match` as a click on its row in the Contents search results
    /// does: the tree opened to its node, the node selected, and its bytes —
    /// or the compressed section they came out of — selected in the dump.
    /// For a place named from outside the results too: an agent's
    /// annotation. Once the tree is shown.
    public func goTo(_ match: UEFIContentSearch.Match) {
        whenShown { [weak self] in self?.controller.goTo(match) }
    }

    /// `show` now, when the tree is shown, or as soon as it is.
    private func whenShown(_ show: @escaping () -> Void) {
        guard let tree, tree.isReady, currentImage != nil, !isAwaitingFirstShow else {
            pendingShow = show
            return
        }
        show()
    }

    /// Shows in the tree the innermost node holding the byte at `offset`,
    /// opening the branches on the way (`revealNodeAtCaret`).
    public func revealNode(at offset: UInt64) {
        guard let tree, tree.isReady else { return }
        // The ME half first, because the walk below has never heard of it. The
        // two halves route by the same rule `zoneSelected` uses.
        if let path = mePath(covering: offset) {
            host.noteNavigationStep()
            controller.scrollToFocusOnNextShow()
            showMEFocus(path)
            return
        }
        // The presented sub-tree placed the byte in no row of its own — or there
        // is no sub-tree yet, and the rows that could place it do not exist.
        // Only the second is worth opening a region for: the first has answered,
        // and the region node is that answer.
        if meRoots.isEmpty, let id = meRegionID,
           currentImage?.node(id)?.fileRange?.contains(offset) == true {
            openMERegionForReveal(id, at: offset)
            return
        }
        // The one place that asks the tree for an *offset* rather than for a
        // row, so it is also the one that has to open the branches on the way
        // to it: the node under the caret may sit inside a volume nobody has
        // read yet, and a tree that has not read it has nothing to reveal.
        //
        // Which means this answers later, and can take as long as opening that
        // branch does. The bar says so for the whole of it — a button that
        // answers a moment later and says nothing in between is a button the
        // reader takes for broken and presses again.
        controller.showBusy()
        tree.materialize(containing: offset) { [weak self] chain in
            guard let self else { return }
            self.controller.endBusy()
            guard let node = chain.last else { return }
            self.host.noteNavigationStep()
            // Empty padding is left out of the rows unless asked for, so a
            // caret inside it has no row to land on. Say so, and offer the
            // rows, rather than answer with nothing.
            if UEFITreeDisplay.isEmptyPadding(node), !self.controller.showsEmptyPadding {
                self.controller.askToShowEmptyPadding { [weak self] in
                    self?.controller.scrollToFocusOnNextShow()
                    self?.showUEFIFocus(node.id)
                }
                return
            }
            self.controller.scrollToFocusOnNextShow()
            self.showUEFIFocus(node.id)
        }
    }

    /// Makes `id` the UEFI focus and shows it, dropping the ME half with it: the
    /// two are halves of one selection, so only one is ever set — an ME focus
    /// kept here would win in `refreshTheOutline` and the reveal would land
    /// nowhere.
    ///
    /// When there was an ME focus to cross from, the zones on screen belong to
    /// the tree just left, so they go — replaced by nothing rather than by the
    /// new node's own zone. Publishing a zone is what makes the host bring it on
    /// screen, and what it brings is the *start* of it
    /// (`FilePaneView.revealOffsetIfOffScreen`): for a node the caret sits deep
    /// inside, that is a scroll away from the byte the reveal was asked about,
    /// which is the one thing this gesture may not do. An empty map clears the
    /// stale zones and moves nothing — the host's scroll follows a focus, and an
    /// empty map has none.
    private func showUEFIFocus(_ id: NodeID) {
        let crossedHalves = meFocus != nil
        focus = id
        meFocus = nil
        // The dump stays where the reader is; its zones are not this node's.
        dumpShowsFocus = false
        show()
        if crossedHalves { host.publish(.empty) }
    }

    /// What names an ME row in the detail: its title, and — when the row has
    /// nothing else to say — the subtitle it carries.
    ///
    /// A row that stands for bytes already answers this in the fields under the
    /// heading (`Offset`, `Size`), and a heading repeating them would say it
    /// twice. A group carries no fields at all, so its heading is the whole of
    /// what the detail can say about it: without the subtitle a count like
    /// "17 regions" would be nowhere in the panel.
    ///
    /// This is the one place the subtitle can land. The ME Analyzer keeps it in
    /// a Summary column of its own, 150 points wide; this panel's tree has no
    /// column for it — the two beside the name are a UEFI node's kind and
    /// subtype, which an ME row is neither — and borrowing one would either
    /// squeeze a hex range past reading in 69 points or take the width off the
    /// Name column, where a UEFI row's GUID lives.
    private func meDetailTitle(of node: MEANode) -> String {
        guard node.fields.isEmpty, !node.subtitle.isEmpty else { return node.title }
        return "\(node.title) · \(node.subtitle)"
    }

    /// Every path a presentation holds, in order — the shape of the sub-tree,
    /// with what its rows say left out. A path is a node's position, so two
    /// presentations agree here exactly when they hold the same rows.
    private static func meRowPaths(_ nodes: [MEANode]) -> [[Int]] {
        nodes.flatMap { [$0.path] + meRowPaths($0.children) }
    }

    /// The path of the innermost presented ME row whose range covers `offset`,
    /// or nil when the offset falls in none of them. A row that stands for no
    /// bytes — the identity, a group — is descended through rather than
    /// answered with, the same way `MEAZones` refuses to zone one.
    private func mePath(covering offset: UInt64) -> [Int]? {
        func innermost(_ nodes: [MEANode]) -> [Int]? {
            for node in nodes {
                if let deeper = innermost(node.children) { return deeper }
                if node.range?.contains(offset) == true { return node.path }
            }
            return nil
        }
        return innermost(meRoots)
    }

    // MARK: - Fix Checksum

    /// Recompute a node's checksum and write the corrected bytes as one
    /// undoable step. A read-only file refuses; otherwise the node's current
    /// bytes are re-read off the main actor — they may have changed since the
    /// pass that flagged them — and whatever still differs is applied, ⌘Z
    /// taking it back. The write invalidates the branch it landed in, which
    /// clears the red flag and the icon on their own, so the "written" line
    /// survives exactly that one re-read.
    ///
    /// The node comes from the tree rather than from a parse of its own: it is
    /// already materialized — the row the click was on is on screen — and the
    /// only thing left to read is the handful of bytes its checksum covers.
    ///
    /// Public because a right-click cannot be simulated — this is the level the
    /// app's tests drive, the same way FIT's `fixChecksum()` is.
    /// Selects the twin of `nodeID` in the other Top Swap block — the same
    /// bytes one block up or down — opening the branches on the way, and
    /// brings it on screen in the dump, so the two copies of a volume or a
    /// file can be told apart by stepping between them.
    ///
    /// Public because a right-click cannot be simulated — the level the app's
    /// tests drive, as with `fixChecksum(for:)`.
    // help: panel.uefi.top-swap
    public func goToTopSwapCounterpart(of nodeID: NodeID) {
        guard let tree, tree.isReady, let image = currentImage, let node = image.node(nodeID),
              let counterpart = UEFITopSwap.counterpart(of: node, in: image)
        else { return }
        controller.showBusy()
        tree.materialize(containing: counterpart.range.lowerBound) { [weak self] chain in
            guard let self else { return }
            self.controller.endBusy()
            guard let twin = UEFITopSwap.twin(of: counterpart, in: chain) else { return }
            self.select(twin.id)
        }
    }

    /// A link in the details went to `id`: a whole show, not a selection's,
    /// so the outline opens the branches on the way and selects the row —
    /// the tree, the details and the dump's zone all on the one node.
    /// Published, so the dump comes to its bytes.
    private func followLink(to id: NodeID) {
        guard currentImage?.node(id) != nil else { return }
        host.noteNavigationStep()
        focus = id
        meFocus = nil
        show(publish: true)
    }

    /// Shows the store of the board's identity at `index` of the tree's list
    /// (`LazyUEFITree.dmiStores`): opens the branches on the way, selects
    /// its row and brings its bytes on screen in the dump — the DMI button's
    /// answer, and unlike the reveal a move of the dump, since nothing in the
    /// dump asked.
    public func showDMIStore(_ index: Int) {
        guard let tree, tree.isReady, let stores = tree.dmiStores, stores.indices.contains(index) else { return }
        let store = stores[index]
        controller.showBusy()
        tree.materialize(containing: store.range.lowerBound) { [weak self] chain in
            guard let self else { return }
            self.controller.endBusy()
            guard let node = chain.last(where: { $0.kind == store.kind && $0.range == store.range }) else { return }
            self.host.noteNavigationStep()
            self.controller.scrollToFocusOnNextShow()
            // A whole show, not a selection's: the row may sit in branches
            // the outline has not opened, and the show is what opens them.
            // Published, so the dump comes to the store's bytes.
            self.focus = node.id
            self.meFocus = nil
            self.show(publish: true)
        }
    }

    // help: panel.uefi.fix-checksum
    public func fixChecksum(for nodeID: NodeID) {
        guard !host.isReadOnly else {
            fail(L("This file is open read-only."))
            return
        }
        guard let tree, tree.isReady, let image = currentImage,
              let node = image.node(nodeID)
        else {
            fail(L("Could not read the file."))
            return
        }
        // The file holds these bytes compressed. The repair is an offset into
        // a buffer, and writing it would mean compressing the section again —
        // which this panel does not do (`COMPRESSED_SECTIONS.md` §7).
        guard node.space == .file else {
            fail(L("This checksum is inside a compressed section, which the file holds compressed."))
            return
        }
        let revision = UEFIChecksumCheck.volumeRevision(of: node, in: image)
        let reader = tree.imageReader
        let polarity = UEFIChecksumCheck.volumeErasePolarity(of: node, in: image, reader: reader)
        controller.showBusy()
        Task { [weak self] in
            let repairs = await UEFIToolSession.prepareChecksumFix(
                node, volumeRevision: revision, volumeErasePolarity: polarity, reader: reader
            )
            guard let self else { return }
            self.controller.endBusy()
            guard let repairs, !repairs.isEmpty else {
                // Nothing to write: its checksum already checks out — the flag
                // the click answered was a stale one.
                return
            }
            let transaction = ToolTransaction(
                name: L("Fix Checksum"),
                writes: repairs.map {
                    ToolTransaction.Write(offset: $0.offset, bytes: $0.bytes)
                }
            )
            do {
                try self.host.apply(transaction)
                self.noticeAnswersTheUser = true
                self.controller.say(L("Checksum written.") + " " + L("The change can be undone."))
            } catch {
                self.fail(L("Could not write: %1$@", error))
            }
        }
    }

    /// Re-read the node's bytes off the main actor and return the writes that
    /// put its checksum right, or nil when it already checks out.
    private nonisolated static func prepareChecksumFix(
        _ node: UEFINode,
        volumeRevision: UInt8?,
        volumeErasePolarity: Bool?,
        reader: ImageReader
    ) async -> [ChecksumRepair]? {
        await Task.detached(priority: .userInitiated) {
            let repairs = UEFIChecksumCheck.repairs(
                for: node, volumeRevision: volumeRevision,
                volumeErasePolarity: volumeErasePolarity, in: reader
            )
            return repairs.isEmpty ? nil : repairs
        }.value
    }

    // MARK: - Export

    /// Saves what a compressed section decompressed to, to a file the user
    /// picks (`COMPRESSED_SECTIONS.md` §8.2). The buffer is read off the main
    /// actor: it may have to be decoded again, and it is megabytes.
    ///
    /// Public because a right-click cannot be simulated — the level the app's
    /// tests drive, like `fixChecksum(for:)`.
    public func saveDecompressed(for nodeID: NodeID) {
        withDecompressedBytes(of: nodeID, nothing: L("There is nothing decompressed to save here.")) {
            [weak self] decompressed, bytes in
            guard let self,
                  await self.host.exportFile(bytes, suggestedName: decompressed.suggestedName)
            else { return }
            self.noticeAnswersTheUser = true
            self.controller.say(L("Saved %1$@ bytes.", bytes.count))
        }
    }

    /// Opens the same bytes in a panel of their own, so the reader studies a
    /// decompressed body as a file — its own offsets from zero, the hex view's
    /// search and zones — without saving it first.
    ///
    /// Public for the same reason as `saveDecompressed(for:)`.
    public func openDecompressedInNewTab(for nodeID: NodeID) {
        // What the panel is linked to: the compressed section it came out of.
        var source: Range<UInt64>?
        if let tree, tree.isReady {
            let image = tree.image()
            if let node = image.node(nodeID), UEFIPresenter.decompressedBody(for: node) != nil {
                source = UEFIPresenter.fileSource(of: node, in: image)
            }
        }
        guard let tree, tree.isReady, let node = tree.image().node(nodeID),
              let decompressed = UEFIPresenter.decompressedBody(for: node, in: tree.image()), let source
        else {
            fail(L("There is nothing decompressed to open here."))
            return
        }
        // Where the bytes go back to: the whole buffer, a run of sections
        // (`UPDATE_IN_PARENT.md` §6). The codec decompresses them for the
        // panel and compresses them again on the way back.
        let codec = UEFIPartCodec(
            target: UEFIRebuild.Target(space: decompressed.space),
            compression: UEFIPresenter.compressionName(of: decompressed.space, in: tree.image()),
            readers: tree.spaceReaders
        )
        openPart(named: decompressed.partName, linkedTo: source,
                 layout: decompressed.layout, codec: codec)
    }

    /// A part through the host: told its layout when the host can take it,
    /// and what to select in it once it is open.
    private func openPart(named name: String, linkedTo source: Range<UInt64>,
                          layout: UEFIRootLayout, codec: any PartCodec, selecting selection: Range<UInt64>? = nil) {
        if let opener = host as? any UEFIPartOpening {
            if let selection {
                opener.openPart(named: name, linkedTo: source, layout: layout, codec: codec, selecting: selection)
            } else {
                opener.openPart(named: name, linkedTo: source, layout: layout, codec: codec)
            }
        } else {
            host.openPart(named: name, linkedTo: source, codec: codec)
        }
    }

    /// A double click on a Contents search match that is not the file's own
    /// bytes: the panel those bytes are read in — what the compressed section
    /// it is in decompresses to, or its LENV block decoded — with the match
    /// selected. A match in the file is already selected in the dump by a
    /// click. What an agent's annotation in such bytes opens as well.
    ///
    /// Public for the same reason as `openNodeInPanel(for:body:)`.
    // help: panel.uefi.content-search
    public func openContentMatch(_ match: UEFIContentSearch.Match) {
        whenShown { [weak self] in self?.openMatchShown(match) }
    }

    /// The block or the section the match is in may sit in branches nobody
    /// has opened yet — a file just opened for it has only its top level —
    /// so they are opened first; looked up unopened, it is not there.
    private func openMatchShown(_ match: UEFIContentSearch.Match) {
        guard let tree, tree.isReady else { return }
        let ids = [match.node, match.section].compactMap { $0 }
        Task { @MainActor [weak self] in
            for id in ids { _ = await UEFIAgentQueries.reachable(id, in: tree) }
            guard let self, self.tree === tree, tree.isReady else { return }
            self.openMatchReached(match)
        }
    }

    private func openMatchReached(_ match: UEFIContentSearch.Match) {
        guard let tree else { return }
        let image = tree.image()
        if match.decodedXORKey != nil, let id = match.node, let node = image.node(id),
           let reader = tree.spaceReaders.reader(for: .file),
           let found = UEFILenovoDMIDetail.decodableBlock(for: node, image: image, reader: reader) {
            let start = found.block.range.lowerBound
            openPart(named: found.name.text, linkedTo: found.block.range,
                     layout: .image, codec: LenovoDMIBlockCodec(block: found.block),
                     selecting: (match.range.lowerBound - start)..<(match.range.upperBound - start))
            return
        }
        guard match.fileRange == nil, let id = match.section, let node = image.node(id),
              let decompressed = UEFIPresenter.decompressedBody(for: node, in: image),
              let source = UEFIPresenter.fileSource(of: node, in: image)
        else { return }
        let codec = UEFIPartCodec(
            target: UEFIRebuild.Target(space: decompressed.space),
            compression: UEFIPresenter.compressionName(of: decompressed.space, in: image),
            readers: tree.spaceReaders
        )
        openPart(named: decompressed.partName, linkedTo: source,
                 layout: decompressed.layout, codec: codec, selecting: match.range)
    }

    /// Opens what a bzip2 variable of an Apple system-flags store unpacks to —
    /// the text of its device overrides — in a tab of its own, as a copy linked
    /// to the variable's bytes: it is read, not written back, because nothing
    /// here compresses it again.
    ///
    /// Public for the same reason as `saveDecompressed(for:)`.
    // help: panel.uefi.open-unpacked
    public func openUnpackedInNewTab(for nodeID: NodeID) {
        guard let tree, tree.isReady, let node = tree.image().node(nodeID),
              UEFIPresenter.isBZip2Variable(node),
              let source = UEFIPresenter.fileSource(of: node, in: tree.image())
        else {
            fail(L("There is nothing decompressed to open here."))
            return
        }
        let readers = tree.spaceReaders
        let body = node.body
        let space = node.space
        let name = UEFIPresenter.partName(of: node, body: true, image: tree.image())
        controller.showBusy()
        Task { [weak self] in
            let text = await Task.detached(priority: .userInitiated) {
                readers.reader(for: space).flatMap { $0.bytes(body) }.flatMap { AppleOverrides.unpacked($0) }
            }.value
            guard let self else { return }
            self.controller.endBusy()
            guard let text, !text.isEmpty else {
                self.fail(L("The variable does not decompress."))
                return
            }
            self.host.openPart(named: name, linkedTo: source, codec: ReadOnlyPartCodec(
                text,
                title: L("This cannot be put back"),
                reason: L("This is the text the variable unpacks to, and nothing here packs it again."),
                transform: .verbatim("bzip2")
            ))
        }
    }

    /// The LENV block a row is or is in, decoded, in a fragment panel over
    /// the dump: the serial number reads as text there and can be typed over.
    /// Update in Parent puts it back through the same codec — encoded again
    /// with the key in its header, its checksum recomputed — and the codec
    /// travels with the panel, so that works after this session has ended.
    ///
    /// Public for the same reason as `openNodeInPanel(for:body:)`.
    /// Add Annotation… on a row: the host asks for the title, starting from
    /// the name the row shows.
    func annotateNode(_ nodeID: NodeID) {
        guard let node = tree?.node(nodeID) else { return }
        let name = UEFITreeDisplay.ownName(of: node) ?? node.displayName(in: Localization.appLanguage)
        host.annotateNode(nodeID.description, named: name)
    }

    public func openDecodedBlock(for nodeID: NodeID) {
        guard let tree, tree.isReady, let image = currentImage, let node = image.node(nodeID),
              let reader = tree.spaceReaders.reader(for: .file),
              let found = UEFILenovoDMIDetail.decodableBlock(for: node, image: image, reader: reader)
        else {
            fail(L("There is no LENV block to decode here."))
            return
        }
        let codec = LenovoDMIBlockCodec(block: found.block)
        // From an entry, the panel opens on that entry: the same place in the
        // block decoded, its row selected and its zone outlined.
        guard node.kind == .lenvEntry, let opener = host as? any UEFIPartOpening else {
            openPart(named: found.name.text, linkedTo: found.block.range, layout: .image, codec: codec)
            return
        }
        opener.openPart(named: found.name.text, linkedTo: found.block.range, layout: .image, codec: codec,
                        focusing: node.header.lowerBound - found.block.range.lowerBound)
    }

    /// What a double click on a node's row does: opens what the node holds as a
    /// panel — the body a compressed section decompresses to, otherwise the
    /// node's body, and the whole node where it has none apart from itself
    /// (`UEFIPresenter.content(of:)`).
    ///
    /// Public for the same reason as `openNodeInPanel(for:body:)`.
    // help: panel.uefi.open-content
    public func openNodeContent(for nodeID: NodeID) {
        guard let tree, tree.isReady, let node = tree.image().node(nodeID) else {
            fail(L("There is nothing to open here."))
            return
        }
        if codeAnalysisNodes.contains(nodeID) {
            openCode(for: nodeID)
            return
        }
        // A LENV block's bytes are encoded: what it holds is the block
        // decoded, from the block's row and from any of its entries'. A block
        // stored in the clear — one opened decoded among them — opens as its
        // block too, but an entry in it is its own bytes, and opens as any
        // other node.
        if let reader = tree.spaceReaders.reader(for: .file),
           let found = UEFILenovoDMIDetail.decodableBlock(for: node, image: tree.image(), reader: reader),
           found.block.encoding == .encoded || node.kind == .lenvBlock {
            openDecodedBlock(for: nodeID)
            return
        }
        switch UEFIPresenter.content(of: node) {
        case .decompressedBody: openDecompressedInNewTab(for: nodeID)
        case .body: openNodeInPanel(for: nodeID, body: true)
        case .node: openNodeInPanel(for: nodeID, body: false)
        }
    }

    /// **Open with Code**: the module's own bytes and its stored analysis in
    /// one fragment panel. The bytes are read off the main actor — a module in
    /// a compressed buffer may have to be decoded again — and the codec is
    /// read-only, so Update in Parent refuses the snapshot with its reason.
    ///
    /// Public because a right-click cannot be simulated — the level the app's
    /// tests drive, like `openNodeInPanel(for:body:)`.
    public func openCode(for nodeID: NodeID, at location: CodeLocation? = nil) {
        guard let tree, tree.isReady else {
            fail(UEFICodeOpening.Failure.noAnalysis.message)
            return
        }
        let preferred = codeAnalysisManifests[nodeID]
        let dependencies = UEFICodeOpening.dependencyOutline(ofModule: nodeID, in: tree, names: guids)
        open(Task {
            try await UEFICodeOpening.prepare(node: nodeID, in: tree, store: UEFIToolModule.codeAnalysisRoot,
                                              preferred: preferred)
        }, dependencies: dependencies, at: location)
    }

    // help: panel.uefi.module-summary
    /// A module file's (i): a popover beside `view`, at once, with the module's
    /// name. Its dependencies and interfaces are not here: they are the Code
    /// panel's Interfaces tab. The summary of image `nodeID`'s description and the code are
    /// loaded together, each showing as progress until it comes; the code
    /// from the analysis and the index the tree already holds, so
    /// **Open with Code** opens what is loaded and reads nothing again.
    func showModuleSummary(for nodeID: NodeID, beside view: NSView) {
        guard let tree, tree.isReady, let root = UEFIToolModule.codeAnalysisRoot,
              let manifest = codeAnalysisManifests[nodeID], manifest.reading?.description != nil
        else { return }
        // The module's name as its analysis has it — the description's title;
        // the file's only where the analysis has none.
        let image = tree.image()
        let name = manifest.module.name.isEmpty
            ? UEFITreeMarks.moduleFile(of: nodeID, in: image).flatMap { image.node($0) }
                .map { $0.displayName(in: Localization.appLanguage) } ?? ""
            : manifest.module.name
        let popover = controller.showModuleSummary(name: name, beside: view)
        let dependencies = UEFICodeOpening.dependencyOutline(ofModule: nodeID, in: tree, names: guids)
        let index = codeAnalysisIndex
        let wanted = DescriptionLanguage.wanted
        Task { [weak self, weak popover] in
            // What is here at once, then with a translation the server has to
            // be asked for.
            for asking in [false, true] {
                let text = await StoreReading.run { () -> String? in
                    guard let texts = try? ContentStore(root: root, create: false)
                        .descriptionTexts(for: manifest, asking: asking) else { return nil }
                    return texts.markdown(in: texts.language(for: wanted))
                }
                guard self != nil, let popover else { return }
                popover.showSummary(text.flatMap { ModuleSummary.of(description: $0) }
                    ?? L("The module's description has no summary."))
            }
        }
        Task { [weak self, weak popover] in
            do {
                let opening = try await UEFICodeOpening.prepare(node: nodeID, in: tree, store: root,
                                                                preferred: manifest, index: index)
                guard let popover else { return }
                popover.codeReady { [weak self] in self?.present(opening, dependencies: dependencies, at: nil) }
            } catch let failure as UEFICodeOpening.Failure {
                popover?.codeFailed(failure.message)
            } catch {
                popover?.codeFailed("\(error)")
            }
            _ = self
        }
    }

    // help: panel.uefi.ec-image
    /// An EC image row's (i): what the image is, read from its bytes off the
    /// main actor, and **Open with Code** when the store has its analysis.
    public func showECImageInfo(for nodeID: NodeID, beside view: NSView) {
        guard let tree, tree.isReady, let node = tree.image().node(nodeID) else { return }
        let reader = tree.spaceReaders.reader(for: node.space)
        let body = node.body
        let hasCode = codeAnalysisManifests[nodeID] != nil
        let language = Localization.appLanguage
        Task { [weak self] in
            let firmware = await Task.detached(priority: .userInitiated) { () -> ECFirmware? in
                guard let bytes = reader?.bytes(body) else { return nil }
                return try? ECFirmware(slice: Data(bytes))
            }.value
            guard let self, let firmware else { return }
            let popover = UEFIECImagePopover(title: firmware.version ?? node.displayName(in: language),
                                             rows: UEFIECFacts.rows(of: firmware, in: language),
                                             openCode: hasCode ? { [weak self] in self?.openCode(for: nodeID) } : nil)
            self.ecImagePopover = popover
            popover.show(beside: view)
        }
    }

    /// The run-time data nodes decoded so far, through their image's review.
    /// Dropped with the tree and when the store changes.
    var ecRuntimeStates: [NodeID: UEFIECRuntimeDetail.State] = [:]
    private var ecRuntimeDecoding: Set<NodeID> = []

    /// Reads the review of the image the node is part of, off the main
    /// actor, decodes the run-time data with it, and shows the node again.
    /// The run-time data tables for the run-time data part of an EC chip
    /// read, or for one of its areas: read by the built-in parser when it
    /// knows the layout, with the review's links to the code where the store
    /// has a review; read through the review alone otherwise.
    private func ecRuntimeTables(for node: UEFINode) -> [UEFIDetailTable] {
        let isPart = node.kind == .ecImagePart && node.subtype == ECPart.Kind.runtimeData.rawValue
        guard isPart || node.kind == .ecRuntimeArea, let tree else { return [] }
        let partID = isPart ? node.id : NodeID(Array(node.id.path.dropLast()))
        let imageID = NodeID(Array(partID.path.dropLast()))
        let language = Localization.appLanguage
        guard let part = tree.image().node(partID) else { return [] }
        // The review, for its links; read once per part, in the background.
        let state = ecRuntimeStates[partID]
        if state == nil { decodeECRuntime(part) }
        if let image = tree.image().node(imageID),
           let reader = tree.spaceReaders.reader(for: image.space),
           let bytes = reader.bytes(image.body).map({ Data($0) }),
           let firmware = try? ECFirmware(slice: bytes),
           let runtime = ECRuntimeData(chipRead: bytes, firmware: firmware.sha256) {
            var links: [Int: [UEFIDetailField.Link]] = [:]
            if case .decoded(let areas) = state {
                for area in areas {
                    links[area.address] = UEFIECRuntimeDetail.code(area, image: imageID, in: language)
                }
            }
            let only = isPart ? nil : node.subtype.flatMap(ECRuntimeData.AreaKind.init(rawValue:))
            let at = isPart ? nil : Int(node.body.lowerBound - image.body.lowerBound)
            return ECRuntimeTables.tables(runtime, started: ECRuntimeData.hasStarted(image: bytes),
                                          only: only, at: at, links: links, in: language)
        }
        guard isPart, let state else { return [] }
        return UEFIECRuntimeDetail.tables(state, image: imageID, in: language)
    }

    private func decodeECRuntime(_ node: UEFINode) {
        guard let tree, !ecRuntimeDecoding.contains(node.id) else { return }
        let imageID = NodeID(Array(node.id.path.dropLast()))
        guard let image = tree.image().node(imageID),
              let reader = tree.spaceReaders.reader(for: node.space) else { return }
        let manifest = codeAnalysisManifests[imageID]
        let root = UEFIToolModule.codeAnalysisRoot
        // The image starts the chip read: an area's address is from its start.
        let range = image.body.lowerBound..<node.body.upperBound
        ecRuntimeDecoding.insert(node.id)
        Task { [weak self] in
            let state = await StoreReading.run { () -> UEFIECRuntimeDetail.State in
                guard let manifest, let root, let store = try? ContentStore(root: root, create: false),
                      let records = try? store.moduleRecords(for: manifest),
                      let types = try? store.reviewTypes(for: manifest) else { return .noReview }
                let displays = (try? store.reviewDisplays(for: manifest)) ?? nil
                return .decoded(ECFlashDataDecoder.decode(records: records, types: types, displays: displays ?? [:],
                                                          bytes: Data(reader.bytes(range) ?? [])))
            }
            guard let self else { return }
            self.ecRuntimeDecoding.remove(node.id)
            self.ecRuntimeStates[node.id] = state
            // The part, or an area of it, in focus shows the review's links.
            if let focus = self.focus, focus.path.starts(with: node.id.path) { self.show(selectionOnly: true) }
        }
    }

    /// The popover an EC image row's (i) opened last, for the app's tests.
    public private(set) var ecImagePopover: UEFIECImagePopover?

    /// Opens the code `opening` makes ready, busy until the panel opens: the
    /// bytes are quick, the artifact is not — a large DXE driver's is ten
    /// megabytes of JSON.
    private func open(_ opening: Task<UEFICodeOpening, Error>, dependencies: DependencyOutline?, at location: CodeLocation?) {
        controller.showBusy()
        Task { [weak self] in
            defer { self?.controller.endBusy() }
            do {
                let opening = try await opening.value
                self?.present(opening, dependencies: dependencies, at: location)
            } catch let failure as UEFICodeOpening.Failure {
                self?.fail(failure.message)
            } catch {
                self?.fail("\(error)")
            }
        }
    }

    /// The popover a module file's (i) opened, while it is the last one —
    /// for the app's tests, which drive the click.
    public var moduleSummaryPopover: ToolPanelModuleSummaryPopover? { controller.moduleSummaryPopover }

    /// Opens the code panel on `opening`, already loaded.
    private func present(_ opening: UEFICodeOpening, dependencies: DependencyOutline?, at location: CodeLocation?) {
        guard let opener = host as? any CodePartOpening else {
            fail(L("The code panel is not available."))
            return
        }
        opener.openCode(named: opening.partName, linkedTo: opening.source,
                        manifest: opening.manifest, artifact: opening.artifact,
                        codec: opening.codec,
                        dependencies: dependencies, at: location)
    }

    /// Opens a node of the tree — or its body alone — as a panel of its own, so
    /// the reader studies a part of the image as a file: its own offsets from
    /// zero, its own search, its own tree (`Design/FRAGMENT_PANELS_PLAN.md`).
    ///
    /// Works wherever the node lives. Bytes of the file go across as they are
    /// and go back as they are; bytes of a buffer a compressed section opened
    /// to are linked to that section and go back through it.
    ///
    /// Public because a right-click cannot be simulated — the level the app's
    /// tests drive, like `fixChecksum(for:)`.
    public func openNodeInPanel(for nodeID: NodeID, body: Bool) {
        guard let tree, tree.isReady, let node = tree.image().node(nodeID),
              let open = UEFIPresenter.nodeOpen(for: node, in: tree.image(), body: body)
        else {
            fail(L("There is nothing to open here."))
            return
        }
        // The file's own bytes go back as they are, or through the planner
        // when the node is a structure it lays out again; bytes of a buffer a
        // compressed section opened to go back through that section.
        let codec: any PartCodec
        if open.space == .file, open.rebuild == nil {
            codec = CopyPartCodec()
        } else {
            codec = UEFIPartCodec(
                target: open.rebuild ?? UEFIRebuild.Target(space: open.space, range: open.range),
                compression: UEFIPresenter.compressionName(of: open.space, in: tree.image()),
                readers: tree.spaceReaders
            )
        }
        openPart(named: open.partName, linkedTo: open.source,
                 layout: open.layout, codec: codec)
    }

    /// Saves a node of the tree — or its body alone — to a file: the bytes
    /// opening it would show, wherever the node lives, named after the dump
    /// and the node.
    ///
    /// Public because a right-click cannot be simulated — the level the app's
    /// tests drive, like `openNodeInPanel(for:body:)`.
    // help: panel.uefi.save-node
    public func saveNode(for nodeID: NodeID, body: Bool) {
        guard let tree, tree.isReady, let node = tree.image().node(nodeID),
              let open = UEFIPresenter.nodeOpen(for: node, in: tree.image(), body: body)
        else {
            fail(L("There is nothing to save here."))
            return
        }
        let readers = tree.spaceReaders
        let name = open.saveName(fileName: host.fileName)
        controller.showBusy()
        Task { [weak self] in
            let bytes = await UEFIToolSession.bytes(of: open, readers: readers)
            guard let self else { return }
            self.controller.endBusy()
            guard let bytes, !bytes.isEmpty else {
                self.fail(L("Those bytes could not be read."))
                return
            }
            guard await self.host.exportFile(bytes, suggestedName: name) else { return }
            self.noticeAnswersTheUser = true
            self.controller.say(L("Saved %1$@ bytes.", bytes.count))
        }
    }

    // MARK: - Comparing with an update file

    /// The BIOS region's Compare with PFAT Update File: asks for a vendor's update
    /// file, then compares (`compareWithUpdate(_:inRegion:)`).
    ///
    /// Public because a right-click cannot be simulated — the level the app's
    /// tests drive, like `fixChecksum(for:)`.
    public func compareWithUpdate(for nodeID: NodeID) {
        guard let tree, tree.isReady, let node = tree.image().node(nodeID),
              UEFIPresenter.isBIOSRegion(node)
        else {
            fail(L("Could not read the file."))
            return
        }
        let region = node.range
        Task { [weak self] in
            // Any file: vendors name these after the BIOS version, not the kind.
            guard let file = await self?.host.requestFile(kinds: []) else { return }
            self?.compareWithUpdate(file, inRegion: region)
        }
    }

    /// The sheet the comparison is shown in, while it is up. Readable so the
    /// app's tests can tick its rows and press its buttons.
    public private(set) var updateSheet: NSViewController?

    /// Compares the BIOS region at `region` with `file`, a vendor's update, and
    /// puts the answer up as a sheet — or says, as a problem, why there is
    /// none. Reads the dump as it is now, not the parse the panel shows: the
    /// user may have typed in it since.
    // help: panel.uefi.compare-update
    public func compareWithUpdate(_ file: ToolFile, inRegion region: Range<UInt64>) {
        let snapshot: any ToolContentReader
        do {
            snapshot = try host.snapshot()
        } catch {
            refuseComparison(L("Could not read the file."))
            return
        }
        controller.showBusy()
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                () -> Result<(UEFIUpdateComparison, BIOSGuardUpdate), UEFIUpdateComparison.Problem>? in
                guard let dump = try? snapshot.read(region) else { return nil }
                return UEFIUpdateComparison.compare(file: file.bytes, with: dump, at: region.lowerBound)
            }.value
            guard let self else { return }
            self.controller.endBusy()
            switch result {
            case .none:
                self.refuseComparison(L("Could not read the file."))
            case .failure(let problem):
                self.refuseComparison(problem.message.text)
            case .success(let (comparison, update)):
                self.presentUpdateSheet(comparison, update, fileName: file.name)
            }
        }
    }

    private func refuseComparison(_ message: String) {
        host.report(title: L("Could not compare with the update file"), message: message, isProblem: true)
    }

    private func presentUpdateSheet(_ comparison: UEFIUpdateComparison, _ update: BIOSGuardUpdate,
                                    fileName: String) {
        let sheet = UEFIUpdateViewController(comparison: comparison, fileName: fileName,
                                             blockCount: update.blockCount, canWrite: !host.isReadOnly)
        sheet.onCancel = { [weak self] in self?.closeUpdateSheet() }
        sheet.onSelectRow = { [weak self] row in self?.showUpdatePart(row, of: comparison) }
        sheet.onWrite = { [weak self] chosen in
            self?.closeUpdateSheet()
            self?.writeFromUpdate(chosen, comparison, update)
        }
        updateSheet = sheet
        controller.presentAsSheet(sheet)
        showUpdatePart(nil, of: comparison)
    }

    /// The dump draws the parts as zones while the sheet is up, the selected
    /// one in focus and brought into view.
    private func showUpdatePart(_ row: Int?, of comparison: UEFIUpdateComparison) {
        let zones = comparison.rows.enumerated().map { index, part in
            Zone(id: "update.\(index)", name: part.nameText.text, range: part.range)
        }
        let focus = row.map { "update.\($0)" }
        host.publish(ZoneMap(zones: zones, focus: focus))
        if let row, comparison.rows.indices.contains(row) {
            let part = comparison.rows[row]
            host.reveal(part.differences.first ?? part.range, select: false)
        }
    }

    private func closeUpdateSheet() {
        guard let sheet = updateSheet else { return }
        controller.dismiss(sheet)
        updateSheet = nil
        // The panel's own zone, the node in focus, as it was before the sheet.
        show(publish: true)
    }

    private func writeFromUpdate(_ chosen: Set<Int>, _ comparison: UEFIUpdateComparison,
                                 _ update: BIOSGuardUpdate) {
        guard let transaction = comparison.transaction(writing: chosen, from: update, in: Localization.appLanguage) else { return }
        // The bytes that differed, as the sheet counted them — not the length
        // of the writes, which take a short gap between two differences along.
        let bytes = chosen.reduce(UInt64(0)) { $0 + comparison.rows[$1].differingBytes }
        do {
            try host.apply(transaction)
            host.report(
                title: L("Written from the update file"),
                message: L("%1$@ bytes written in %2$@ parts.", bytes, chosen.count) + " " + L("The change can be undone."),
                isProblem: false
            )
        } catch {
            host.report(title: L("Could not write from the update file"),
                        message: L("Could not write: %1$@", error), isProblem: true)
        }
    }

    private nonisolated static func bytes(
        of open: UEFIPresenter.NodeOpen,
        readers: SpaceReaders
    ) async -> [UInt8]? {
        await Task.detached(priority: .userInitiated) {
            readers.reader(for: open.space)?.bytes(open.range)
        }.value
    }

    /// Reads what a node has decompressed off the main actor, then hands it to
    /// `use` back on it; says so in red when there is nothing to read.
    private func withDecompressedBytes(
        of nodeID: NodeID,
        nothing: String,
        then use: @escaping @MainActor (UEFIPresenter.DecompressedBody, [UInt8]) async -> Void
    ) {
        guard let tree, tree.isReady, let node = tree.image().node(nodeID),
              let decompressed = UEFIPresenter.decompressedBody(for: node)
        else {
            fail(nothing)
            return
        }
        let readers = tree.spaceReaders
        controller.showBusy()
        Task { [weak self] in
            let bytes = await UEFIToolSession.decompressedBytes(decompressed, readers: readers)
            guard let self else { return }
            self.controller.endBusy()
            guard let bytes else {
                self.fail(L("The section does not decompress."))
                return
            }
            await use(decompressed, bytes)
        }
    }

    private nonisolated static func decompressedBytes(
        _ decompressed: UEFIPresenter.DecompressedBody,
        readers: SpaceReaders
    ) async -> [UInt8]? {
        await Task.detached(priority: .userInitiated) {
            guard let reader = readers.reader(for: decompressed.space) else { return nil }
            return reader.bytes(reader.all)
        }.value
    }

    /// Something the user asked for did not happen, said in red. It survives
    /// the re-read that could otherwise wipe it, exactly like the success note.
    private func fail(_ text: String) {
        noticeAnswersTheUser = true
        controller.say(text, asProblem: true)
    }
}

// MARK: - What an agent does in the panel

extension UEFIToolSession {
    /// Chooses `id` the way a click on its row does — after opening the
    /// branches down to it, which a click never has to — and records the
    /// place the reader was at, so Back undoes it.
    func agentSelect(_ id: NodeID) async throws -> JSONValue {
        guard let tree else { throw AgentToolError("The UEFI Structure panel has not read the image yet.") }
        await withCheckedContinuation { continuation in tree.whenReady { continuation.resume() } }
        _ = await UEFIAgentQueries.reachable(id, in: tree)
        guard let node = tree.node(id) else { throw UEFIAgentQueries.unknownNode(id) }
        host.noteNavigationStep()
        showUEFIFocus(id)
        // What a click on the row does next: the zone is published, and the
        // host brings it on screen. `showUEFIFocus` alone is the dump's own
        // reveal, which starts from bytes already on screen and so publishes
        // nothing.
        show(publish: true, selectionOnly: true)
        return ["selected": UEFIAgentQueries.summary(of: node, in: tree)]
    }

    /// The node in focus, or null. An ME row in focus is not a UEFI node, and
    /// says so rather than passing for none.
    func agentSelection() -> JSONValue {
        if meFocus != nil { return ["selected": nil, "note": "A row of the ME region's sub-tree is chosen, not a UEFI node."] }
        guard let tree, let focus, let node = tree.node(focus) else { return ["selected": nil] }
        return ["selected": UEFIAgentQueries.summary(of: node, in: tree)]
    }
}
