import AppKit
import Analytics
import HelpBook
import Localization
import MEFirmware
import MEATool
import MEPresentation
import MEReads
import PartCodec
import ToolModuleKit
import UEFIImage

/// The "ME Analyzer" instrument: run `MEFirmware`'s analysis over the open
/// file and show the result — on the first tab the MEA-style summary, on the
/// second the full structure the module decoded
/// (`Design/ME_ANALYZER_PANEL.md`).
///
/// The panel reads; the one thing it writes is Clear ME
/// (`MEACleaning`), asked for and confirmed. The analysis is
/// automatic — every show of the panel and every change of the content re-parses
/// — and each parse runs off the main actor behind an indeterminate bar, because
/// `MEFirmwareAnalyzer.analyze` reports no fractions of its own.
public enum MEAToolModule: ToolModule {
    // help: panel.me
    public static let identifier = "dev.maxik.tool.me-analyzer"
    public static let title = L("ME Analyzer")
    public static let helpTopic: HelpTopicID? = .toolME
    /// Two columns — a name and a compact second line (range/count) — plus the
    /// detail list below: the same room the UEFI tree takes.
    public static let preferredPanelWidth: CGFloat = 480

    /// The choice a session parked into the workspace, for one starting at
    /// the next launch.
    public static func restoredState(from data: Data) -> (any ToolSessionState)? {
        MEAParkedState.decoded(from: data)
    }

    @MainActor public static func makeSession(host: any ToolHost) -> any ToolSession {
        MEAToolSession(host: host)
    }

    /// The summary and the decoded structure — answered with the panel open
    /// or not (`MEAAgentQueries`, `Design/AGENT_PLAN.md`).
    public static var agentQueries: [ToolAgentQuery] { MEAAgentQueries.all }

    /// The panel's Clear ME and Unlock FD for an agent (`MEAAgentEdits`).
    public static var agentEdits: [ToolAgentEdit] { MEAAgentEdits.all }

    /// Two dumps' MFS and EFS files compared by what they hold
    /// (`MEAAgentFiles`).
    public static var agentComparisons: [ToolAgentComparison] { MEAAgentFiles.comparisons }

    /// Where a range of the ME region is in the decoded structure, for a byte
    /// comparison's runs.
    public static var agentLocator: ToolAgentLocator? { MEAAgentLocator.locator }
}

/// What a parked session hands back: the tab the user was on and the tree row
/// they were looking at. The analysis is worth doing again — it is the module's
/// whole job, and it is automatic — so only the two choices are kept
/// (`ToolSession.parkedState`).
///
/// The tab is kept by its name, not its place in the switch: the workspace
/// and a project outlive the app that wrote them, and a tab added between two
/// others moves every number after it. A workspace from before the names
/// numbered Summary 0 and Full Info 1, and is read that way.
struct MEAParkedState: PersistableToolSessionState {
    /// The tab's place in the switch, as the panel numbers it.
    var tabIndex: Int
    var focusPath: [Int]?

    init(tabIndex: Int, focusPath: [Int]?) {
        self.tabIndex = tabIndex
        self.focusPath = focusPath
    }

    /// The switch's tabs, in order, by the names they are kept under.
    static let tabNames = ["summary", "configuration", "fullInfo"]
    /// What the numbers a workspace kept before the names stand for now.
    private static let numberedTabs = [0, 2]

    private enum CodingKeys: String, CodingKey {
        case tab, focusPath
        /// The number a workspace kept before the names.
        case tabIndex
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        focusPath = try container.decodeIfPresent([Int].self, forKey: .focusPath)
        if let name = try container.decodeIfPresent(String.self, forKey: .tab) {
            tabIndex = Self.tabNames.firstIndex(of: name) ?? 0
        } else if let number = try container.decodeIfPresent(Int.self, forKey: .tabIndex),
                  Self.numberedTabs.indices.contains(number) {
            tabIndex = Self.numberedTabs[number]
        } else {
            tabIndex = 0
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let name = Self.tabNames.indices.contains(tabIndex) ? Self.tabNames[tabIndex] : Self.tabNames[0]
        try container.encode(name, forKey: .tab)
        try container.encodeIfPresent(focusPath, forKey: .focusPath)
    }
}

/// The running instrument: read the file off the main actor, run the engine's
/// analysis in the background, show the curated tree, publish the one zone for
/// the row in focus, and keep nothing else.
@MainActor public final class MEAToolSession: ToolSession {
    private let host: any ToolHost
    private let controller = MEAToolViewController()
    /// The one engine instance this session keeps: `MEFirmwareAnalyzer` holds
    /// the data source, whose in-memory single-flight cache of MEA.dat is what
    /// makes re-reading the same dump cheap.
    private let analyzer: MEFirmwareAnalyzer

    /// The presented tree of the last successful analysis — the outline's data.
    private var roots: [MEANode] = []

    /// Listening for a newer `MEA.dat`. Cancelled in `stop()`.
    private var databaseWatch: Task<Void, Never>?
    /// The analysis those roots were built from, kept so the one group the
    /// engine does not fill — the region's checksums — can be added to it
    /// later without a re-parse.
    private var analysis: FirmwareAnalysis?
    /// The in-flight checksum request, so selecting the row twice asks once.
    private var checksumsTask: Task<Void, Never>?
    /// The names an FTBL-mode volume's low-level files carry, once the table
    /// they come from has arrived. `.none` until then, and on every volume that
    /// names its own files (`MFSFileNames`).
    private var mfsNames: MFSFileNames = .none
    /// The names an EFS volume's files carry, from the same table. `.none`
    /// until it has arrived, and on a dump with no EFS partition
    /// (`EFSFileNames`).
    private var efsNames: EFSFileNames = .none
    /// What the files of an ID-keyed Configuration stream are called — the
    /// FITC partition's records, and a newer volume's own 6/7 streams. `.none`
    /// until the table has arrived (`ConfigRecordPaths`).
    private var configPaths: ConfigRecordPaths = .none
    /// The generation whose names have been asked for (`loadFileNames`). One
    /// ask per reading: an answer that leaves a volume unnamed — offline, a
    /// table that does not describe it — is the answer, and asking again at
    /// once re-showed the tree in a loop, taking a click's selection back
    /// before it landed. A new reading, or a database that arrives, asks again.
    private var namesAskedFor = -1
    /// The status line while a reading runs: the databases still downloading,
    /// then the analysis itself.
    private var readingStatus: MEAReadingStatus?
    /// What the analysis on screen was read without, while the reading with
    /// it is on the way (`MEAPending`).
    private var pending: MEAPending = .nothing
    /// The in-flight `FileTable.dat` request, so a re-present does not start a
    /// second one.
    private var fileTableTask: Task<Void, Never>?
    /// The user's selection as a tree path. Nil before a choice, and after a
    /// re-parse that lost the row.
    private var focusPath: [Int]?
    /// Which tab the panel is on (0 = Summary, 1 = Full Info).
    private var tabIndex = 0
    /// Which parse is the current one. A file edited twice in quick succession
    /// starts two, and the one that finishes second is not necessarily the one
    /// that read the newer bytes.
    private var generation = 0
    /// The generation the tree was last shown for (`show`).
    private var shownGeneration = -1

    /// Where the fresh firmware database comes from. A test installs its own so
    /// the suite does not reach GitHub — the same public seam as
    /// `FITToolSession.microcodeSource`, for the app-suite tests that live in
    /// another module and drive the session end to end.
    ///
    /// The storage is the shared reads' (`MEReads`), so this and the UEFI
    /// Structure's seam are one source and a test that installs one covers both
    /// panels. The name is kept because this is the one this module's tests and
    /// doc comments use.
    public static var dataSource: any MEADataSource {
        get { MEReads.dataSource }
        set { MEReads.dataSource = newValue }
    }

    /// Called on the main actor once a parse has landed and the panel has been
    /// shown. The analysis runs off the main actor, so a test that waited for it
    /// on the clock would be a test that fails on a busy machine.
    public var onDisplay: ((FirmwareAnalysis?) -> Void)?

    public init(host: any ToolHost) {
        self.host = host
        analyzer = MEFirmwareAnalyzer(data: Self.dataSource)
        controller.onSelect = { [weak self] path in self?.select(path) }
        controller.onWillChoose = { [weak self] in self?.host.noteNavigationStep() }
        controller.onTabChanged = { [weak self] tab in self?.selectTab(tab) }
        controller.onRetry = { [weak self] in self?.reparse() }
        controller.onClean = { [weak self] in self?.cleanRegion() }
        controller.onUnlock = { [weak self] in self?.unlockDescriptor() }
        controller.onOpen = { [weak self] path in self?.open(path) }
        // A copy is confirmed over the window rather than in the status row: it
        // is an answer about the whole panel, and the user is looking away from
        // the panel by then — at the place they are about to paste into. The
        // line is the panel's own button's words turned around, and the glyph is
        // that button's, so the plate is recognisably about the control that was
        // clicked (`ToolHost.showNotice`).
        controller.onSummaryCopied = { [weak self] in
            self?.host.showNotice(symbol: MEAToolViewController.copySummaryGlyph,
                                  lines: [L("Summary Copied")])
        }
        controller.onScreenshotCopied = { [weak self] in
            self?.host.showNotice(symbol: MEAToolViewController.copyScreenshotGlyph,
                                  lines: [L("Screenshot Copied")])
        }
    }

    public var viewController: NSViewController { controller }

    public func start() {
        watchTheDatabase()
        reparse()
    }

    /// `MEA.dat` is re-checked once a day, behind whatever is being read at the
    /// time — so an analysis can be finished against a database that has since
    /// been superseded. When a newer one lands, the reading is done again
    /// against it: the identification, the SKU, the known-bad hashes all come
    /// out of that file, and an answer from last week's copy is exactly what
    /// the check was for.
    private func watchTheDatabase() {
        guard databaseWatch == nil else { return }
        let source = Self.dataSource
        databaseWatch = Task { [weak self] in
            for await _ in await source.databaseChanges() {
                guard let self else { return }
                // The pane's cached analysis was read against the database that
                // has just been replaced, and the pane's own holder drops it —
                // that is the cache's rule now rather than this panel's errand,
                // so that it holds for every panel and not only for the one that
                // happened to be running. What is left here is this panel's own
                // work: an answer from the old file is exactly what the check was
                // for, so the reading is done again, against the new database.
                self.reparse(ignoringCache: true)
            }
        }
    }

    /// Any change is a reason to read again. The analysis is cheap to rebuild
    /// and expensive to keep in sync, so a re-parse is the honest answer to
    /// every edit — and the selection is kept by path, so it survives a
    /// re-parse of the same file and is dropped when the row is gone.
    ///
    /// A reload is another file, or this one replaced: nothing on screen
    /// describes it, so the panel goes back to how it opens — empty, waiting
    /// for the reading — rather than showing the old file's analysis until
    /// the new one lands.
    public func contentChanged(_ change: ToolContentChange) {
        reparse(forgettingShown: change == .reloaded)
    }

    public func stop() {
        endReadingStatus()
        databaseWatch?.cancel()
        databaseWatch = nil
        cleanCheck?.cancel()
        cleanCheck = nil
        fileTableTask?.cancel()
        fileTableTask = nil
    }

    public var parkedState: (any ToolSessionState)? {
        MEAParkedState(tabIndex: tabIndex, focusPath: focusPath)
    }

    public func restore(_ state: any ToolSessionState) {
        guard let state = state as? MEAParkedState else { return }
        tabIndex = state.tabIndex
        focusPath = state.focusPath
    }

    /// The row in focus, by its path, for the window's navigation history.
    public var navigationMark: AnyHashable? { focusPath.map(AnyHashable.init) }

    /// Back or Forward came to where the row at `mark` was in focus: it is
    /// chosen again and its zone drawn, without taking the dump anywhere.
    public func showNavigationMark(_ mark: AnyHashable) {
        guard let path = mark.base as? [Int], MEATree.node(at: path, in: roots) != nil else { return }
        focusPath = path
        show()
    }

    public func focusChoice() {
        controller.focusTree()
    }

    // MARK: - Reading

    /// The last analysis's own cache and the tool's shared UEFI tree, reached
    /// through the host: neither is on the base `ToolHost` seam (which stays
    /// format-agnostic), so a tool-module that wants them casts for it, the
    /// same way it would ask for anything else beyond the seam's base
    /// contract. Nil under a host that offers neither (a test double) — the
    /// module falls back to its original, self-contained behavior.
    private var treeProvider: (any UEFITreeProviding)? { host as? any UEFITreeProviding }
    private var analysisProvider: (any MEAAnalysisProviding)? { host as? any MEAAnalysisProviding }

    /// Read the file and the region it names, analyse it, and present the
    /// result.
    ///
    /// `ignoringCache` is for the one caller that knows the cache is wrong: a
    /// firmware database that has just been replaced makes every analysis made
    /// against the old one a description of a world that is gone, and this
    /// panel's answer has to come from the new one. The pane's own holder drops
    /// that analysis on the same event — this is not a consequence of that, it
    /// is this panel not depending on which of the two arrives first.
    ///
    /// `forgettingShown` clears what the panel shows — the summary, the tree,
    /// the selection — before the reading starts, for content the analysis
    /// on screen no longer describes.
    private func reparse(ignoringCache: Bool = false, forgettingShown: Bool = false) {
        // The shared tree already knows the ME region's bounds from the
        // descriptor — a cheap lookup, not a scan — whether or not the UEFI
        // tool-module has ever been opened on this file. Handing it to the
        // engine replaces MEFirmware's own whole-file `$FPT` search with a
        // read of just those bytes.
        let meRegion = treeProvider?.uefiTree()?.region(.me)
        let analysisProvider = self.analysisProvider
        if forgettingShown { forgetWhetherClean() }

        // A cached analysis survives a panel switch untouched: the pane's
        // holder only drops it when an edit actually lands inside the ME
        // region (`PaneUEFIState.invalidate`), so reactivating this
        // tool-module after using another one is instant rather than a
        // second full analysis of data nothing changed. Asked before the file
        // is touched at all: what another panel read is the point of the cache.
        if !ignoringCache, let cached = analysisProvider?.cachedMEAnalysis() {
            endReadingStatus()
            present(cached)
            // Announced on the next turn rather than from inside this call: a
            // caller that has only just asked for this session — `start()` runs
            // during activation — has had no chance to listen yet, and a cached
            // analysis would otherwise be the one reading it never hears about.
            Task { @MainActor [weak self] in self?.onDisplay?(cached) }
            return
        }

        let snapshot: any ToolContentReader
        do {
            snapshot = try host.snapshot()
        } catch {
            roots = []
            focusPath = nil
            controller.showSummary([])
            controller.showConfiguration([])
            controller.setPlaceholder(.failed)
            controller.say(L("Could not read the file: %1$@", error), asProblem: true)
            show()
            return
        }

        generation += 1
        let generation = self.generation
        // Whatever the last analysis was, and whatever was being computed for
        // it, belongs to bytes that are no longer the ones on screen.
        checksumsTask?.cancel()
        checksumsTask = nil
        fileTableTask?.cancel()
        fileTableTask = nil
        // The names belong to the volume they were looked up for; a re-parse
        // may be of another file, or of one whose volume has just been edited.
        mfsNames = .none
        efsNames = .none
        configPaths = .none
        analysis = nil
        forgetWhetherClean()
        pending = .nothing
        if forgettingShown {
            roots = []
            focusPath = nil
            controller.showSummary([])
            controller.showConfiguration([])
            controller.showRetry(false)
        }
        // Named, not just "Reading…": three panels can be the one on screen and
        // each reads something different, so the line says which this is —
        // and, while a database is downloading, which.
        endReadingStatus()
        readingStatus = MEAReadingStatus { [weak self] in self?.controller.say($0) }
        // The empty tab is the whole panel until the analysis lands, so it says
        // what is being waited for rather than promising a summary.
        controller.setPlaceholder(.waiting)
        controller.showBusy()
        if forgettingShown { show() }
        let analyzer = self.analyzer
        let source = Self.dataSource
        Task { [weak self] in
            // Read the way every panel reads the region (`MEReads.read`): a
            // first reading shown at once, its database-dependent rows saying
            // "Loading…", then the full one — through the pane's cache, so the
            // UEFI Structure opening the same region in the same moment reads
            // it once with this. A caller that knows the cache is wrong reads
            // past it: it would hand back the very analysis this re-reading
            // exists to replace.
            let result = await MEReads.read(
                snapshot, meRegion: meRegion, analyzer: analyzer, source: source,
                provider: ignoringCache ? nil : analysisProvider
            ) { [weak self] analysis, pending in
                // The bar and the line stay: the panel is still reading.
                // `onDisplay` waits for the reading that follows — it means the
                // panel shows the analysis, and this is not it yet.
                guard let self, self.generation == generation else { return }
                self.present(analysis, pending: pending)
            }
            guard let self, self.generation == generation else { return }
            self.controller.endBusy()
            self.endReadingStatus()
            switch result {
            case .success(let analysis):
                // The reading is over — the line returns to empty, as the other
                // panels' do after a successful parse.
                self.controller.say("")
                analysisProvider?.setCachedMEAnalysis(analysis, meRegion: meRegion)
                self.present(analysis)
                self.onDisplay?(analysis)
            case .failure(let error):
                self.roots = []
                self.focusPath = nil
                self.controller.showSummary([])
                self.controller.showConfiguration([])
                self.controller.setPlaceholder(.failed)
                self.controller.say(
                    MEReads.describe(error), asProblem: true)
                self.controller.showRetry(true)
                self.show()
                self.onDisplay?(nil)
            }
        }
    }

    /// The reading is over, or another has taken its place: the status line is
    /// no longer this reading's to keep.
    private func endReadingStatus() {
        readingStatus?.stop()
        readingStatus = nil
    }

    /// A successful analysis lands here: present the summary and the curated
    /// tree and show them, keeping whatever selection still resolves after the
    /// re-parse.
    ///
    /// `pending` is what it was read without; a first reading is shown with it,
    /// and the reading that follows with `.none`.
    private func present(_ analysis: FirmwareAnalysis, pending: MEAPending = .nothing) {
        self.analysis = analysis
        self.pending = pending
        roots = MEACurator.present(analysis, mfsNames: mfsNames, efsNames: efsNames,
                                   configPaths: configPaths, pending: pending, in: Localization.appLanguage)
        if let path = focusPath, MEATree.node(at: path, in: roots) == nil {
            focusPath = nil
        }
        controller.showRetry(false)
        // An analysis has landed — fresh or out of the cache — so nothing is
        // being waited for. If the summary is still empty it is because this
        // file has no ME firmware, which is what the empty tab now says.
        controller.setPlaceholder(.empty)
        controller.showSummary(MEASummary.build(analysis, pending: pending))
        controller.showConfiguration(MEAConfiguration.build(analysis, in: Localization.appLanguage),
                                     isOEMMissing: analysis.isOEMConfigurationMissing == true,
                                     isIntelForeign: analysis.isIntelConfigurationForeign == true,
                                     untriedMajor: MEAConfiguration.untriedMajor(analysis))
        show()
        checkWhetherClean()
        loadFileNames()
    }

    /// Names the files of an FTBL-mode MFS volume (§ CSME 15/16), of the EFS
    /// volume beside it, and of the ID-keyed Configuration records either
    /// carries.
    ///
    /// Neither carries names at all: an MFS volume's FAT chains are numbered,
    /// an EFS volume's pages are one flat byte area, and both get their paths
    /// out of upstream's `FileTable.dat` — keyed by the platform and dictionary
    /// the *MFS* volume header names, which is why one fetch serves both. So
    /// this is the one reading the panel does *after* the analysis — like the
    /// checksums group, and for the same reason: it costs a fetch, and most
    /// dumps never need it (a legacy volume names its own files through the
    /// home directory).
    ///
    /// Silent on failure. Offline, rate-limited, or a table that does not
    /// describe this volume all leave the rows reading `File 63`, which is what
    /// the flash says about them — a panel that complained here would be
    /// reporting on an errand of its own, and the file inventory is complete
    /// without it.
    private func loadFileNames() {
        guard let analysis, fileTableTask == nil, namesAskedFor != generation else { return }
        let volume = analysis.mfsVolume
        let wantsMFS = volume?.usesFTBL == true && volume?.files.isEmpty == false
            && mfsNames.resolution == nil
        let wantsEFS = analysis.efsVolume != nil && efsNames.resolution == nil
        let configIDs = MEReads.configurationIDs(analysis)
        let wantsConfig = !configIDs.isEmpty && configPaths.resolution == nil
        guard wantsMFS || wantsEFS || wantsConfig else { return }
        let generation = self.generation
        namesAskedFor = generation
        fileTableTask = Task { [weak self] in
            let names = await MEReads.fileNames(
                mfs: wantsMFS ? volume : nil,
                efs: wantsEFS ? analysis.efsVolume : nil,
                configIDs: wantsConfig ? configIDs : [],
                platform: volume?.ftblPlatform ?? -1,
                dictionary: volume?.ftblDictionary ?? -1)
            guard let self, self.generation == generation else { return }
            self.fileTableTask = nil
            guard let names, let analysis = self.analysis else { return }
            self.mfsNames = names.mfs ?? self.mfsNames
            self.efsNames = names.efs ?? self.efsNames
            self.configPaths = names.config ?? self.configPaths
            // Re-presenting rebuilds the rows with the names in them; the
            // selection is kept by path, so the row the reader is looking at
            // stays where it is and simply gains its name.
            self.present(analysis, pending: self.pending)
            // The panel is showing this analysis — named now — which is what
            // `onDisplay` means, and the seam a test waits on.
            self.onDisplay?(analysis)
        }
    }

    /// Everything the panel shows, in one call.
    private func show() {
        let focus = focusPath.flatMap { MEATree.node(at: $0, in: roots) }
        // Another analysis — another file, a new reading — opens its rows
        // afresh; the same one shown again keeps what the reader opened.
        let freshTree = shownGeneration != generation
        shownGeneration = generation
        controller.show(roots: roots, focusPath: focusPath, tab: tabIndex, freshTree: freshTree)
        showClean()
        host.publish(focus.map(MEAZones.build) ?? .empty)
    }

    // MARK: - What the panel asks for

    /// The user picked a row in the tree. Revealing is what moves the outline in
    /// the dump: a row that stands for bytes scrolls the dump to them.
    private func select(_ path: [Int]?) {
        focusPath = path
        if let node = path.flatMap({ MEATree.node(at: $0, in: roots) }),
           let range = node.range {
            host.reveal(range, select: false)
        }
        // The reader's own pick: the row is selected already, and the tree is
        // not shown again under it — only the detail and the zones follow.
        controller.showFocus(path)
        host.publish(path.flatMap { MEATree.node(at: $0, in: roots) }.map(MEAZones.build) ?? .empty)
        // Looking at the checksums row is what asks for the checksums: the
        // engine leaves them out of a parse because they are three passes over
        // the whole region, and until now nothing was going to read them.
        if let path, path == MEACurator.checksumsPath(in: roots) {
            loadChecksums()
        }
    }

    /// Opens a row in a fragment panel: a copy of its bytes, or an MFS or EFS
    /// file gathered from its chunks (`MEAParts`). A row without bytes opens
    /// nothing.
    ///
    /// Public because a double-click cannot be simulated — the level the app's
    /// tests drive.
    // help: panel.me.open
    public func open(_ path: [Int]) {
        guard let node = MEATree.node(at: path, in: roots), let part = MEAParts.open(node) else { return }
        host.openPart(named: part.name, linkedTo: part.source, codec: part.codec)
    }

    /// Compute the region's digests off the main actor and put them into the
    /// analysis the panel is showing. The bytes are read again rather than kept
    /// alive between parses — this path runs once per file, if at all, and a
    /// retained region would cost every open dump the memory for a row most
    /// readers never open.
    private func loadChecksums() {
        guard let analysis, analysis.checksums == nil, checksumsTask == nil,
              let snapshot = try? host.snapshot() else { return }
        let meRegion = treeProvider?.uefiTree()?.region(.me)
        let analysisProvider = self.analysisProvider
        let generation = self.generation
        checksumsTask = Task { [weak self] in
            let checksums = await MEReads.checksums(snapshot, meRegion: meRegion)
            guard let self, self.generation == generation else { return }
            self.checksumsTask = nil
            // The cache is read here rather than taken from this session's own
            // snapshot: the other panel may have put a fuller analysis there
            // while the digests were being computed, and writing this session's
            // copy back would undo it. Nothing awaits between this read and the
            // write below, so on the main actor the two are one step.
            guard let current = analysisProvider?.cachedMEAnalysis() ?? self.analysis,
                  current.checksums == nil else { return }
            var updated = current
            updated.checksums = checksums
            analysisProvider?.setCachedMEAnalysis(updated, meRegion: meRegion)
            // Re-presenting rebuilds the rows from the fuller analysis; the
            // selection is kept by path, so the row the reader is looking at
            // stays where it is and simply fills in.
            self.present(updated)
            // The panel is showing this analysis, which is what `onDisplay`
            // means — and it is the seam a test waits on instead of the clock.
            self.onDisplay?(updated)
        }
    }

    // MARK: - Cleaning

    /// A cleaning or an unlocking is being worked out or confirmed.
    private var isCleaning = false
    private var cleaningTask: Task<Void, Never>?
    /// Whether the region on screen is clean already. Nil until it is known.
    private var regionIsClean: Bool?
    private var cleanCheck: Task<Void, Never>?
    /// Whether the descriptor can be unlocked. Nil until it is known.
    private var unlockAvailability: MEADescriptorUnlock.Availability?

    private var canBeCleaned: Bool {
        analysis.map { $0.family == .csme && $0.version.major >= 11 } ?? false
    }

    /// How a Clear ME or an Unlock FD begun by the user ended, for the usage
    /// statistics (`Design/ANALYTICS.md`).
    private enum EditResult: String {
        case done, cancelled
        /// The dialog said why it cannot be done.
        case refused
        /// Agreed to, and not written.
        case failed
    }

    private func record(_ action: String, _ result: EditResult) {
        Analytics.shared.record(tool: MEAToolModule.identifier, action, option: result.rawValue)
    }

    private func showClean() {
        controller.showClean(offered: canBeCleaned, isClean: regionIsClean == true,
                             enabled: regionIsClean == false && !host.isReadOnly && !isCleaning)
        controller.showUnlock(canBeCleaned ? unlockAvailability : nil,
                              enabled: unlockAvailability == .available && !host.isReadOnly && !isCleaning)
    }

    /// The bytes are others: what was known of them is dropped.
    private func forgetWhetherClean() {
        cleanCheck?.cancel()
        cleanCheck = nil
        regionIsClean = nil
        unlockAvailability = nil
    }

    private func checkWhetherClean() {
        guard canBeCleaned, regionIsClean == nil, cleanCheck == nil,
              let snapshot = try? host.snapshot() else { return }
        let meRegion = treeProvider?.uefiTree()?.region(.me)
        cleanCheck = Task { [weak self] in
            async let unlock = MEADescriptorUnlock.availability(snapshot, meRegion: meRegion)
            let isClean = await MEACleaning.isClean(snapshot, meRegion: meRegion)
            let availability = await unlock
            guard !Task.isCancelled, let self else { return }
            self.cleanCheck = nil
            self.regionIsClean = isClean
            self.unlockAvailability = availability
            self.showClean()
        }
    }

    /// Works out the region's factory state, asks, and writes it as one step
    /// to undo — or says why it cannot be done. One sheet shows all of it, and
    /// takes a file with the OEM settings where they are lost.
    // help: panel.me.clean
    private func cleanRegion() {
        guard !isCleaning, !host.isReadOnly, let window = controller.view.window,
              let major = analysis?.version.major, let snapshot = try? host.snapshot() else { return }
        let meRegion = treeProvider?.uefiTree()?.region(.me)
        let version = host.contentVersion
        let source = Self.dataSource
        isCleaning = true
        showClean()

        let sheet = MEACleaningSheet(MEACleaningWizard(major: major, manufacturing: analysis?.manufacturingState),
                                     room: MEACleaningSheet.room(over: window))
        sheet.onEnd = { [weak self, weak sheet] plan in
            if plan == nil {
                self?.record("clean_result", sheet?.wizard.isRefused == true ? .refused : .cancelled)
            }
            // The sheet holds itself through these two while it is up.
            sheet?.onChooseFile = {}
            sheet?.onEnd = { _ in }
            self?.cleaningTask?.cancel()
            self?.cleaningTask = nil
            self?.finishCleaning(plan, workedOutFor: version)
        }
        sheet.onChooseFile = { [weak self] in
            self?.chooseSettingsFile(for: sheet, snapshot: snapshot, meRegion: meRegion, major: major)
        }
        sheet.present(on: window)
        cleaningTask = Task {
            async let firmware = MEACleaning.version(snapshot, meRegion: meRegion)
            let result: Result<MEACleaning.Plan, any Error>
            do {
                result = .success(try await MEACleaning.plan(
                    snapshot, meRegion: meRegion, major: major, source: source
                ) { step in
                    // The main queue keeps the steps in the order they are told.
                    DispatchQueue.main.async { MainActor.assumeIsolated { sheet.update { $0.show(step) } } }
                })
            } catch {
                result = .failure(error)
            }
            let own = await firmware
            guard !Task.isCancelled else { return }
            sheet.update { $0.finish(result, version: own) }
        }
    }

    /// Takes a file that may have the settings the region lost, and works the
    /// cleaning out with it. The file is only read.
    private func chooseSettingsFile(for sheet: MEACleaningSheet, snapshot: any ToolContentReader,
                                    meRegion: Range<UInt64>?, major: Int) {
        Task { [weak self] in
            // Any name: dumps and vendors' images end in anything.
            guard let file = await self?.host.requestFile(kinds: []), let self, self.isCleaning,
                  sheet.window.sheetParent != nil else { return }
            self.cleaningTask?.cancel()
            let isIntel = sheet.wizard.page == .intel, intelSource = isIntel ? nil : sheet.wizard.intelFile?.source
            Analytics.shared.record(tool: MEAToolModule.identifier, "clean_choose_file", option: isIntel ? "intel" : "oem")
            sheet.update { $0.choose(.init(name: file.name, isIntel: isIntel)) }
            self.cleaningTask = Task {
                var chosen = MEACleaningWizard.Chosen(name: file.name, isIntel: isIntel)
                do {
                    let given = try await Task.detached(priority: .userInitiated) {
                        try OEMSettingsSource(Data(file.bytes))
                    }.value
                    chosen.version = given.version
                    chosen.source = given
                    chosen.result = .success(try await MEACleaning.plan(
                        snapshot, meRegion: meRegion, major: major, source: Self.dataSource,
                        given: isIntel ? nil : given, intelSource: isIntel ? given : intelSource) { _ in })
                } catch {
                    chosen.result = .failure(error)
                }
                guard !Task.isCancelled else { return }
                let read = chosen
                // The reader may have settled for the other way meanwhile.
                sheet.update { $0.finishReading(read) }
            }
        }
    }

    private func finishCleaning(_ plan: MEACleaning.Plan?, workedOutFor version: AnyHashable?) {
        isCleaning = false
        showClean()
        guard let plan else { return }
        // The bytes were worked out for the content as it was: over anything
        // else they would be a mixture of two files.
        guard host.contentVersion == version else {
            record("clean_result", .failed)
            host.report(title: L("The ME region was not changed"),
                        message: L("The file was changed in the meantime. Try again."), isProblem: true)
            return
        }
        do {
            try host.apply(ToolTransaction(name: L("Clear ME"), writes: plan.writes))
            record("clean_result", .done)
            host.showNotice(symbol: MEAToolViewController.cleanGlyph,
                            lines: [L("ME Region Cleaned"), L("The change can be undone.")])
        } catch {
            record("clean_result", .failed)
            host.report(title: L("The ME region was not changed"),
                        message: L("Could not write: %1$@", error), isProblem: true)
        }
    }

    // MARK: - Unlocking the descriptor

    /// Works out the open rights and the setting without the order for End of
    /// Manufacturing, asks, and writes both as one step to undo.
    // help: panel.me.unlock
    private func unlockDescriptor() {
        guard !isCleaning, !host.isReadOnly, let window = controller.view.window,
              let snapshot = try? host.snapshot() else { return }
        let meRegion = treeProvider?.uefiTree()?.region(.me)
        let version = host.contentVersion
        isCleaning = true
        showClean()
        cleaningTask = Task { [weak self] in
            // Quick enough to need no steps: the dialog opens with the question.
            let dialog: MEACleaningAlert
            var plan: MEADescriptorUnlock.Plan?
            do {
                let ready = try await MEADescriptorUnlock.plan(snapshot, meRegion: meRegion)
                guard let self else { return }
                plan = ready
                dialog = MEACleaningAlert(asking: MEADescriptorUnlock.confirmation(ready.outcome, analysis: self.analysis))
            } catch {
                dialog = MEACleaningAlert(refusing: (error as? DescriptorUnlocker.Refusal).map {
                    MEADescriptorUnlock.explanation($0).text(in: Localization.appLanguage)
                }
                    ?? L("Could not read the file: %1$@", error))
            }
            dialog.present(on: window) { agreed in
                self?.cleaningTask = nil
                if plan == nil || !agreed { self?.record("unlock_result", plan == nil ? .refused : .cancelled) }
                self?.finishUnlocking(agreed ? plan : nil, workedOutFor: version)
            }
        }
    }

    private func finishUnlocking(_ plan: MEADescriptorUnlock.Plan?, workedOutFor version: AnyHashable?) {
        isCleaning = false
        showClean()
        guard let plan else { return }
        guard host.contentVersion == version else {
            record("unlock_result", .failed)
            host.report(title: L("The flash descriptor was not changed"),
                        message: L("The file was changed in the meantime. Try again."), isProblem: true)
            return
        }
        do {
            try host.apply(ToolTransaction(name: L("Unlock FD"), writes: plan.writes))
            record("unlock_result", .done)
            showUnlocked(plan.outcome)
        } catch {
            record("unlock_result", .failed)
            host.report(title: L("The flash descriptor was not changed"),
                        message: L("Could not write: %1$@", error), isProblem: true)
        }
    }

    /// What has changed, with the rights read back from the file.
    private func showUnlocked(_ outcome: DescriptorUnlocker.Outcome) {
        guard let window = controller.view.window else {
            host.showNotice(symbol: "lock.open", lines: [L("Flash Descriptor Unlocked"), L("The change can be undone.")])
            return
        }
        let length = min(UInt64(DescriptorUnlocker.descriptorLength), host.contentSize)
        let descriptor = (try? host.read(0..<length)).flatMap { DescriptorInfo.read(at: 0, in: ImageReader($0)) }
        let host = host
        MEAUnlockedAlert.make(outcome, descriptor: descriptor).beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            // This session ends with the switch, and the large view needs the
            // window without its sheet.
            DispatchQueue.main.async { host.showInStructure(at: 0) }
        }
    }

    /// The user changed tab. Purely a choice of what to look at — the analysis
    /// is independent of it — but it is what a parked session hands back.
    private func selectTab(_ tab: Int) {
        tabIndex = tab
    }

    /// The user picked one of our zones in the dump. The bytes are already
    /// selected; what is left is to bring the row it stands for to the front —
    /// which is the half only this side knows how to do.
    public func zoneSelected(_ id: Zone.ID) {
        let path = id.split(separator: "/").compactMap { Int($0) }
        guard !path.isEmpty, MEATree.node(at: path, in: roots) != nil else { return }
        focusPath = path
        show()
    }
}
