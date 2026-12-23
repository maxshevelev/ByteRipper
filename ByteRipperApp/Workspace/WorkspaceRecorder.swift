import ByteRipperCore
import Cocoa
import Localization
import Workspace

/// Keeps the workspace on disk up to date while the app runs
/// (`Design/WORKSPACE_PLAN.md`, "When it is written").
///
/// A coarse timer rather than observers: scroll, caret and selection change in
/// a hundred places, and a snapshot is a walk over a handful of tabs. The
/// folder compares the encoded bytes with what it last wrote, so a quiet
/// session writes nothing.
///
/// The session without a project is recorded only while **Reopen the
/// workspace at launch** is on; finding it off deletes the folder, so a
/// workspace from months ago never comes back. A project is recorded always:
/// it is a file the person made to keep (`Design/WORKSPACE_PLAN.md`,
/// "Projects").
///
/// A session a newer build wrote is left alone (`isSessionNewer`): this build
/// cannot read it, and writing over it would lose that build's work. Until
/// the app quits, the session without a project is then kept no more than
/// with the switch off.
@MainActor
final class WorkspaceRecorder {
    /// The session the app keeps by itself, under Application Support.
    private let folder: WorkspaceFolder
    /// The open project, when there is one: what is recorded instead.
    private(set) var project: WorkspaceFolder?
    /// Every window controller the app has, in any order.
    private let controllers: () -> [MainWindowController]
    private var timer: Timer?
    /// The windows' order front to back and the tab each showed, taken when
    /// quitting began: the quit's questions bring each window to the front in
    /// turn, and the workspace must keep the order the person left.
    private var frozenOrder: (windows: [NSWindow], selected: [NSWindow])?

    static let interval: TimeInterval = 2

    /// The untitled documents' bytes and the files' unsaved changes, beside
    /// the workspace.
    private(set) var keeper: ContentKeeper

    /// The Annotations window, if it has been made.
    private let notes: @MainActor () -> NotesWindowController?

    /// The Agent and Intel CPUID Lookup windows that have been made, each with
    /// its `AppTabState.kind`.
    private let appTabs: @MainActor () -> [(kind: String, window: NSWindow)]

    init(folder: WorkspaceFolder, controllers: @escaping () -> [MainWindowController],
         notes: @escaping @MainActor () -> NotesWindowController? = { NotesWindowController.shared },
         appTabs: @escaping @MainActor () -> [(kind: String, window: NSWindow)] = { AppTabKind.madeWindows }) {
        self.folder = folder
        self.controllers = controllers
        self.notes = notes
        self.appTabs = appTabs
        let writer = KeptWriter(folder: folder)
        self.sessionWriter = writer
        self.keeper = ContentKeeper(folder: folder, writer: writer)
        if case .failure(.newer) = folder.load() { isSessionNewer = true }
    }

    /// Whether the session on disk was written by a newer build. Read once,
    /// at launch: it stays out of reach until the app quits.
    private(set) var isSessionNewer = false

    /// Whether the session without a project is being kept: the switch is
    /// on, and the session on disk is this build's to write.
    var keepsSession: Bool {
        WorkspaceSettings.restoresWorkspace && !isSessionNewer
    }

    /// The folder under Application Support, beside the annotations. Nil under
    /// test: the test host's Application Support is the user's own.
    static func defaultFolder() -> WorkspaceFolder? {
        guard !AppDefaults.isUnderTest else { return nil }
        return WorkspaceFolder(url: FavoritesFile.directory(in: FavoritesFile.applicationSupport)
            .appendingPathComponent("Workspace", isDirectory: true))
    }

    /// The project whose `Analyses.bundle` — what earlier versions wrote
    /// beside `Project.json` — has been looked for since it was opened.
    private var oldBundleChecked: URL?

    /// Records into `project` from now on, or — nil — into the session the
    /// app keeps by itself. The keeper starts afresh: what it knows was
    /// written is in the folder it leaves.
    func switchTo(project: WorkspaceFolder?) {
        // What the keeper being left still writes goes on in its own queue,
        // into its own folder.
        self.project = project
        carry = nil
        keeper = project.map { ContentKeeper(folder: $0, isProject: true) }
            ?? ContentKeeper(folder: folder, writer: sessionWriter)
        removedWhileOff = false
        updateJournalDirectory()
    }

    /// Forgets the session the app keeps by itself: it was saved as a
    /// project, or discarded for one.
    func discardSession() {
        guard !isSessionNewer else { return }
        // After whatever was still being written into it.
        sessionWriter.enqueue { $0.remove() }
    }

    /// The writer of the session without a project, one for the recorder's
    /// life: the session's keepers take turns with it, so whatever one still
    /// writes is queued ahead of the next and of removing the folder.
    private let sessionWriter: KeptWriter

    /// The workspace written last, if the switch is on and there is one this
    /// build can read.
    func savedWorkspace() -> Workspace? {
        guard keepsSession else { return nil }
        return folder.read()
    }

    /// Whether this recorder tells new undo journals where to go — the app's
    /// own one does; a test's leaves them temporary.
    var providesJournalDirectory = false

    /// Points new undo journals at the `Kept/` of what is recorded now, so a
    /// document's history is written where its log will be, once
    /// (`Design/PERSISTENT_UNDO_PLAN.md`, "One journal"); at nothing — a
    /// temporary file — while nothing is.
    private func updateJournalDirectory() {
        guard providesJournalDirectory else { return }
        let directory = project?.keptFolder
            ?? (keepsSession ? folder.keptFolder : nil)
        UndoJournal.directoryProvider = { directory }
    }

    func start() {
        updateJournalDirectory()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.record() }
        }
        timer?.tolerance = Self.interval / 2
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Whether the folder was deleted since the switch was last seen off, so
    /// a switch left off is not a deletion every tick.
    private var removedWhileOff = false

    /// True while a restore is still putting panels back: a snapshot then
    /// would write the workspace with them missing.
    var isPaused = false

    /// What the last restore could not open, written with every snapshot
    /// until the person forgets it (`WorkspaceCarry`).
    var carry: WorkspaceCarry?

    /// The folder of what is recorded now: the project's, or the session's.
    var currentFolder: WorkspaceFolder { project ?? folder }

    /// Writes the workspace as it stands, if the switch is on — untitled
    /// documents, the parts' changes and the files' unsaved changes included,
    /// at quit as at every other time: quitting does not ask about them, they
    /// come back.
    /// `final` for the snapshot that may be the last before the app or the
    /// project goes: a file kept content is laid over whose hash the
    /// background has not made yet is hashed by the writer before it writes.
    func record(final: Bool = false) {
        updateJournalDirectory()
        if let project {
            guard !isPaused else { return }
            keeper.beginSnapshot()
            let state = snapshot()
            keeper.commit(state, final: final)
            removeOldBundle(of: project)
            return
        }
        // Neither written nor deleted: it is a newer build's.
        guard !isSessionNewer else { return }
        guard WorkspaceSettings.restoresWorkspace else {
            if !removedWhileOff { keeper.writer.enqueue { $0.remove() } }
            removedWhileOff = true
            return
        }
        removedWhileOff = false
        guard !isPaused else { return }
        keeper.beginSnapshot()
        keeper.commit(snapshot(), final: final)
    }

    /// The snapshot that may be the last — quitting, leaving a project — and
    /// `then`, once it is on disk. The main thread does not wait for it: the
    /// writer calls back. Should the writing take longer than a moment, the
    /// window in front shows a sheet meanwhile, so nothing is changed that
    /// the snapshot would not have.
    // help: workspace.final-write
    func recordFinal(then done: @escaping @MainActor () -> Void) {
        record(final: true)
        let operation = BackgroundOperation(name: L("Writing the changes kept beside it"), indeterminate: true) {}
        let presenter = (NSApp.keyWindow ?? controllers().first?.window)?.contentViewController
        let title = project != nil ? L("Writing the project") : L("Writing the workspace")
        let sheet = Task { @MainActor in
            try? await Task.sleep(for: Self.finalSheetDelay)
            guard !Task.isCancelled, operation.isActive, let presenter, presenter.view.window != nil else { return }
            BlockingOperationSheet.present(operation, title: title, from: presenter, cancellable: false)
        }
        keeper.writer.whenWritten {
            sheet.cancel()
            operation.finish()
            done()
        }
    }

    /// How long a last snapshot may take before its sheet shows.
    static var finalSheetDelay: Duration = .milliseconds(200)

    // MARK: - The project's analyses

    /// A project carries no code analyses: the Code screens read the store
    /// — this Mac's, or the server's — as they do without a project, and a
    /// project is no more carried to another Mac than the files it opens.
    /// What earlier versions wrote for it, `Analyses.bundle`, nothing reads:
    /// it goes at the project's first snapshot. The `project-…` references
    /// they left in a store stay until removed there
    /// (`byteripper-cas refs`, `remove-ref`).
    private func removeOldBundle(of project: WorkspaceFolder) {
        guard oldBundleChecked != project.url else { return }
        oldBundleChecked = project.url
        let bundle = project.url.appendingPathComponent("Analyses.bundle")
        keeper.writer.enqueue { _ in
            try? FileManager.default.removeItem(at: bundle)
        }
    }

    /// Waits until every snapshot taken so far is on disk — for a test.
    func flush() {
        keeper.writer.flush()
    }

    /// Quitting has begun: keep the window order as it is now.
    func freezeOrder() {
        let windows = controllers().compactMap(\.window) + [openNotesWindow].compactMap { $0 }
            + openAppTabs.map(\.window)
        frozenOrder = (NSApp.orderedWindows.filter { windows.contains($0) },
                       windows.compactMap { $0.tabGroup?.selectedWindow ?? $0 })
    }

    /// Quitting was cancelled: the order is live again.
    func thawOrder() {
        frozenOrder = nil
    }

    /// The Annotations window while it is open — on screen, or a tab behind
    /// another in its window.
    private var openNotesWindow: NSWindow? {
        guard let window = notes()?.window else { return nil }
        if window.isVisible { return window }
        return (window.tabGroup?.windows.count ?? 0) > 1 && window.tabGroup?.windows.contains(window) == true
            ? window : nil
    }

    /// The Agent and CPUID Lookup windows while they are open.
    private var openAppTabs: [(kind: String, window: NSWindow)] {
        appTabs().filter { AppTabWindow.isOpen($0.window) }
    }

    /// Every window, front to back, each with its tabs left to right.
    func snapshot() -> Workspace {
        let controllers = controllers()
        func controller(of window: NSWindow) -> MainWindowController? {
            controllers.first { $0.window === window }
        }
        let notesWindow = openNotesWindow
        let appTabWindows = openAppTabs
        let all = controllers.compactMap(\.window) + [notesWindow].compactMap { $0 } + appTabWindows.map(\.window)
        let front = frozenOrder?.windows ?? NSApp.orderedWindows.filter { all.contains($0) }
        let selected = frozenOrder?.selected
        var seen = Set<ObjectIdentifier>()
        var windows: [WindowState] = []
        // One naming for the whole snapshot: a part torn off into one tab
        // names its parent in another by it.
        let ids = WorkspacePaneIDs()
        // On-screen windows first, front to back; a tab not in front is not
        // on screen, and its group is found through the tab that is.
        for window in front + all where !seen.contains(ObjectIdentifier(window)) {
            let group = window.tabGroup?.windows ?? [window]
            group.forEach { seen.insert(ObjectIdentifier($0)) }
            let shown = group.first { selected?.contains($0) ?? false }
                ?? window.tabGroup?.selectedWindow ?? window
            var tabs: [TabState] = []
            var selectedTab = 0
            var notesState: NotesState?
            var appTabStates: [AppTabState] = []
            // Every tab brought back, counted left to right: an app tab's
            // place is its index among them.
            var placed = 0
            for tabWindow in group {
                if tabWindow === notesWindow, let cards = notes()?.cards {
                    notesState = NotesState(position: tabs.count, isSelected: tabWindow === shown,
                                            selected: cards.selectedIDs)
                    placed += 1
                    continue
                }
                if let appTab = appTabWindows.first(where: { $0.window === tabWindow }) {
                    appTabStates.append(AppTabState(kind: appTab.kind, position: placed,
                                                    isSelected: tabWindow === shown,
                                                    codePanels: (tabWindow.contentViewController
                                                        as? AnalysisServerViewController)?.sessionPanels()))
                    placed += 1
                    continue
                }
                // A catalogue module's code tab is read from the server, not
                // kept (`Design/CATALOG.md`, C12).
                if controller(of: tabWindow)?.mainViewController.isCatalogueCode == true { continue }
                guard let tab = controller(of: tabWindow)?.mainViewController
                        .workspaceTab(keeper: keeper, ids: ids),
                      !tab.isEmpty else { continue }
                if tabWindow === shown { selectedTab = tabs.count }
                tabs.append(tab)
                placed += 1
            }
            guard !tabs.isEmpty || notesState != nil || !appTabStates.isEmpty else { continue }
            let frame = shown.frame
            windows.append(WindowState(
                frame: Rect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height),
                tabs: tabs, selectedTab: selectedTab, notes: notesState,
                appTabs: appTabStates.isEmpty ? nil : appTabStates))
        }
        var workspace = Workspace(windows: windows)
        if let carry, !carry.isEmpty {
            workspace.unopened = carry.states(ids: ids)
            keeper.hold(carry.keptFiles)
        }
        return workspace
    }
}
