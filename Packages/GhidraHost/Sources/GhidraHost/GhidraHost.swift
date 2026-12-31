import CodeAnalysis
import Foundation
import PlatformKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The owners of the modules' kept projects, hosted: started on demand,
/// called over loopback, written to under one lease per module, published
/// into a store (`Design/SERVER_PLAN.md` §6).
///
/// A client writes a module it has taken into work (`GhidraHost+Leases.swift`):
/// one holder at a time, from the take to the give-back. The owner's own
/// lease token stays inside the host; a client never sees one (§7.3).
public actor GhidraHost {
    public struct Configuration: Sendable {
        public var projectsRoot: URL
        /// Nil: `GhidraInstall.find`'s choice.
        public var ghidraHome: URL?
        public var sources: OwnerSources
        /// Seconds without a call before an owner saves and exits; 0 never.
        public var idle: Int
        /// The most owners that run at once (TOOL_CONTRACTS M10).
        public var maxOwners: Int = 4
        /// Who holds the leases the host takes, as the owner logs them.
        public var holder: String
        public var startTimeout: TimeInterval
        /// Where the modules in work are kept across restarts; nil keeps them
        /// in memory only.
        public var leasesFile: URL?
        /// Where the extracts of the stored analyses are kept (M14); nil keeps
        /// them in a folder of the projects' root.
        public var extracts: URL?
        /// Agents' reports about the tools, the review board and the type
        /// proposals; nil keeps none.
        public var books: ReviewBooks?
        /// The pinned tag's library sources an EDK2 plate's `Evidence:` line is
        /// checked against at publish; fetched there once when missing. Nil
        /// checks nothing.
        public var edk2Sources: URL?
        /// Where publishes and leases are written down for the console's
        /// Activity page (`ActivityLog`); nil writes nothing.
        public var events: ActivityLog?
        /// The server's log.
        public var log: @Sendable (String) -> Void
        /// The EC register and interrupt maps the EC pass labels from
        /// (`Skills/ghidra-ec/reference`); nil labels no register.
        public var ecReference: URL? = ReviewKit.resolvedSkills()
            .appendingPathComponent("ghidra-ec/reference", isDirectory: true)

        public init(projectsRoot: URL = GhidraHost.defaultProjectsRoot, ghidraHome: URL? = nil,
                    sources: OwnerSources = .checkout, idle: Int = 1800,
                    holder: String = "\(NSUserName()) via byteripper-server",
                    startTimeout: TimeInterval = 300, leasesFile: URL? = nil, extracts: URL? = nil, books: ReviewBooks? = nil,
                    edk2Sources: URL? = UEFITypes.Paths(root: UEFITypes.cacheRoot).edk2Library,
                    events: ActivityLog? = nil,
                    log: @escaping @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }) {
            self.projectsRoot = projectsRoot
            self.ghidraHome = ghidraHome
            self.sources = sources
            self.idle = idle
            self.holder = holder
            self.startTimeout = startTimeout
            self.leasesFile = leasesFile
            self.extracts = extracts
            self.books = books
            self.edk2Sources = edk2Sources
            self.events = events
            self.log = log
        }
    }

    public static var defaultProjectsRoot: URL {
        CodeAnalysisPaths.defaultRoot.deletingLastPathComponent()
            .appendingPathComponent("GhidraProjects", isDirectory: true)
    }

    /// What a publish stored, and the review types another review defines
    /// differently, which stayed in this program (§6.5) — with the module
    /// that wrote the shared copy of each, where the archive's sidecar knows it.
    /// A link in a comment or the description that still shows a default name
    /// after its target was renamed.
    public struct StaleLink: Codable, Equatable, Sendable {
        /// The comment's address, or `description`.
        public var at: String
        public var kind: String
        public var text: String
        public var target: String
        public var name: String
    }

    /// A part of a publish that could not be done, named: the revision is
    /// stored, and the next publish does it.
    public struct PublishWarning: Codable, Equatable, Sendable {
        public enum Code: String, Codable, Sendable {
            /// The module's links could not be settled with the registry.
            case librarySettle = "library_settle"
            /// An entry's equates or the bytes it reads could not be recorded.
            case libraryFacts = "library_facts"
            /// The project could not be told of its functions' entries.
            case libraryMarks = "library_marks"
            /// The review's types could not be merged into the shared archive.
            case typesMerge = "types_merge"
            /// The types taken from the shared archive could not be brought to its version.
            case typesRefresh = "types_refresh"
            /// A held type's newer version would bring another board's type (TOOL_CONTRACTS §16.1 L7).
            case otherBoard = "other_board"
            /// A type of another library was left made of a board's (L7).
            case boardMember = "board_member"
            /// An entry the registry holds names a board's type (§7.6).
            case boardType = "board_type"
            /// The kept project could not be packed into the store.
            case projectKept = "project_kept"
        }

        public var code: Code
        public var text: String

        public init(_ code: Code, _ text: String) {
            self.code = code
            self.text = text
        }
    }

    public struct Publication: Sendable {
        public var manifest: AnalysisManifest
        public var typeConflicts: [String]
        /// The shared types this publish replaced with its own.
        public var typeConflictsTaken: [String]
        public var typeConflictOrigins: [String: String]
        /// What the library registry made of this module's library functions
        /// reviewed to the bar; nil when the publish offered it nothing.
        public var library: LibraryWriteResult?
        /// Links whose text is a default name while the target has a real one.
        public var staleLinks: [StaleLink]
        /// The shared types' version this publish made, when its types changed the archive.
        public var typesVersion: Int?
        /// The shared types this publish replaced without a vote: its module
        /// wrote them and no other module of its size holds them.
        public var typesTakenAsOrigin: [String] = []
        /// Writes that came after the publish read the program (§8.6).
        public var unpublishedWrites: Int?
        /// The types the module took from the shared archive that this publish
        /// brought to the archive's version first (TOOL_CONTRACTS §16.1 L3).
        public var typesRefreshed: [TakenRefreshed] = []
        /// What came along with them, or with an adopted type (§16.1 L7).
        public var typesCameAlong: [CameAlong] = []
        /// Held types that had a name of Ghidra's, under their own again (L3).
        public var typesRenamed: [RenamedType] = []
        public var typesSetAside: [SetAsideType] = []
        /// Taken types the archive no longer holds: the review's own again.
        public var typesReturned: [String] = []
        /// L5: own types the archive holds as another module's, taken.
        public var typesAdopted: [String] = []
        /// L2, L5: types this module wrote, held from this publish on.
        public var typesHeld: [String] = []
        /// L3: returned types withdrawn as a library's, with the type each is.
        public var typesReturnedAs: [String: String] = [:]
        /// L5: the migration proposal that kept the module's own versions.
        public var typeMigration: String?
        /// The registry entries this publish replaced without a vote: its
        /// module wrote them and no other module of its size holds them.
        public var libraryTakenAsOrigin: [String] = []
        /// Entries whose body this module's edit only its C shows, kept in the
        /// module because other modules hold them.
        public var libraryKeptInModule: [String] = []
        /// The functions this publish linked to their registry entries in the
        /// project, before it exported it.
        public var libraryLinked: [LibraryLinked] = []
        /// The functions whose link this publish took off, because the facts refute it.
        public var libraryUnlinked: [LibraryUnlinked] = []
        /// The kept project the store holds for this revision now.
        public var project: ProjectRecord?
        /// What did not go as it should: the revision is stored either way.
        public var warnings: [PublishWarning] = []
        /// What of this publish is still to be done in the project: the
        /// revision is stored, and the module's next call goes on with it.
        public var unfinished: UnfinishedPublish?
        /// EDK2 functions offered whose plate's citation of the pinned tag
        /// does not hold: a warning, the publish is stored either way.
        public var evidence: [EvidenceWarning] = []
        /// Why the citations could not be checked, when they could not.
        public var evidenceUnchecked: String?
        /// How many offered EDK2 functions had their citation checked: with no
        /// `evidence`, every one of them held.
        public var evidenceChecked = 0

        public init(manifest: AnalysisManifest, typeConflicts: [String], typeConflictsTaken: [String] = [],
                    typeConflictOrigins: [String: String] = [:], library: LibraryWriteResult? = nil,
                    staleLinks: [StaleLink] = []) {
            self.manifest = manifest
            self.typeConflicts = typeConflicts
            self.typeConflictsTaken = typeConflictsTaken
            self.typeConflictOrigins = typeConflictOrigins
            self.library = library
            self.staleLinks = staleLinks
        }
    }

    /// What a publish carries beyond the review. A publish never replaces a
    /// shared type or a registry entry: only an agreed proposal does, applied
    /// by the module's next publish.
    public struct PublishOptions: Equatable, Sendable {
        /// Why this review adds to each entry it moves, by id: kept in the
        /// entry's history.
        public var entryReasons: [String: String]

        public init(entryReasons: [String: String] = [:]) {
            self.entryReasons = entryReasons
        }
    }

    /// A tagged library function the registry did not take, and why.
    public struct LibraryShortfall: Codable, Equatable, Sendable {
        public var address: String
        public var name: String
        public var kind: String
        /// `name`, `plate`, `comments`, `params`, `locals`, `no_body` — a
        /// thunk or an external function, which has no body to offer — or
        /// `undecoded <address>`, a jump into bytes that are not decoded.
        public var gaps: [String]
    }

    public struct Summary: Codable, Equatable, Sendable {
        public var module: String
        public var name: String
        public var running: Bool
        public var reviewed: Bool
        public var published: ProjectState.Published?
        /// Whether the module is in work, by whom and since when.
        public var leased: Bool
        public var holder: String?
        public var since: String?
        /// A lease an administrator closed, until its holder takes the module again.
        public var closed: LeaseEnd?
        /// What an earlier owner of this project ended without saving, as the
        /// next open wrote it down. Absent when nothing was.
        public var writesLost: String?
        /// Where the module's review stands on the review board: "open" (a
        /// remark is still to be dealt with), "settled" (none is, not yet
        /// closed), "closed" (a verifier closed it), or absent: no ticket.
        public var review: String?
        public var openRemarks: Int?

        enum CodingKeys: String, CodingKey {
            case module, name, running, reviewed, published, leased, holder, since, closed, review
            case writesLost = "writes_lost"
            case openRemarks = "open_remarks"
        }
    }

    public let configuration: Configuration
    let store: ContentStore
    /// The store, or the draft of the publish this call is part of.
    nonisolated var writer: AnalysisWriter { Self.draft ?? store }
    private var install: GhidraInstall?
    /// The owners' own lease tokens: the host writes to an owner under one.
    /// Who may write at all is the work lease (`leaseBook`).
    var leases: [SHA256Digest: String] = [:]
    /// The modules in work and the leases closed (`GhidraHost+Leases.swift`).
    var leaseBook: LeaseBook
    /// The document each module was made from, read once: it never changes
    /// while the project is there (`moduleSources`).
    var sourceDocuments: [String: String?] = [:]
    var leaseWaiters: [SHA256Digest: [UUID: CheckedContinuation<Void, Never>]] = [:]
    /// What a publish would store when a module's lease was taken, for a done to
    /// compare: a write can count and change nothing, as a signature written
    /// again does, and a new exporter's artifact is no reason for a revision.
    /// It holds while the owner's count of changes stands where it was, so a run
    /// of refused writes, each giving its lease back, pays for one export.
    /// The retype run (`GhidraHost+Retype`): its rows so far, and whether it
    /// is still going.
    var retypeRows: [RetypeRow] = []
    var retypeRunning = false
    /// The republish job (`GhidraHost+Republish`): its rows so far, whether
    /// it is going, and whether it was asked to stop after the module in hand.
    /// What the last publish of each module did for L5 (TOOL_CONTRACTS §16.1),
    /// for the republish job's line, refused or not.
    var lastTakenRefresh: [SHA256Digest: (adopted: [String], migration: String?)] = [:]
    /// When each owner this host started was last asked for (M10).
    var ownerUsed: [SHA256Digest: Date] = [:]
    /// The boards each running owner was last told its module is of.
    var boardsTold: [SHA256Digest: (owner: OwnerRecord, boards: Set<String>)] = [:]
    /// Calls going through each module's owner now (M10).
    var inFlight: [SHA256Digest: Int] = [:]
    /// Owners being stopped to make room: a call for one waits, then starts anew.
    var stopping: Set<SHA256Digest> = []
    /// Owners given room that are still starting: the next decision counts them.
    var roomTaken: Set<SHA256Digest> = []
    /// When each owner was started, for the minute it takes its memory in.
    var ownerStarted: [SHA256Digest: Date] = [:]
    /// What the Ghidra processes may take; the configuration's until the
    /// server sets it.
    lazy var resources = Resources(maxOwners: configuration.maxOwners, idle: configuration.idle)
    /// What the server may still take, in bytes; a test's in place of the system's.
    var availableMemory: @Sendable () -> UInt64? = { Platform.memory()?.available }
    /// Each published module's state as the catalogue shows it, read once
    /// and kept by every publish (`GhidraHost+Catalog`).
    var catalogStates: [SHA256Digest: CatalogStateRead] = [:]
    /// The translations' records and the English descriptions' sections, as
    /// the list last read them (`GhidraHost+Translations.swift`).
    var translationReads: [SHA256Digest: TranslationRead] = [:]
    var translationsUnreadable: Set<SHA256Digest> = []
    var englishOutlines: [SHA256Digest: EnglishOutline] = [:]
    /// Dumps a composition differing from the kept one was sent for, until
    /// the next create from them says so (`bad_composition`).
    var catalogCompositionNotes: Set<SHA256Digest> = []
    /// The dumps the server holds, as it last said (CATALOG C4).
    var catalogHeld: Set<SHA256Digest> = []
    /// The walk's index: a module's identity to the held dumps it was found
    /// in, with whether it is an EC image and one cut from a BIOS (C4, C5).
    var catalogIndex: [SHA256Digest: [SHA256Digest: CatalogFound]] = [:]
    var republishRows: [RepublishRow] = []
    var republishRunning = false
    var republishStopAsked = false
    var republishTotal = 0
    /// A test's: EC modules are made as a build before 866 made them — no
    /// flash references past the extent, no `refs_past_extent` in the facts,
    /// the register and IRQ maps without their IT8227E overlays —
    /// for `ecReapply` to add and refresh them.
    var ecCreatesAsBefore866 = false
    func setECCreatesAsBefore866(_ value: Bool) { ecCreatesAsBefore866 = value }
    /// Writes begun and writes still running, per module: a done's answers come
    /// over several awaits, and a write can land between them.
    private var writesBegun: [SHA256Digest: Int] = [:]
    var writesRunning: [SHA256Digest: Int] = [:]
    /// Modules being read for a publish: their writes wait (`holdingWrites`),
    /// as long as a client waits for an answer.
    var held: Set<SHA256Digest> = []
    /// The owner each running publish reads from: it is not stopped or
    /// replaced under the publish, whatever is thought of it meanwhile.
    var publishingOwners: [SHA256Digest: pid_t] = [:]
    var holdPatience: TimeInterval = 30
    /// How long a step that failed is left alone, so the module's reads do not
    /// each wait for it to fail again: `state` and before, and the packed copy.
    var retryPause: (steps: TimeInterval, project: TimeInterval) = (5, 120)
    func setRetryPause(steps: TimeInterval, project: TimeInterval) { retryPause = (steps, project) }
    func setHoldPatience(_ seconds: TimeInterval) { holdPatience = seconds }
    /// Called at a done's two windows, for the tests that land a write in them.
    private var releaseStep: (@Sendable (ReleaseStep) async -> Void)?
    enum ReleaseStep { case compared, published }
    /// Called between a publish's plan and its commit, for the tests that move
    /// the store there.
    var planned: (@Sendable () async throws -> Void)?
    func setPlanned(_ step: (@Sendable () async throws -> Void)?) { planned = step }
    func setReleaseStep(_ step: (@Sendable (ReleaseStep) async -> Void)?) { releaseStep = step }
    var starting: [SHA256Digest: Task<OwnerRecord, Error>] = [:]
    /// Modules being made: a second create of one, and any call for it, waits
    /// for the first; every other call goes on (M13).
    var creating: [SHA256Digest: ModuleMaking] = [:]
    /// The creates waiting for each module being made, and a failure none of
    /// them was there to hear: the next create's answer (M13).
    var createsWaiting: [SHA256Digest: Int] = [:]
    var unheardFailures: [SHA256Digest: Error] = [:]
    /// The owners that said they hold unpublished writes, by process and last
    /// use: true until a call goes through one, so it is not asked again. A
    /// question puts off the idle exit that would free its place.
    var ownersWithWrites: [SHA256Digest: (pid: pid_t, used: Date)] = [:]
    /// How often each owner was asked whether it is free, and a test's
    /// answers in place of theirs.
    var ownersAsked: [SHA256Digest: Int] = [:]
    var ownerAnswers: (@Sendable (SHA256Digest) -> OwnerAnswer)?
    /// What the first analysis in line waits for, when no owner has room.
    var analysisWaitsFor: OwnerShortage?
    /// The analyses of new modules, first the one that runs, then those
    /// waiting for it: one at a time (M13).
    var analysisLine: [UUID] = []
    /// How long an agent's call waits for a module being made before it is
    /// told `busy`: below the 60 s an MCP client gives a call.
    public private(set) var makingPatience: TimeInterval = 40
    func setMakingPatience(_ seconds: TimeInterval) { makingPatience = seconds }
    /// How long a client's publish, dry run or done waits for its work (P16).
    public private(set) var publishPatience: TimeInterval = 40
    func setPublishPatience(_ seconds: TimeInterval) { publishPatience = seconds }
    /// How long an owner may be silent before it counts as busy. It answers one
    /// call at a time, so one that exports is silent for minutes.
    private(set) var ownerSilence: TimeInterval = 5
    func setOwnerSilence(_ seconds: TimeInterval) { ownerSilence = seconds }
    /// How an owner that hears no call is ended: `signal`, but for a test of one
    /// that cannot be.
    private(set) var signalOwner: @Sendable (Int32, OwnerRecord, GhidraProject) -> Bool = {
        GhidraHost.signal($0, $1, of: $2)
    }
    func setSignalOwner(_ signal: @escaping @Sendable (Int32, OwnerRecord, GhidraProject) -> Bool) { signalOwner = signal }
    /// Waited for by a forget after its last read; a test's take lands there.
    private(set) var whileForgetReads: (@Sendable () async -> Void)?
    func setWhileForgetReads(_ body: (@Sendable () async -> Void)?) { whileForgetReads = body }
    /// Set inside a client's publish, dry run or done, which has the time to
    /// wait for an owner that is busy (P16).
    @TaskLocal static var waitsForOwner = false
    /// The publish or done of each module a client asked for, while it runs,
    /// each holder's dry run, and the answers nobody was there to receive.
    var publishes: [SHA256Digest: PublishWork] = [:]
    var dryRuns: [WorkKey: PublishWork] = [:]
    var keptAnswers: [WorkKey: KeptAnswer] = [:]
    /// How each module's last publish or done ended, since the host started.
    var lastPublishes: [SHA256Digest: PublishReport] = [:]
    /// The publish that has the module's turn, a client's or the host's own.
    var publishing: [SHA256Digest: PublishProgress] = [:]
    /// Modules whose working project is being put away.
    var puttingAway: [SHA256Digest: PuttingAway] = [:]
    /// The modules whose revision is stored and whose project has not followed
    /// yet, with the step it stands at: finished at the module's next call.
    var unfinished: [SHA256Digest: UnfinishedPublish] = [:]
    /// The modules being published, each with those waiting for their turn.
    var turns: [SHA256Digest: [CheckedContinuation<Void, Never>]] = [:]
    /// The fetch of the pinned tag's library sources, while it runs.
    var edk2Fetch: Task<Void, Never>?
    /// Why the last fetch failed; the next publish tries again.
    var edk2FetchError: String?
    /// Whether this process has given the shared 32-bit review types EFIAPI's
    /// convention, or found they need none (`migrateSharedEFIAPI`).
    var sharedEFIAPIDone = false
    /// The sizes whose shared types this process gave EDK2's enum values.
    var sharedEDK2EnumsDone: Set<String> = []
    /// The sizes whose shared types this process freed of the EC modules'.
    var foreignTypesDone: Set<String> = []
    /// The step a test stops a publish after.
    var publishStop: PublishStop?
    func setPublishStop(_ stop: PublishStop?) { publishStop = stop }

    public init(configuration: Configuration = Configuration(), writer: ContentStore) {
        self.configuration = configuration
        self.store = writer
        self.leaseBook = Self.loadLeaseBook(configuration.leasesFile)
        // No republish job outlives its process: a module it held is free (§8.5 P15).
        self.leaseBook.leases = self.leaseBook.leases.filter { $0.value.holder != Self.republishHolder }
        self.extracts = AnalysisExtracts(folder: configuration.extracts
            ?? configuration.projectsRoot.appendingPathComponent(".extracts", isDirectory: true), log: configuration.log)
        self.issues = configuration.books?.issues
        self.tickets = configuration.books?.tickets
        self.typeProposals = configuration.books?.typeProposals
    }

    /// The extracts of the store's analyses (M14).
    nonisolated let extracts: AnalysisExtracts
    nonisolated let typeUsesTurn = Turn()

    /// Agents' proposals to replace shared types, kept beside the review board.
    public nonisolated let typeProposals: TypeProposalBook?
    /// The agreed proposals the publish under way has closed, by module.
    var proposalClosings: [SHA256Digest: [PublishWarning]] = [:]
    /// The applied proposals whose modules have had their remark from this process.
    var toldApplied: Set<String> = []

    /// The review board, when the host keeps one.
    public nonisolated let tickets: TicketBook?

    /// Agents' reports about the tools, when the host keeps them.
    public nonisolated let issues: IssueBook?

    public func ghidra() throws -> GhidraInstall {
        if let install { return install }
        let found = try GhidraInstall.find(home: configuration.ghidraHome)
        install = found
        GhidraInstall.prepareCache(user: NSUserName())
        return found
    }

    public func project(_ module: SHA256Digest) -> GhidraProject {
        GhidraProject(root: configuration.projectsRoot, module: module)
    }

    // MARK: - The projects

    public func summaries() async -> [Summary] {
        var rows: [Summary] = []
        for project in GhidraProject.all(in: configuration.projectsRoot) {
            guard let state = try? project.state() else { continue }
            let lease = leaseBook.leases[project.module.hex]
            let ticket = await tickets?.ticket(project.module.hex)
            rows.append(Summary(module: project.module.hex, name: state.module.name,
                                running: await runningOwner(project) != nil, reviewed: state.reviewed,
                                published: state.published, leased: lease != nil,
                                holder: lease?.holder, since: lease?.since,
                                closed: leaseBook.closed[project.module.hex],
                                writesLost: lossSummary(project.module),
                                review: ticket.flatMap { $0.state == "none" ? nil : $0.state },
                                openRemarks: ticket.flatMap { $0.state == "none" ? nil : $0.openRemarks }))
        }
        return rows
    }

    // MARK: - Calls

    /// A read call of the bridge (`/v1/hello`, `/v1/function/0x…`), starting
    /// the module's owner when none runs.
    public func read(_ module: SHA256Digest, _ path: String, holder: String? = nil) async throws -> Data {
        try await untilMade(module)
        beginCall(module)
        defer { endCall(module) }
        try tellClosed(module, holder: holder)
        // The module's analysis profile is the host's to answer, not the owner's.
        if path == "/v1/profile" {
            let data = try await profileAnswer(module)
            noteActivity(module, holder: holder, call: "profile", kind: .read)
            return data
        }
        // Two builds paired: the host's to answer, from the store and both programs.
        if path == Self.siblingMatchPath || path.hasPrefix(Self.siblingMatchPath + "?") {
            try tellClosed(module, holder: holder)
            return try await siblingMatch(module, query: String(path.dropFirst(Self.siblingMatchPath.count + 1)), holder: holder)
        }
        // A function's partner in another firmware: the host's, from a pairs file and the store.
        if path == Self.siblingHintPath || path.hasPrefix(Self.siblingHintPath + "?") {
            return try await siblingHint(module, query: String(path.dropFirst(Self.siblingHintPath.count + 1)), holder: holder)
        }
        // Two firmwares matched: the host's to answer, from the store and both programs.
        if path == Self.similarMatchPath || path.hasPrefix(Self.similarMatchPath + "?") {
            return try await similarMatch(module, query: String(path.dropFirst(Self.similarMatchPath.count + 1)), holder: holder)
        }
        beginCall(module)
        defer { endCall(module) }
        if Self.callName(path) == "unpublished" {
            let data = withLosses(try await unpublishedAnswer(module, path), module, full: true)
            noteActivity(module, holder: holder, call: Self.callName(path), kind: .read)
            return data
        }
        let record = try await owner(of: module)
        // A review's records: the owner's rows, with what the profile says of them.
        if path == Self.recordsPath || path.hasPrefix(Self.recordsPath + "?") {
            let items = URLComponents(string: path)?.queryItems ?? []
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
            let only = value("record")
            var page = RecordRows(branch: value("branch"))
            if let after = value("after") {
                guard let start = Int(after), start >= 0 else {
                    throw GhidraHostError(.refused, "`after` is a row's place in the list, as `next` gave it", status: 400)
                }
                page.after = start
            }
            if let limit = value("limit") {
                guard let count = Int(limit), count > 0 else {
                    throw GhidraHostError(.refused, "`limit` is a number of rows, at least 1", status: 400)
                }
                page.limit = count
            }
            if only == nil, page != RecordRows() {
                throw GhidraHostError(.refused, "`branch`, `after` and `limit` choose rows of one `record`", status: 400)
            }
            let rows = try await Self.call(record.port, "GET", Self.recordsPath).data
            noteActivity(module, holder: holder, call: "records", kind: .read)
            return withLosses(try recordsAnswer(module, owner: rows, only: only, rows: page), module, full: false)
        }
        // A type's definition: the archive's writer by name, and, asked for,
        // the other modules that hold it — one pass over the store (§16.1 L2).
        if path.hasPrefix("/v1/type?") {
            let items = URLComponents(string: path)?.queryItems ?? []
            let holders = items.contains { $0.name == "holders" && $0.value == "true" }
            var parts = URLComponents()
            parts.queryItems = items.filter { $0.name != "holders" }
            let data = try await Self.call(record.port, "GET", "/v1/type" + (parts.string ?? "")).data
            noteActivity(module, holder: holder, call: "type", kind: .read)
            return withLosses(await typeDefinitionAnswer(module, owner: data, holders: holders,
                                                         name: items.first { $0.name == "name" }?.value ?? ""),
                              module, full: false)
        }
        let data = try await Self.call(record.port, "GET", path).data
        noteActivity(module, holder: holder, call: Self.callName(path), kind: .read)
        return withLosses(data, module, full: false)
    }

    /// A bridge path as the Activity page names the call: `function`, `set/comment`.
    static func callName(_ path: String) -> String {
        var name = path.hasPrefix("/v1/") ? String(path.dropFirst(4)) : path
        if let query = name.firstIndex(of: "?") { name = String(name[..<query]) }
        if let address = name.range(of: "/0x") { name = String(name[..<address.lowerBound]) }
        return name
    }

    /// A call that asks what a write would do: the owner must be up, and no
    /// lease is taken.
    public func preview(_ module: SHA256Digest, _ path: String, body: Data, holder: String? = nil) async throws -> Data {
        let began = Date()
        try tellClosed(module, holder: holder)
        beginCall(module)
        defer { endCall(module) }
        let record = try await owner(of: module)
        let asked = Self.withoutWriterEdit(body)
        do {
            return try await Self.call(record.port, "POST", path, body: asked).data
        } catch let error as GhidraHostError where error.code == "taken_type" && error.writersWay && !error.names.isEmpty {
            // The same decision the call gets (M6): its writer's way too.
            try await openWritersWay(module, refusal: error, since: began)
            return try await Self.call(record.port, "POST", path, body: Self.withWriterEdit(asked, names: error.names)).data
        }
    }

    /// A call of the owner on the shared types: under the module's lease, which
    /// it takes and gives back when it held none, and counted as no write of
    /// the review — it changes an archive, not the program.
    func typesCall(_ module: SHA256Digest, _ path: String, body: Data, holder: String? = nil) async throws -> Data {
        beginCall(module)
        defer { endCall(module) }
        let record = try await owner(of: module)
        let held = leases[module] != nil
        var token = try await lease(module, record)
        do {
            let answer: Data
            do {
                answer = try await Self.call(record.port, "POST", path, body: body, lease: token, holder: holder).data
            } catch let error as GhidraHostError where error.status == 403 {
                // The owner's lease lapsed after an hour with no write while the
                // host kept its token (issue ce3740de): take it again, once.
                leases[module] = nil
                token = try await lease(module, record)
                answer = try await Self.call(record.port, "POST", path, body: body, lease: token, holder: holder).data
            }
            if !held {
                leases[module] = nil
                _ = try? await Self.ask(record.port, OwnerCalls.releaseLease, lease: token)
            }
            return answer
        } catch {
            if !held {
                leases[module] = nil
                _ = try? await Self.ask(record.port, OwnerCalls.releaseLease, lease: token)
            }
            throw error
        }
    }

    /// A write call of the bridge: refused unless `holder` has the module in
    /// work. `byHost` is the host's own write — a publish's step, a
    /// registry's mark — made inside a call that has been allowed already, by
    /// the lease `allowedBy` where a holder asked for it.
    public func write(_ module: SHA256Digest, _ path: String, body: Data, holder: String? = nil,
                      byHost: Bool = false, allowedBy: WorkLease? = nil) async throws -> Data {
        let began = Date()
        try await untilMade(module)
        // Every step of it, whatever becomes of the call (M15). A transfer reads
        // for long before it writes, and does the same for its writes (`carry`);
        // the host's own write is a step of a call that is seen through already.
        if byHost || path == Self.siblingTransferPath {
            return try await writeSteps(module, path, body: body, holder: holder, byHost: byHost, allowedBy: allowedBy, began: began)
        }
        return try await Self.toItsEnd {
            try await self.writeSteps(module, path, body: body, holder: holder, byHost: byHost, allowedBy: allowedBy, began: began)
        }
    }

    private func writeSteps(_ module: SHA256Digest, _ path: String, body: Data, holder: String?,
                            byHost: Bool, allowedBy: WorkLease?, began: Date) async throws -> Data {
        beginCall(module)
        defer { endCall(module) }
        if !byHost { try await settleWritesOf(holder, module) }
        // The EC step works out its body itself, from the module's image.
        if path == Self.ecReapplyPath, !byHost { return try await ecReapply(module, holder: holder) }
        if path == Self.siblingTransferPath, !byHost { return try await siblingTransfer(module, body: body, holder: holder) }
        if !byHost { try requireLease(module, holder: holder) }
        // A record write carries its schema from the profile, put in here.
        var body = body
        var recordWritten: String?
        if path == Self.setRecordPath {
            body = try recordWriteBody(module, body: body)
            recordWritten = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["record"] as? String
        }
        if path == "/v1/type", writer.keepsTypeArchives, Self.withdrawsShared(body) {
            return try await withdrawSharedType(module, body: body, holder: holderName(holder))
        }
        // `writer_edit` is the host's word alone (§16.1 L2): one a call brings is dropped.
        if Self.writersWayPaths.contains(path), !byHost { body = Self.withoutWriterEdit(body) }
        // The owner first: opening one may finish the module's last publish,
        // which keeps the writes out and waits for those that run.
        let project = self.project(module)
        beginCall(module)
        defer { endCall(module) }
        let record = try await owner(of: module)
        // A done gives the module back while the writes are held: one that
        // waited for it has no right any more, and neither has a library call
        // whose plan was worked out before it.
        try await waitForHold(module)
        if !byHost { try requireLease(module, holder: holder) }
        if let allowedBy { try requireSameLease(module, allowedBy) }
        let whose = byHost ? allowedBy?.holder : holderName(holder)
        writesBegun[module, default: 0] += 1
        writesRunning[module, default: 0] += 1
        defer { writesRunning[module, default: 1] -= 1 }
        // A publish's own steps are what brings the project up with it.
        if Self.turn != module { try refuseUnlessFollowed(module) }
        if path == "/v1/set/interfaces" || path == "/v1/set/data" {
            try await checkGuidNames(path, body: body, port: record.port)
        }
        let held = leases[module] != nil
        var token = try await lease(module, record)
        let answer: Data
        // Refused in every item, `unchanged` or a dry run, a call writes nothing.
        var wrote = false
        do {
            var lapsed = false, taken = 0, writerAsked = false
            while true {
                do {
                    let said = try await Self.call(record.port, "POST", path, body: body, lease: token, holder: whose)
                    answer = said.data
                    wrote = said.headers["x-wrote"] != nil
                    break
                } catch let error as GhidraHostError where error.status == 403 && !lapsed {
                    // The lease lapsed between two writes: take it again, once.
                    lapsed = true
                    leases[module] = nil
                    token = try await lease(module, record)
                } catch let error as GhidraHostError where !byHost && !writerAsked
                            && Self.writersWayPaths.contains(path)
                            && error.code == "taken_type" && error.writersWay && !error.names.isEmpty {
                    // The writer's way (§16.1 L2): the module that wrote the
                    // archive's version, while no other module of its width
                    // holds it, changes it alone. Asked once, when the owner
                    // refuses; a closed way is the refusal with its reason.
                    writerAsked = true
                    try await openWritersWay(module, refusal: error, since: began)
                    body = Self.withWriterEdit(body, names: error.names)
                } catch let error as GhidraHostError where !byHost && taken < 2 && !Self.untakenText(error).isEmpty {
                    // A link reads as its entry's text, which the program does not
                    // hold: the entry's text goes into the program first, so the
                    // write stands on it rather than on Ghidra's defaults (issue
                    // 41e8efe7). Twice at most: first the functions the write
                    // names, then those whose body it turns out to change. A
                    // further refusal is answered as it is. Part of this write,
                    // which a publish that begins now waits for.
                    taken += 1
                    try await Self.$passesHold.withValue(true) {
                        for address in Self.untakenText(error) {
                            _ = try await library(module, .init(action: .apply, address: address,
                                                                reason: "the entry's text, taken before a write on its link",
                                                                takeText: true), holder: holder)
                        }
                    }
                    token = leases[module] ?? token
                }
            }
        } catch {
            // A refused write wrote nothing, so the lease it took goes back: a
            // module left leased stops a deploy, and a `ghidra_done` would
            // publish it. One an earlier write holds stays, as does one a batch
            // that stopped part way has written under.
            if !held, await holdsNoWrites(project, record) {
                leases[module] = nil
                _ = try? await Self.ask(record.port, OwnerCalls.releaseLease, lease: token)
            }
            throw error
        }
        var state = try project.state()
        if !state.reviewed {
            state.reviewed = true
            try project.write(state)
        }
        if !byHost { noteActivity(module, holder: holder, call: Self.callName(path), kind: .write) }
        if whose != nil, wrote { lossAnswered(module) }
        if let recordWritten { return try recordsAnswer(module, owner: answer, only: recordWritten) }
        return answer
    }

    /// The links an owner's refusal names as reading their entry's text
    /// without the program holding it (`Owner.UNTAKEN_TEXT`); empty for any
    /// other refusal.
    static func untakenText(_ error: GhidraHostError) -> [String] {
        guard error.status == 409, let start = error.message.range(of: "untaken entry text at ") else { return [] }
        let rest = error.message[start.upperBound...]
        let list = rest.prefix { $0 != ":" }
        return list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("0x") }
    }

    /// Whether the owner's count of changes stands where the last publish left
    /// it. An owner that does not answer has not said so.
    private func holdsNoWrites(_ project: GhidraProject, _ record: OwnerRecord) async -> Bool {
        guard let hello = try? await Self.ask(record.port, OwnerCalls.hello, timeout: 10) else { return false }
        return !Self.holdsUnpublishedWrites(writes: hello.writes, published: try? project.state().published)
    }

    /// Whether the project holds writes the store has not got, asked of its owner
    /// or, with none up, of the count it left behind; no owner is started to ask.
    func holdsUnpublishedWrites(_ module: SHA256Digest) async -> Bool {
        let project = self.project(module)
        guard let state = try? project.state() else { return false }
        if let record = await runningOwner(project) {
            return await !holdsNoWrites(project, record)
        }
        // Left without a save: some are lost or none, and only an owner can say.
        do { if try unsettledWrites(module) != nil { return true } } catch { return true }
        // One that lives and is silent, exporting for a publish: the count in
        // the folder is of its last save, its record holds the writes since.
        do {
            if let unsaved = try unsavedWrites(module) {
                return Self.holdsUnpublishedWrites(writes: unsaved, published: state.published)
            }
        } catch { return true }
        guard let text = try? String(contentsOf: project.folder.appendingPathComponent("writes"), encoding: .utf8),
              let writes = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return Self.holdsUnpublishedWrites(writes: writes, published: state.published)
    }

    private func lease(_ module: SHA256Digest, _ record: OwnerRecord) async throws -> String {
        if let token = leases[module] { return token }
        let token = try await Self.ask(record.port, OwnerCalls.takeLease,
                                       .init(holder: configuration.holder, ttl: 3600)).token
        leases[module] = token
        return token
    }

    /// A publish reading from this owner, or none: for the tests.
    func publishes(from pid: pid_t?, of module: SHA256Digest) { publishingOwners[module] = pid }

    /// The owner's lease lapsed as an hour without a write lapses it, while
    /// this host keeps its token: for the tests of a stale token.
    func lapseOwnerLease(_ module: SHA256Digest) async {
        guard let token = leases[module], let record = await runningOwner(project(module)) else { return }
        _ = try? await Self.ask(record.port, OwnerCalls.releaseLease, lease: token)
    }

    // MARK: - Publish

    /// The program's artifact, its review document and the module's
    /// description, from the owner, into the store.
    ///
    /// A program nobody has reviewed publishes the mechanical reading. A
    /// reviewed one publishes a revision of this project's reading — one more
    /// than the last whenever the artifact, the document or the description
    /// changed — naming the document and the description, which are stored
    /// first, then recorded in the module's history with `by`. The recipe takes the exporter and the Ghidra from the
    /// artifact, the types and passes from what made the project (§5.2).
    public func publish(_ module: SHA256Digest, by: String?,
                        options: PublishOptions = PublishOptions(), holder: String? = nil,
                        byHost: Bool = false) async throws -> Publication {
        // Written down for the Activity page: a new revision, the same one
        // again, or a refusal and why. The holder is the lease's, the caller's
        // name where the host publishes for itself.
        let before = try? project(module).state().published?.rev
        let begun = Date()
        let caller = byHost ? (leaseBook.leases[module.hex]?.holder ?? by) : holderName(holder)
        do {
            let publication = try await Self.$readings.withValue(ExportReadings()) {
                defer { sayStages("publish", module) }
                return try await publishBody(module, by: by, options: options, holder: holder, byHost: byHost)
            }
            reportOwnPublish(module, since: begun, .success(publication))
            let rev = publication.manifest.reading?.rev
            catalogPublished(publication.manifest)
            catalogFindSources(of: module)
            note(rev != nil && rev == before ? ActivityLog.Kind.publishUnchanged : ActivityLog.Kind.publish,
                 module, holder: caller, by: by, revision: rev,
                 publisher: rev != nil && rev == before ? nil : Self.publisher)
            return publication
        } catch {
            reportOwnPublish(module, since: begun, .failure(error))
            let reason = (error as? GhidraHostError)?.message ?? "\(error)"
            note(ActivityLog.Kind.publishRefused, module, holder: caller, by: by, reason: String(reason.prefix(2000)))
            throw error
        }
    }

    /// Where a publish's time went, to the server's log.
    private nonisolated func sayStages(_ what: String, _ module: SHA256Digest) {
        guard let readings = Self.readings else { return }
        Task { configuration.log(await readings.finished("\(what) \(module.hex.prefix(8))")) }
    }

    /// Whether a `/v1/type` body takes a type out of the shared archive.
    static func withdrawsShared(_ body: Data) -> Bool {
        let request = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        return request["delete"] as? Bool == true && request["shared"] as? Bool == true
    }

    /// A journal's name sorts by when it began.
    static func journalStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS"
        return formatter.string(from: Date())
    }

    /// A report beside a stored publish: failing to read it never fails that.
    func staleLinks(port: Int) async -> [StaleLink] {
        struct Answer: Decodable {
            var stale_links: [StaleLink]
        }
        guard let data = try? await Self.call(port, "GET", "/v1/stale-links").data else { return [] }
        return (try? JSONDecoder().decode(Answer.self, from: data))?.stale_links ?? []
    }

    /// An address as a number, whatever its spelling: `0x9DFCAAC`, `0x09dfcaac`.
    static func addressValue(_ text: String) -> UInt64? {
        let digits = text.lowercased().hasPrefix("0x") ? String(text.dropFirst(2)) : text
        return UInt64(digits, radix: 16)
    }

    /// The marks a publish leaves: a function the registry took or matched
    /// carries the entry and the version the registry says it became. One it
    /// did not take keeps what it had.
    static func libraryMarks(_ proposals: [LibraryProposal], result: LibraryWriteResult) -> [[String: Any]] {
        proposals.compactMap { proposal in
            guard let became = result.became?[proposal.address] else { return nil }
            return ["address": proposal.address, "id": became.id, "version": became.version, "kind": proposal.kind]
        }
    }

    /// The owner's `GET /v1/library`, as the registry takes it: each entry's
    /// object made canonical — sorted keys — so the same review stores the
    /// same object whichever owner wrote it.
    /// The export as a store keeps it. No registry to read says nothing is a link.
    static func stored(_ raw: Data, writer: any AnalysisWriter) async throws -> ModuleFormat.Stored {
        let index = (try? await writer.readLibraryIndex()) ?? LibraryIndex()
        if let readings { return try await readings.stored(raw, index: index, writer: writer) }
        return try await readStored(ModuleFormat.Export(raw), index: index, writer: writer)
    }

    /// A function bound to an entry and not dirty has nothing to say to the
    /// registry, whatever its project still holds: it is offered only when it is
    /// the entry's own review, which completes an older entry. One whose entry
    /// was taken out is the module's own again, whatever was written on it.
    ///
    /// A review that changes only an entry's head — its convention, signature,
    /// return type, parameters — offers the entry's own C under the new head
    /// (`LibraryProposal.keepingEntryText`): the body as the entry's module
    /// printed it, not as this module's decompiler does, which may not tell
    /// the same temporaries apart.
    ///
    /// A body that is no longer the entry's — merged, cut, decoded again — is the
    /// module's own: only the module the entry came from may give it another body
    /// (`Design/TOOL_CONTRACTS.md` F10, the verdict `recut`).
    static func withoutLinked(_ proposals: [LibraryProposal], module: SHA256Digest,
                              writer: any AnalysisWriter) async throws -> [LibraryProposal] {
        guard !proposals.isEmpty else { return proposals }
        let index = try await writer.readLibraryIndex()
        var proposals = proposals
        for place in proposals.indices {
            var object: Data?
            if let held = index.held(for: proposals[place]) { object = try await writer.readObject(held.entry) }
            proposals[place].entry = LibraryProposal.keepingReasons(proposals[place].entry, in: object)
        }
        // Not left early on an index with no entries: a body taken out of its
        // only entry is still the module's own again, not an offer.
        guard !index.entries.isEmpty || index.takenOut?.isEmpty == false else { return proposals }
        var kept: [LibraryProposal] = []
        for var proposal in proposals {
            if let based = proposal.basedOn, index.entries[based] == nil,
               index.takenOut?.contains(where: { $0.value.id == based }) == true { continue }
            if let based = proposal.basedOn, let held = index.entries[based], held.source.module != module,
               !proposal.body.isShort, proposal.codes == nil, index.holders(of: proposal.body.key).isEmpty { continue }
            if !proposal.linked, let (_, held) = index.entry(for: proposal.body),
               let kept = LibraryProposal.keepingEntryText(proposal.entry, in: try await writer.readObject(held.entry),
                                                           heldSource: held.source) {
                proposal.entry = kept
            }
            guard proposal.linked else { kept.append(proposal); continue }
            guard let (_, held) = index.entry(for: proposal.body) else { continue }
            if LibraryProposal.sameReview(try await writer.readObject(held.entry), proposal.entry) { kept.append(proposal) }
        }
        return kept
    }

    /// The equates a function's C prints, by name, with their places as offsets
    /// from its start: what a holder needs to read the name, nothing of the
    /// module. Nil where it prints none, so an entry without any is unchanged.
    static func printedEquates(of function: [String: Any], in equates: [[String: Any]]) -> [[String: Any]]? {
        guard let c = function["c"] as? String, let text = function["entry"] as? String,
              let start = CodeAddress(hex: text) else { return nil }
        let held = Set((function["instructions"] as? [[String: Any]] ?? []).compactMap {
            ($0["address"] as? String).flatMap { CodeAddress(hex: $0)?.value }
        })
        var rows: [[String: Any]] = []
        for equate in equates {
            guard let name = equate["name"] as? String,
                  c.range(of: "\\b\(NSRegularExpression.escapedPattern(for: name))\\b", options: .regularExpression) != nil
            else { continue }
            let uses = (equate["references"] as? [[Any]] ?? []).compactMap { use -> [Any]? in
                guard use.count == 2, let at = (use[0] as? String).flatMap({ CodeAddress(hex: $0) }),
                      held.contains(at.value), let operand = use[1] as? Int else { return nil }
                return [CodeAddress(at.value &- start.value).description, operand]
            }
            guard !uses.isEmpty else { continue }
            var row: [String: Any] = ["name": name, "value": equate["value"] ?? "", "uses": uses]
            row["enum"] = equate["enum"] is NSNull ? nil : equate["enum"]
            row["comment"] = equate["comment"] is NSNull ? nil : equate["comment"]
            rows.append(row)
        }
        guard !rows.isEmpty else { return nil }
        return rows.sorted { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }
    }

    static let notOfTheDescription: Set<String> = ["callers", "callees", "library_entry", "review_level",
                                                   "review_gaps", "body"]

    /// Whether a review document says anything of the module's own, once the
    /// functions it only links are out. Types and equates do not count: applying
    /// an entry brings its own.
    static func holdsOwnReview(document: Data, description: Data) -> Bool {
        guard description.isEmpty else { return true }
        guard let object = (try? JSONSerialization.jsonObject(with: document)) as? [String: Any] else { return false }
        return !(object["functions"] as? [String: Any] ?? [:]).isEmpty
            || !(object["comments"] as? [Any] ?? []).isEmpty
            || !(object["data"] as? [String: Any] ?? [:]).isEmpty
    }

    /// What the registry would not take, and why.
    static func offerRefusal(_ shortfalls: [LibraryShortfall], would: LibraryWriteResult?,
                             more: [LibraryRefusal.Row] = []) -> String? {
        let below = shortfalls.map { shortfall -> LibraryRefusal.Row in
            let undecoded = shortfall.gaps.filter { $0.hasPrefix("undecoded ") }
                .map { String($0.dropFirst("undecoded ".count)) }
            let why: String
            if !undecoded.isEmpty {
                why = "a jump in it reaches bytes that are not decoded (" + undecoded.joined(separator: ", ")
                    + "), so its body has a hole and the registry could keep no code for it: decode them with "
                    + "`ghidra_redecode`"
            } else if shortfall.gaps.contains("no_body") {
                why = "it has no body: a thunk or an external function"
            } else {
                why = "short of the bar: " + shortfall.gaps.joined(separator: ", ")
                    + "; if it is a registry function, take the entry's text with `ghidra_library_apply` "
                    + "and `take_text`, then repeat the edit"
            }
            return LibraryRefusal.Row(address: shortfall.address, name: shortfall.name, why: why)
        }
        return LibraryRefusal.refusal(below + (would.map(LibraryRefusal.rows(of:)) ?? []) + more)
    }

    /// `guids` is the GUID registry: a GUID global under its name for the
    /// value is no data reference (`LibraryProposal.admittingGuids`), nor is
    /// a string an `amd` or `intel` body reads (`admittingStrings`).
    static func libraryOffer(_ data: Data, artifact: Data? = nil,
                             guids: GuidRegistry? = nil) throws -> (proposals: [LibraryProposal], shortfalls: [LibraryShortfall]) {
        guard let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GhidraHostError(.owner, "the owner's library answer is not a JSON object")
        }
        var functions: [UInt64: [String: Any]] = [:]
        var equates: [[String: Any]] = []
        if let artifact, let read = try JSONSerialization.jsonObject(with: artifact) as? [String: Any] {
            equates = read["equates"] as? [[String: Any]] ?? []
            for function in read["functions"] as? [[String: Any]] ?? [] {
                if let text = function["entry"] as? String, let at = CodeAddress(hex: text) { functions[at.value] = function }
            }
        }
        var proposals: [LibraryProposal] = []
        for item in answer["entries"] as? [[String: Any]] ?? [] {
            guard let body = item["body"] as? [String: Any], let size = body["size"] as? Int,
                  let full = body["full"] as? String, let specific = body["specific"] as? String,
                  let name = item["name"] as? String, let kind = item["kind"] as? String,
                  let address = item["address"] as? String, var entry = item["entry"] as? [String: Any] else {
                throw GhidraHostError(.owner, "the owner's library entry is not complete")
            }
            // The entry holds the function as it reads, so a reader needs no
            // module's copy of it: only what describes it, nothing of its place.
            if let function = functions[CodeAddress(hex: address)?.value ?? 0] {
                entry["function"] = function.filter { !Self.notOfTheDescription.contains($0.key) }
                if let printed = Self.printedEquates(of: function, in: equates) { entry["equates"] = printed }
            }
            let canonical = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])
            proposals.append(LibraryProposal(body: LibraryBody(size: size, full: full, specific: specific),
                                             name: name, kind: kind, address: address, entry: canonical,
                                             variantOf: item["variant_of"] as? String,
                                             codes: item["codes"] as? [String],
                                             role: entry["assert"] as? Bool == true ? "assert" : nil,
                                             basedOn: item["based_on"] as? String,
                                             base: item["base"] as? Int,
                                             linked: item["linked"] as? Bool ?? false,
                                             dataReferences: item["data_references"] as? [String],
                                             callees: (item["callees"] as? [[String: Any]])?.map {
                                                 LibraryCallee(name: $0["name"] as? String ?? "", body: $0["body"] as? String,
                                                               entry: $0["entry"] as? String,
                                                               address: $0["address"] as? String)
                                             },
                                             referenceBytes: item["reference_bytes"] as? String,
                                             globals: LibraryView.globals(item["globals"])).admittingGuids(guids).admittingStrings())
        }
        let below = try JSONSerialization.data(withJSONObject: answer["below_bar"] ?? [])
        let shortfalls = try JSONDecoder().decode([LibraryShortfall].self, from: below)
        return (proposals, shortfalls)
    }

    /// `NAME=module,…`, the owner's header: which module wrote the shared
    /// version of each type a publish called a conflict.
    static func typeOrigins(_ text: String?) -> [String: String] {
        guard let text, !text.isEmpty else { return [:] }
        var origins: [String: String] = [:]
        for pair in text.split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2, !parts[1].isEmpty { origins[String(parts[0])] = String(parts[1]) }
        }
        return origins
    }

    /// What a publish would store, and nothing stored: the owner exports the
    /// artifact and works out the type conflicts without saving the program or
    /// merging into the shared archive, and the counts, the revision it would
    /// become and those conflicts come back. The export is the cost a publish
    /// already pays; this one pays it to look first.
    public func preview(_ module: SHA256Digest, entryReasons: [String: String] = [:],
                        holder: String? = nil) async throws -> Data {
        try await untilMade(module)
        return try await Self.$readings.withValue(ExportReadings()) {
            defer { sayStages("dry run", module) }
            return try await previewBody(module, entryReasons: entryReasons, holder: holder)
        }
    }

    /// The module given back by its holder: what the lease changed published
    /// first (`release(_:by:)`), and with `discard` nothing published — the
    /// working project goes to the Trash with its unpublished changes, and the
    /// next open is the last published revision. A publish that is refused
    /// keeps the lease.
    public func release(_ module: SHA256Digest, by: String?, holder: String? = nil,
                        discard: Bool = false) async throws -> Publication? {
        guard discard else { return try await giveBack(module, by: by, holder: holder).publication }
        // Work given up knowingly takes a loss with it (W3).
        try requireLease(module, holder: holder, lossAllowed: true)
        try refuseWhilePublishing(module)
        try await untilFollowed(module)
        try requireLease(module, holder: holder, lossAllowed: true)
        try refuseWhilePublishing(module)
        try refuseWhenPuttingAway(module)
        puttingAway[module] = .discarded
        defer { puttingAway[module] = nil }
        // Its name before the project goes to the Trash.
        let name = try? project(module).state().module.name
        try await discardWorkingProject(module)
        dropKept(module, holder: holderName(holder))
        try dropLease(module, name: name, reason: "discarded")
        return nil
    }

    /// A done: the changes published and the module given back, unless a write
    /// came after the publish read the program. The count of such writes and
    /// the giving back are one step, with the module's writes held: a write
    /// lands before it and keeps the module in work, or after it and is refused.
    func giveBack(_ module: SHA256Digest, by: String?,
                  holder: String?) async throws -> (publication: Publication?, unpublished: Int) {
        try requireLease(module, holder: holder)
        let publication = try await publishChanges(module, by: by)
        await releaseStep?(.published)
        let stored = publication?.manifest.reading?.rev
        // Killed after its export, the owner may have lost what came later.
        try? await settleWrites(module)
        let left = try await holdingWrites(module) { () -> Int in
            // The lease may be gone meanwhile: an administrator's close.
            try requireLease(module, holder: holder, lossAllowed: true)
            try refuseOnLoss(module, stored: stored)
            guard let left = await unpublishedWrites(module, patience: Self.exportPatience) else {
                var refusal = GhidraHostError(.owner, "the module's Ghidra does not say whether it holds unpublished writes: the "
                                      + "module stays in work"
                                      + (publication?.manifest.reading.map { ", and revision \($0.rev) is stored" } ?? "")
                                      + ". Send the same call again", status: 503)
                refusal.storedRevision = stored
                throw refusal
            }
            // Counting may have waited for the owner: a close meanwhile has ended
            // it, and the module is the close's to give back.
            func stillHeld() throws {
                try refuseWhenPuttingAway(module)
                try requireLease(module, holder: holder, lossAllowed: true)
                try refuseOnLoss(module, stored: stored)
            }
            try stillHeld()
            guard left == 0 else { return left }
            if let token = leases.removeValue(forKey: module), let record = await runningOwner(project(module)) {
                _ = try? await Self.ask(record.port, OwnerCalls.releaseLease, lease: token)
            }
            try stillHeld()
            try dropLease(module, revision: publication?.manifest.reading?.rev)
            return 0
        }
        return (publication, left)
    }

    /// The longest an export is waited for.
    static let exportPatience: TimeInterval = 3600

    /// How many writes the project holds that its last publish did not read;
    /// nil when its owner lives and does not answer within `patience`. The
    /// count left in the folder is asked only when no owner lives: it is the
    /// count of the last save, and a living owner may hold later writes.
    func unpublishedWrites(_ module: SHA256Digest, patience: TimeInterval = 60) async -> Int? {
        let project = self.project(module)
        guard (try? project.state()) != nil || livingOwner(project) != nil else { return 0 }
        let writes: Int
        switch await countedWrites(project, patience: patience) {
        case .some(let counted?): writes = counted
        case .some(nil): return nil
        case nil:
            let unsettled: Int?
            do { unsettled = try unsettledWrites(module) } catch { return nil }
            let text = (try? String(contentsOf: project.folder.appendingPathComponent("writes"), encoding: .utf8)) ?? ""
            writes = unsettled ?? Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
        // Read after the wait: a publish may have ended meanwhile.
        return max(0, writes - ((try? project.state())?.published?.writes ?? 0))
    }

    /// The living owner's count of writes, `.some(nil)` when it does not say;
    /// nil when none lives.
    private func countedWrites(_ project: GhidraProject, patience: TimeInterval) async -> Int?? {
        let end = Date().addingTimeInterval(patience)
        while let record = livingOwner(project) {
            if let hello = try? await Self.ask(record.port, OwnerCalls.hello, timeout: max(ownerSilence, 1)) {
                return .some(hello.writes)
            }
            guard Date() < end else { return .some(nil) }
            await Self.pause(nanoseconds: 100_000_000)
        }
        return nil
    }

    /// Publish what the store has not got: the writes counted since the last
    /// publish, whoever held the module when they were made. Nil when there are
    /// none. A new exporter's different artifact is no reason for a revision
    /// nobody wrote — unless it grades the functions differently from the store
    /// (`gradesStale`).
    private func publishChanges(_ module: SHA256Digest, by: String?) async throws -> Publication? {
        let begun = writesBegun[module, default: 0]
        // An owner that does not say counts as holding some: the publish asks it again.
        var due = await unpublishedWrites(module, patience: Self.exportPatience) != 0
        if !due, let record = await runningOwner(project(module)) { due = await gradesStale(module, record) }
        await releaseStep?(.compared)
        // A write that landed meanwhile may not be in what was asked.
        if writesRunning[module, default: 0] > 0 || writesBegun[module, default: 0] != begun { due = true }
        return due ? try await publish(module, by: by, byHost: true) : nil
    }

    /// Whether the store's newest analysis grades the module's functions —
    /// `review_level`, `review_gaps` — otherwise than the owner's export does
    /// now: an exporter that counts a placeholder differently changes no byte
    /// of the program, and a review that reads its progress by the store's row
    /// would otherwise need a dummy write to see it (issue 596d64b0). Only for a
    /// reviewed module the store has a reading of; an owner that does not
    /// answer has not said so.
    private func gradesStale(_ module: SHA256Digest, _ record: OwnerRecord) async -> Bool {
        guard (try? project(module).state().published?.review) != nil,
              let stored = try? await writer.reviewGaps(module: module),
              let raw = try? await Self.call(record.port, "POST", "/v1/publish?dry_run=1", timeout: 3600).data,
              let now = try? JSONDecoder().decode(CodeArtifact.self, from: await Self.stored(raw, writer: writer).artifact)
        else { return false }
        return now.reviewGapsByEntry() != stored
    }

    /// Save and stop the module's owner.
    @discardableResult
    public func stop(_ module: SHA256Digest) async -> Bool {
        let project = self.project(module)
        guard let record = await runningOwner(project) else { return false }
        leases[module] = nil
        if (try? await Self.ask(record.port, OwnerCalls.stop, timeout: 30)) == nil {
            Self.signal(SIGTERM, record, of: project)
        }
        for _ in 0..<100 where Subprocess.isAlive(record.pid) {
            await Self.pause(nanoseconds: 100_000_000)
        }
        // One still alive keeps its record: a second owner in its folder would
        // find the project locked, or write beside it.
        if !Subprocess.isAlive(record.pid) { try? FileManager.default.removeItem(at: project.ownerURL) }
        return true
    }

    /// The module's owner gone, whatever it is doing, before its project is put
    /// away. One that exports hears no call, so its process is ended; what it
    /// was exporting for ends with it. Refused when it does not go: the folder
    /// is never moved away under a living owner.
    func endOwner(_ module: SHA256Digest) async throws {
        let project = self.project(module)
        // One that starts now would open the folder as it goes.
        _ = try? await starting[module]?.value
        if project.exists { _ = await stop(module) }
        if let silent = livingOwner(project) {
            leases[module] = nil
            for (signal, tenths) in [(SIGTERM, 300), (SIGKILL, 50)] where Subprocess.isAlive(silent.pid) {
                guard signalOwner(signal, silent, project) else { break }
                for _ in 0..<tenths where Subprocess.isAlive(silent.pid) { await Self.pause(nanoseconds: 100_000_000) }
            }
        }
        // Before the works are waited for: they wait for this owner, and go on
        // with it when nothing is put away.
        guard livingOwner(project) == nil else {
            throw GhidraHostError(.owner, "busy: the module's Ghidra does not stop, and nothing was changed: its project "
                                  + "stays where it is, and so does the lease. Send the same call again", status: 503)
        }
        await untilWorkEnded(module)
        try? FileManager.default.removeItem(at: project.ownerURL)
    }

    // MARK: - Owners

    /// The module's running owner, or a new one.
    func owner(of module: SHA256Digest) async throws -> OwnerRecord {
        try await untilMade(module)
        while stopping.contains(module) { try await Task.sleep(nanoseconds: 100_000_000) }
        try refuseWhenPuttingAway(module)
        let project = self.project(module)
        if !project.exists { try await restoreProject(module) }
        guard project.exists else {
            throw GhidraHostError(.project, "no project for \(module.hex): open the module first", status: 404)
        }
        let asked = Date()
        while true {
            if let running = await runningOwner(project, replacingStale: true) {
                ownerUsed[module] = Date()
                await tellBoards(module, running)
                await finishPublishes(module, record: running)
                return running
            }
            if let pending = starting[module] { return try await pending.value }
            // A live owner that does not answer is busy — a publish exporting a
            // large module — not gone: a second one would only fail on Ghidra's
            // project lock. A client's publish has the time to wait for it.
            guard livingOwner(project) != nil else { break }
            guard Self.waitsForOwner, Date().timeIntervalSince(asked) < Self.exportPatience else {
                throw GhidraHostError(.owner, "the module's owner is busy — a publish of a large module can take a "
                                      + "while; try again shortly", status: 503)
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        // Again, with nothing awaited up to the start: the project may have
        // begun to be put away since.
        try refuseWhenPuttingAway(module)
        // Room is made inside the start task: `starting[module]` is set before
        // anything suspends, so a second call for the module waits for it.
        let task = Task {
            try await self.makeRoomForOwner(module)
            let record = try await self.start(project)
            // Here, so that a call that waited for the start finds it told.
            await self.tellBoards(module, record)
            return record
        }
        starting[module] = task
        defer {
            starting[module] = nil
            roomTaken.remove(module)
        }
        let record = try await task.value
        ownerUsed[module] = Date()
        ownerStarted = ownerStarted.filter { $0.value.timeIntervalSinceNow > -Self.startingTime }
        ownerStarted[module] = Date()
        if mayHaveLost(module) { dropAnswersOfTheLost(module) }
        await finishPublishes(module, record: record)
        // Not inside a plan, whose draft they would write into.
        if Self.draft == nil {
            await migrateSharedEFIAPI(module)
            await migrateSharedEDK2Enums(module)
            await migrateForeignTypes(module)
        }
        return record
    }

    /// Whether the recorded owner still runs: its pid lives and is this
    /// module's owner. A pid is given out again — after a reboot, or in a
    /// container started anew, where the old owner's may be a thread of the
    /// server itself — and a process that is something else is no owner, busy
    /// or not. A command line that cannot be read is taken at the pid's word.
    static func ownerLives(_ record: OwnerRecord, of project: GhidraProject) -> Bool {
        guard Subprocess.isAlive(record.pid) else { return false }
        guard let command = Platform.commandLine(of: record.pid), !command.isEmpty else { return true }
        return isOwner(command, of: project.module)
    }

    /// Ends a process only when it is positively this module's owner, its
    /// command line read just now: the server and every owner run as one user,
    /// and a pid is given out again. Whether the signal was sent. `ownerLives`
    /// is the careful side for not starting a second one, not for this.
    @discardableResult
    static func signal(_ signal: Int32, _ record: OwnerRecord, of project: GhidraProject) -> Bool {
        guard record.pid > 1, isOwner(Platform.commandLine(of: record.pid), of: project.module) else { return false }
        return kill(record.pid, signal) == 0
    }

    /// Whether a command line that was read is the module's owner's.
    static func isOwner(_ commandLine: String?, of module: SHA256Digest) -> Bool {
        commandLine?.contains("--module \(module.hex)") == true
    }

    /// The recorded owner whose process lives, whether it answers or not.
    func livingOwner(_ project: GhidraProject) -> OwnerRecord? {
        guard let data = try? Data(contentsOf: project.ownerURL),
              let record = try? JSONDecoder().decode(OwnerRecord.self, from: data),
              Self.ownerLives(record, of: project) else { return nil }
        return record
    }

    /// A recorded owner whose process lives and answers; nil otherwise.
    ///
    /// With `replacingStale`, an owner running from another build of the jar
    /// than the one the host would start now — one that outlived a server
    /// restarted on new sources — is stopped, so the caller starts a new one:
    /// an old owner would publish with the old exporter. It saves on the way
    /// out, so nothing written is lost.
    func runningOwner(_ project: GhidraProject, replacingStale: Bool = false) async -> OwnerRecord? {
        guard let data = try? Data(contentsOf: project.ownerURL),
              let record = try? JSONDecoder().decode(OwnerRecord.self, from: data) else { return nil }
        let publishing = publishingOwners[project.module] == record.pid && Subprocess.isAlive(record.pid)
        guard publishing || Self.ownerLives(record, of: project) else {
            try? FileManager.default.removeItem(at: project.ownerURL)
            leases[project.module] = nil
            return nil
        }
        // The jar is compiled here when it is missing, away from the host.
        var current: Int?
        if replacingStale, let install = try? ghidra() {
            let sources = configuration.sources
            current = try? await Task.detached { try OwnerBuild.build(for: install, sources: sources) }.value
        }
        guard let hello = try? await Self.call(record.port, "GET", "/v1/hello", timeout: ownerSilence) else { return nil }
        guard replacingStale, !publishing, let current else {
            return record
        }
        // An owner of another schema answers what this host cannot read: it is
        // an older build's, whatever it says of itself (contracts, M12).
        let running = try? OwnerCalls.hello.answer(hello.data)
        guard running?.build != current || running?.schema != OwnerCalls.schema else { return record }
        _ = try? await Self.ask(record.port, OwnerCalls.stop, timeout: 60)
        for _ in 0..<120 where Subprocess.isAlive(record.pid) {
            await Self.pause(nanoseconds: 500_000_000)
        }
        // One that still exports keeps its record, as in `stop`: a second owner
        // would find the project locked and end it with its writes.
        if !Subprocess.isAlive(record.pid) {
            try? FileManager.default.removeItem(at: project.ownerURL)
            leases[project.module] = nil
        }
        return nil
    }

    /// A test's owner in place of Ghidra's.
    private var startsOwner: (@Sendable (GhidraProject) async throws -> OwnerRecord)?
    func setStartsOwner(_ start: (@Sendable (GhidraProject) async throws -> OwnerRecord)?) { startsOwner = start }

    private func start(_ project: GhidraProject) async throws -> OwnerRecord {
        if let startsOwner { return try await startsOwner(project) }
        do {
            return try await startOnce(project)
        } catch let error as GhidraHostError where error.message.contains("LockException") {
            // An owner left by a host stopped while it started holds the
            // project: stop it and start once more. Anything else holding the
            // lock is named.
            if !(await stopOrphanOwners(module: project.module.hex)).isEmpty {
                return try await startOnce(project)
            }
            throw GhidraHostError(.owner, "the project of \(project.module.hex) is locked by another process, so "
                                  + "no owner can open it: " + lockHolders(project), status: 409)
        }
    }

    private func startOnce(_ project: GhidraProject) async throws -> OwnerRecord {
        let install = try ghidra()
        // Compiled away from the host: the first owner after an install takes
        // seconds, and nothing else waits for them.
        let sources = configuration.sources
        let jar = try await Task.detached { try OwnerBuild.jar(for: install, sources: sources) }.value
        let (state, archive) = try await openingArchive(project, try project.state())
        let temporary = try OwnerTemporaryFolder(project: project.folder)
        var started: Spawned?
        // One still running deletes it itself, or the project's next owner does.
        defer { if started?.isRunning != true { temporary.delete() } }
        var arguments = ["-Xmx\(resources.ownerMemory >> 20)m", "-Djava.awt.headless=true", "-Dapplication.tempdir=\(temporary.url.path)"]
        if let user = project.user {
            arguments.append("-Duser.name=\(user)")
            GhidraInstall.prepareCache(user: user)
        }
        arguments += ["-cp", (install.classpath() + [jar.path]).joined(separator: ":"), "Owner",
                      "--project-dir", project.folder.path, "--project-name", GhidraProject.name,
                      "--program", state.program, "--module", project.module.hex,
                      "--project-id", state.project]
        if let archive { arguments += ["--types", archive.path] }
        arguments += ["--review-types", configuration.projectsRoot.path,
                      "--port", "0", "--idle", String(resources.idle)]
        let log = project.folder.appendingPathComponent("owner.log")
        let process = try Subprocess.spawn(install.java, arguments, log: log, ownSession: true)
        started = process
        let deadline = Date().addingTimeInterval(configuration.startTimeout)
        while true {
            let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            if let line = text.split(separator: "\n").last(where: { $0.hasPrefix("OWNER READY ") }),
               let port = Int(line.split(separator: " ").last ?? "") {
                let record = OwnerRecord(pid: process.pid, port: port, startedAt: Self.now())
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try (encoder.encode(record) + Data("\n".utf8)).write(to: project.ownerURL, options: .atomic)
                temporary.deleteEarlier()
                return record
            }
            if !process.isRunning {
                let tail = text.split(separator: "\n").suffix(20).joined(separator: "\n")
                throw GhidraHostError(.owner, "the owner exited before serving:\n\(tail)")
            }
            if Date() > deadline {
                process.terminate()
                throw GhidraHostError(.owner, "the owner did not serve within \(Int(configuration.startTimeout)) s; "
                                      + "log: \(log.path)")
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    /// The EDK2 archive the program was typed with: the one `state.json`
    /// names, or — moved or never recorded — the one of the same tag in the
    /// types cache, for the module's pointer size. Nil when neither is here.
    static func typeArchive(for state: ProjectState) -> URL? {
        if let named = state.archive, FileManager.default.fileExists(atPath: named) {
            return URL(fileURLWithPath: named)
        }
        guard let tag = state.madeWith.types else { return nil }
        // The name a moved archive still has, else the machine (an X64 PEIM is not Ia32).
        let bits = typedIa32(state) ? "Ia32" : "X64"
        let cached = UEFITypes.cacheRoot.appendingPathComponent("uefi_\(bits)-\(tag).gdt")
        return FileManager.default.fileExists(atPath: cached.path) ? cached : nil
    }

    // MARK: - The bridge

    /// A request that a cancel of the caller does not reach (`Design/TOOL_CONTRACTS.md`
    /// §4, M15). On Linux (Swift 6.2.4) a cancel about when the answer comes can
    /// leave `URLSession` waiting for ever, and then no request of the process is
    /// answered, on any session. Also for work of several steps that is done
    /// whole or not at all: nor does it stop because its client has gone.
    public static func toItsEnd<Answer: Sendable>(_ request: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        try await Task { try await $callerGone.withValue(nil, operation: request) }.value
    }

    /// A wait that a cancel of the caller does not shorten: for an owner's end,
    /// which saves its project first and would be killed meanwhile (M15).
    static func pause(nanoseconds: UInt64) async {
        await Task { try? await Task.sleep(nanoseconds: nanoseconds) }.value
    }

    /// One call of an owner on loopback; a refusal is a `GhidraHostError`
    /// with the owner's status and words.
    static func call(_ port: Int, _ method: String, _ path: String, body: Data? = nil, lease: String? = nil,
                     holder: String? = nil, timeout: TimeInterval = 600) async throws -> (data: Data, headers: [String: String]) {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else {
            throw GhidraHostError(.owner, "\(path) is not a path of the bridge", status: 400)
        }
        var request = URLRequest(url: url)
        // Set, not given to `init`: Foundation on Linux takes only a set one, and
        // waits a minute whatever `init` was told.
        request.timeoutInterval = timeout
        request.httpMethod = method
        request.httpBody = body ?? (method == "POST" ? Data() : nil)
        if let lease { request.setValue(lease, forHTTPHeaderField: "X-Lease") }
        // A holder's name is any text, a header's is not.
        if let holder = holder?.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            request.setValue(holder, forHTTPHeaderField: "X-Holder")
        }
        let data: Data
        let response: URLResponse
        do {
            let asked = request
            (data, response) = try await Self.toItsEnd { try await URLSession.shared.data(for: asked) }
        } catch {
            throw GhidraHostError(.owner, "the owner on port \(port) does not answer: \(error.localizedDescription)")
        }
        let http = response as! HTTPURLResponse
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String { headers[key.lowercased()] = value }
        }
        guard (200..<300).contains(http.statusCode) else {
            let failure = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = failure?["error"] as? String
                ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            var refusal = GhidraHostError(.refused, message, status: http.statusCode, code: failure?["code"] as? String)
            refusal.names = failure?["names"] as? [String] ?? []
            refusal.writersWay = failure?["writers_way"] as? Bool ?? false
            throw refusal
        }
        return (data, headers)
    }

    // MARK: -

    /// The exporter and the Ghidra that wrote the artifact, and what the
    /// program was typed with when the UEFI pass ran; a types revision past
    /// the first (`…-r2`) is in the id too.
    static func recipe(for artifact: [String: Any], types: String?, passes: [String]) -> AnalysisRecipe {
        let exporter = artifact["script_version"] as? Int ?? 0
        let ghidra = artifact["ghidra"] as? String
        var id = "code-v\(exporter)-ghidra-\(safeRecipe(ghidra ?? "unknown"))"
        // A patched language prints other C from the same Ghidra.
        if let patch = artifact["language_patch"] as? String { id += "-lang-\(safeRecipe(patch))" }
        // So does a patched decompiler.
        if let patch = artifact["decompiler_patch"] as? String {
            let named = id + "-decomp-\(safeRecipe(patch))"
            id = named.utf8.count <= longestNamedRecipe ? named
                : id + "-decomp-" + patch.split(separator: "+").map { patchCode(String($0)) }.joined(separator: "-")
        }
        if let types {
            if let dash = types.range(of: "-r", options: .backwards),
               let revision = Int(types[dash.upperBound...]) {
                id = id.replacingOccurrences(of: "-ghidra-", with: "-types\(revision)-ghidra-")
            }
        } else if Self.isECPass(passes) {
            // An EC module: its own pass, no EDK2 types — another recipe
            // than a plain or a UEFI one.
            id = id.replacingOccurrences(of: "-ghidra-", with: "-ec-ghidra-")
            return AnalysisRecipe(id: id, exporter: exporter, ghidra: ghidra ?? "unknown", script: "ExportCode.java",
                                  types: nil, passes: passes)
        } else {
            id = id.replacingOccurrences(of: "-ghidra-", with: "-plain-ghidra-")
        }
        return AnalysisRecipe(id: id, exporter: exporter, ghidra: ghidra ?? "unknown", script: "ExportCode.java",
                              types: types, passes: types == nil ? nil : (passes.isEmpty ? ["ApplyUefi.java"] : passes))
    }

    /// The longest id, before `-types<n>`, `-ec` or `-plain` goes in, that
    /// spells its decompiler patches out. The id names a folder of the store,
    /// and a file name holds 255 bytes; past this each patch is its code.
    static let longestNamedRecipe = 245

    /// A decompiler patch in an id too long for its name: `p` and the first
    /// six digits of the name's SHA-256. The artifact keeps the names.
    static func patchCode(_ name: String) -> String {
        "p" + SHA256Digest(data: Data(name.utf8)).hex.prefix(6)
    }

    /// Why a publish may not follow the module's last one: that one was made
    /// with a language or decompiler patch this Ghidra lacks, so the module's
    /// C would go back to what the patch corrected. nil when it may. This
    /// Ghidra's patches are `language` and `decompiler` as the artifact names
    /// them (`a+b`); the last publish is known only by its recipe, where each
    /// patch line follows `-lang-` or `-decomp-` with `+` made `-`, each
    /// patch by its name or its code, so that part must be made up entirely
    /// of this Ghidra's patches.
    static func languagePatchRefusal(language: String?, decompiler: String?, over last: String?) -> String? {
        guard let last else { return nil }
        let decomp = last.range(of: "-decomp-")
        let lang = last.range(of: "-lang-")
        let parts: [(what: String, made: Substring?, here: String?)] = [
            ("language", lang.map { last[$0.upperBound..<(decomp?.lowerBound ?? last.endIndex)] }, language),
            ("decompiler", decomp.map { last[$0.upperBound...] }, decompiler),
        ]
        for part in parts {
            guard let made = part.made else { continue }
            let present = (part.here ?? "").split(separator: "+").map(String.init)
            let patches = present + present.flatMap { supersededPatches[$0] ?? [] }
            let names = patches.map(safeRecipe) + patches.map(patchCode)
            guard !made.isEmpty, !Self.isMadeOf(String(made), names: names) else { continue }
            let here = part.here.map { "this Ghidra's is \($0)" } ?? "this Ghidra has no \(part.what) patch"
            return "this module was published as \(last), from a Ghidra with the \(part.what) patch \(made), and "
                + "\(here): name a copy with every patch the module was published with in `ghidraHome` "
                + "(Scripts/make-patched-ghidra.sh)"
        }
        return nil
    }

    /// The patches a patch replaced, by its name: a module published with
    /// one of them may be published from a Ghidra with the patch that
    /// replaced it. A patch that is renamed or gets a new version adds its
    /// line here, or every module published with the old one is refused.
    static let supersededPatches: [String: [String]] = [
        "enum-values-2": ["enum-complement-1"],
        "tail-split-2": ["tail-split-1"],
    ]

    /// Whether `text` is one or more of `names` joined by `-`, in any order.
    static func isMadeOf(_ text: String, names: [String]) -> Bool {
        let chars = Array(text)
        var reach = [Bool](repeating: false, count: chars.count + 1)
        reach[0] = true
        for start in 0..<chars.count where reach[start] {
            // After the first name a `-` joins the next.
            if start > 0 && chars[start] != "-" { continue }
            let from = start == 0 ? 0 : start + 1
            for name in names where !name.isEmpty {
                let end = from + name.count
                if end <= chars.count, String(chars[from..<end]) == name { reach[end] = true }
            }
        }
        return reach[chars.count]
    }

    /// `cas._safe_recipe`: runs of anything but letters, digits, `.`, `_`
    /// and `-` become one `-`.
    static func safeRecipe(_ text: String) -> String {
        var out = ""
        var inRun = false
        for scalar in text.unicodeScalars {
            let ok = CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII || "._-".unicodeScalars.contains(scalar)
            if ok {
                out.unicodeScalars.append(scalar)
                inRun = false
            } else if !inRun {
                out += "-"
                inRun = true
            }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "unknown" : trimmed
    }

    static func now() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date()).replacingOccurrences(of: "Z", with: "+00:00")
    }
}
