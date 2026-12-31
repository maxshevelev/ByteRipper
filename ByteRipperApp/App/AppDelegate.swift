import Analytics
import ByteRipperCore
import Cocoa
import CodeView
import HelpBook
import HelpUI
import Localization
import ToolModuleKit
import UEFIToolUI
import Workspace

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// Every open comparison window, in the order they were made. The app owns
    /// its windows rather than being one window's owner: ⇧⌘N adds one, closing
    /// one drops it, and a file handed to the app has to be routed to one of
    /// them rather than to "the" window.
    private(set) var windowControllers: [MainWindowController] = []

    /// Drops a window from `windowControllers` when it closes, so a closed
    /// window is neither kept alive nor offered a file to open.
    private var closeObserver: NSObjectProtocol?
    /// URLs handed to us by Launch Services before the window existed. An
    /// "Open with" / double-click launch can deliver `application(_:open:)`
    /// before `applicationDidFinishLaunching` finishes building the window, so
    /// they queue here and drain once it is up.
    private var pendingOpenURLs: [URL] = []
    /// The files of one drop on the Dock icon, which arrive one event apiece,
    /// gathered so they open together (`HandedFilesBatch`).
    private lazy var handedFiles = HandedFilesBatch { [weak self] urls in
        guard let self else { return }
        self.openHandedFiles(urls, windowAtHand: self.launchWindowAtHand)
        self.launchWindowAtHand = nil
    }
    /// The empty window a launch the files started has made, for the first
    /// batch to take: the launch can finish between two files of one drop, and
    /// the second must still join the first.
    private var launchWindowAtHand: MainWindowController?
    /// Node links that came before the first window: opened once it is up.
    private var pendingNodeLinks: [(file: URL, node: String?)] = []
    private var isReady = false
    private var switchingProjects = false
    /// Observes theme changes so a Settings change re-themes the running app
    /// without a relaunch (§3.2).
    private var themeObserver: NSObjectProtocol?
    #if DEBUG
    private var themeToggleMonitor: Any?
    #endif

    /// Keeps the workspace on disk while the app runs, and hands back the one
    /// written last (`Design/WORKSPACE_PLAN.md`). Nil under test, where the
    /// Application Support folder is the user's own.
    lazy var workspaceRecorder: WorkspaceRecorder? = WorkspaceRecorder.defaultFolder().map { folder in
        let recorder = WorkspaceRecorder(folder: folder, controllers: { [weak self] in self?.windowControllers ?? [] })
        recorder.providesJournalDirectory = true
        return recorder
    }

    /// The Settings window, owned by the app rather than by a window: there is
    /// one of it however many windows are open. Lazy, so it is not built until
    /// ⌘, is pressed.
    private lazy var settingsWindowController = SettingsWindowController()

    /// Which window has which file open (§4.1 rule 6). The application's, not a
    /// window's: the rule is that a file is open once in the app, and only
    /// something above the windows can answer that.
    private lazy var openDocuments = OpenDocumentRegistry()

    /// The File menu's Open Recent submenu refreshes its rows from
    /// `RecentFilesStore` before each display; the bar belongs to the app, so
    /// the app owns what fills it. Lazy, the way the Settings window is: the
    /// delegate is wired on while the menu bar is built, but building it costs
    /// nothing and this keeps it next to the windows it serves.
    private lazy var openRecentMenuController = OpenRecentMenuController()
    private lazy var openRecentProjectMenuController = OpenRecentProjectMenuController()

    /// The agent service (`Design/AGENT_PLAN.md`): the socket an agent's
    /// client reaches the app on. The application's, like the windows it reads:
    /// an agent works across every tab, and goes on working whichever one is
    /// in front.
    private(set) lazy var agentService = AgentService(
        desk: AgentDesk(
            controllers: { [weak self] in self?.tabsFrontmostFirst() ?? [] },
            keyController: { [weak self] in self?.tabsFrontmostFirst().first }),
        defaults: AppDefaults.store, location: .shared)

    /// Every tab that holds documents (`tabsWithPanels`), the one in front
    /// first — the order an agent is told about them in. A tab that is not the selected one of its window is
    /// not on screen and so not in `orderedWindows`; it follows the rest.
    func tabsFrontmostFirst() -> [any PanelDockTab] {
        // The Analysis Server's tab only while it is open: closed, its
        // controller stays, and is no tab a file could open beside.
        let open = openAppTabWindows
        let tabs = tabsWithPanels.filter { controller in
            controller is MainViewController || open.contains { $0 === controller.viewIfLoaded?.window }
        }
        let onScreen = NSApp.orderedWindows.compactMap { window in
            tabs.first { $0.viewIfLoaded?.window === window }
        }
        let rest = tabs.filter { controller in
            !onScreen.contains { $0 === controller }
        }
        return onScreen + rest
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The panels read their zoom from a package, which cannot see the app
        // and so cannot know that a test run reads a suite of its own
        // (`AppDefaults`). Before anything draws, tell it.
        ToolPanelFont.defaults = AppDefaults.store
        CodePaneView.defaults = AppDefaults.store
        // Every document's undo history keeps to the bounds the settings name,
        // read at each edit; the package cannot see the app's defaults.
        EditingSettings.applyUndoLimits()
        // A help popover is read beside a panel's rows and follows the same
        // zoom; HelpUI sits under the panels' font and is told it here.
        HelpPopoverLayout.textSize = { ToolPanelFont.size }
        HelpPopoverLayout.textSizeDidChange = ToolPanelFont.zoomDidChangeNotification
        // Which language the app speaks, before anything says a word in it:
        // the menu bar below is built from translated strings, and so is every
        // window after it (`Design/LOCALIZATION.md`).
        AppDefaults.startLocalization()
        AppDefaults.isolateFindPasteboard()
        // The relay a client's configuration names lives beside the socket, not
        // in this bundle: a path inside a bundle changes with the folder the app
        // was built in, and a configuration is meant to be made once
        // (`AgentRelayInstall`). Before anything can hand one out.
        AgentRelayInstall.installAtLaunch()
        // Tabs are windows. Turning this on is what gives the app the system's
        // tab bar, ⌘T through `newWindowForTab(_:)`, ⌃Tab and ⌘1…⌘9, dragging a
        // tab out into its own window and dragging one back in, and the Window
        // menu's Show Tab Bar / Move Tab to New Window / Merge All Windows —
        // none of which then has to be built or maintained here.
        NSWindow.allowsAutomaticWindowTabbing = true
        // Apply the stored theme before any window appears, so the first frame
        // is already in the right appearance (§3.2).
        applyTheme()
        // The recent-files list keeps its own copy of "what is on disk" and
        // would otherwise keep a deleted file's row for ever — prune it once,
        // at launch, before the menu is first built from it.
        RecentFilesStore.pruneMissing()
        // What a copy that crashed left in the temporary folder: it can be
        // gigabytes, so off the main actor.
        Task.detached(priority: .utility) { TemporarySession.removeAbandoned() }
        // The pattern library reads itself and, when it is published to a
        // shared file, merges what is there and starts watching it (§11). At
        // launch rather than on first use: a Mac that has not opened the Find
        // bar is still a Mac whose library should be current.
        //
        // Never under XCTest. The test host *is* this app, reaching the same
        // folders the user's copy does, so starting the library there merges
        // and republishes the developer's own — into their own synced
        // folder, from a process that is about to swap the store's defaults
        // out from under it. A suite must not touch the library it is not
        // testing.
        if !AppModal.isRunningTests {
            FavoritePatternStore.start()
            // Stored code analyses, where the Ghidra skill writes them — or a
            // server's mirror, if Settings ▸ Code Analysis says so. The test
            // host reads none: a suite must not inherit the developer's store
            // and the badges it would put on a fixture image.
            CodeAnalysisLocation.shared.apply()
            // The agent socket opens only if the person switched it on, and
            // never in the test host: a suite has no business taking the
            // socket a running copy of the app is serving its agent on.
            AgentService.shared = agentService
            // The annotations of the last run, kept on this Mac; the test
            // host keeps none, as it keeps no library.
            agentService.annotationTools.keep(in: AnnotationsFile.url)
            agentService.apply()
            agentStatusItem = AgentStatusItem(
                service: agentService,
                showWindow: { [weak self] in self?.showAgentWindow(nil) },
                showSettings: { [weak self] in self?.showAgentSettings(nil) })
        }
        // Anonymous usage statistics, unless switched off in Settings ▸
        // General (`Design/ANALYTICS.md`). The test host gets the gate with
        // nowhere to send to, reading the suite's own defaults.
        UsageStatistics.start(sending: !AppModal.isRunningTests)
        // The menu bar belongs to the application, not to a window: it is built
        // once, here, and its commands travel the responder chain to whichever
        // window is key.
        let mainMenu = MainMenu.build(appTarget: self)
        // Whatever keys the chosen shortcut profile gives the menu commands,
        // a text field keeps ⌘C, ⌘V, ⌦ and the rest of its own
        // (`ShortcutTextGuard`).
        ShortcutTextGuard.install()
        NSApp.mainMenu = mainMenu
        // The File menu's Open Recent submenu is built empty (its rows depend
        // on what has been opened, which the build cannot know); hand it the
        // delegate that rebuilds the rows before each display.
        if let fileMenu = mainMenu.items.compactMap(\.submenu).first(where: { $0.title == L("File", context: "menu") }) {
            fileMenu.items.first { $0.title == L("Open Recent") }?.submenu?.delegate = openRecentMenuController
            fileMenu.items.first { $0.title == L("Open Recent Project") }?.submenu?.delegate =
                openRecentProjectMenuController
        }
        // Handing AppKit the Window submenu is what puts the open windows in it,
        // with Bring All to Front above them — worth having the moment there is
        // more than one window, and the place the system also hangs its own tab
        // commands.
        NSApp.windowsMenu = mainMenu.items.compactMap(\.submenu).first { $0.title == L("Window", context: "menu") }
        #if DEBUG
        installThemeToggle()
        #endif
        themeObserver = NotificationCenter.default.addObserver(
            forName: AppTheme.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // `queue: .main` is the guarantee: the block is delivered on the
            // main queue, so it is already on the main actor — the same
            // assumption the close observer below makes, and for the same
            // reason. The closure itself is nonisolated, which is why saying so
            // is necessary.
            MainActor.assumeIsolated {
                self?.applyTheme()
            }
        }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let window = notification.object as? NSWindow else { return }
                guard let self, self.windowControllers.contains(where: { $0.window === window }) else { return }
                self.windowControllers.removeAll { $0.window === window }
                // A closed tab leaves the workspace now, not at the next tick:
                // closing the last window quits, and the quit records what is
                // left — nothing.
                self.workspaceRecorder?.record()
            }
        }
        // A project handed to the launch is the session; otherwise the one
        // open when the app last stood, when the workspace is to be restored;
        // otherwise the session the app kept by itself.
        let launchProject = pendingOpenURLs.first(where: \.isByteRipperProject)
            ?? (WorkspaceSettings.restoresWorkspace ? RecentProjectsStore.lastProject : nil)
        pendingOpenURLs.removeAll(where: \.isByteRipperProject)
        let restored: Bool
        if let launchProject, workspaceRecorder != nil {
            openProject(at: launchProject)
            restored = !windowControllers.isEmpty
        } else {
            restored = restoreWorkspace()
        }
        if !restored {
            makeWindow()
        }
        if let recorder = workspaceRecorder, recorder.isSessionNewer, WorkspaceSettings.restoresWorkspace {
            presentNewerSessionNotice()
        }
        workspaceRecorder?.start()
        NSApp.activate(ignoringOtherApps: true)
        // The window is up; drain any files Launch Services handed us first.
        isReady = true
        if !pendingOpenURLs.isEmpty {
            let urls = pendingOpenURLs
            pendingOpenURLs.removeAll()
            // A launch that restored nothing has made one empty window, and
            // the files take it; one that restored a workspace leaves its
            // windows as they were. Through the batch: the rest of the drop
            // may still be on its way.
            launchWindowAtHand = restored ? nil : windowControllers.last
            handedFiles.add(urls)
        }
        if !pendingNodeLinks.isEmpty {
            let links = pendingNodeLinks
            pendingNodeLinks.removeAll()
            openNodeLinks(links)
        }
        // The settings, with the workspace back to count its project.
        UsageStatistics.sendSettingsState(self)
        startUpdateChecks()
    }

    /// The updater starts once the session is back in full — its windows,
    /// the parts that open after them, and the warning about what could not
    /// be restored, if there is one. An offer shown earlier was covered by
    /// the windows the restore brought forward.
    private func startUpdateChecks() {
        guard UpdateController.shared.isAvailable else { return }
        let restoring = restoringParts
        Task { @MainActor in
            await restoring?.value
            UpdateController.shared.start()
        }
    }

    /// Rebuilds the windows and tabs of the workspace written last, if the
    /// switch is on and there is one (`Design/WORKSPACE_PLAN.md`, "Restoring").
    /// Returns false when nothing was opened, and the launch makes its one
    /// empty window as it always has.
    private func restoreWorkspace() -> Bool {
        guard let recorder = workspaceRecorder, let workspace = recorder.savedWorkspace(),
              !workspace.isEmpty else { return false }
        // A copy to look at if the restore goes wrong: what is written after
        // it is what came back.
        recorder.currentFolder.copyBeforeRestore()
        return rebuild(workspace, with: recorder)
    }

    /// Says once, at launch, that the session on disk is a newer build's and
    /// is left for it (`WorkspaceRecorder.isSessionNewer`).
    // help: workspace.newer-version
    private func presentNewerSessionNotice() {
        let alert = NSAlert()
        alert.messageText = L("The workspace was saved by a newer version of ByteRipper.")
        alert.informativeText = L("It is left as it is, for that version to reopen. Until you quit, this version does not keep the workspace: quitting asks about unsaved changes.")
        alert.addButton(withTitle: L("OK"))
        _ = AppModal.present(alert, defaultInTest: .alertFirstButtonReturn)
    }

    /// Builds the windows of `workspace` — the session's at launch, or a
    /// project's — with `recorder` paused until every part is back. Returns
    /// false when nothing was opened.
    @discardableResult
    func rebuild(_ workspace: Workspace, with recorder: WorkspaceRecorder) -> Bool {
        // Nothing is written while the workspace is being rebuilt: a window
        // closed on the way, or a snapshot between the two passes, would
        // otherwise write a workspace of what had been rebuilt so far.
        recorder.isPaused = true
        isRestoring = true
        let restorer = WorkspaceRestorer(keeper: recorder.keeper)
        var windows: [(saved: WindowState, group: [MainWindowController], selected: MainWindowController?)] = []
        // What an earlier restore could not open is tried again, in a window
        // of its own behind the others.
        var saving = workspace.windows
        if let unopened = workspace.unopened, !unopened.isEmpty {
            let frame = saving.first?.frame ?? Rect(x: 120, y: 120, width: 1100, height: 760)
            saving.append(WindowState(frame: frame, tabs: unopened, selectedTab: 0))
        }
        // Over the app until everything is back; a test has nobody to wait.
        let progress = restorer.progress
        progress.begin(.files, total: saving.reduce(0) { $0 + $1.tabs.count })
        let popup = AppModal.isRunningTests || workspace.isEmpty ? nil : RestoreProgressWindow(
            title: currentProjectName.map { L("Opening the project “%1$@”", $0) } ?? L("Restoring the workspace"),
            progress: progress)
        popup?.show()
        // Back to front, so the window made last — the front one — is key.
        for saved in saving.reversed() {
            var group: [MainWindowController] = []
            var selected: MainWindowController?
            let frame = NSRect(x: saved.frame.x, y: saved.frame.y,
                               width: saved.frame.width, height: saved.frame.height)
            for (index, tab) in saved.tabs.enumerated() {
                let controller = makeWindow(tabbedWith: group.first?.window)
                // Where it was from the start, so it does not appear at a
                // cascaded place and jump; set again once its tabs are in.
                if group.isEmpty, let window = controller.window {
                    window.setFrame(window.constrainFrameRect(frame, to: window.screen), display: true)
                }
                restorer.openFiles(of: tab, in: controller.mainViewController)
                progress.advance()
                // A tab with nothing to show, and no part still to come into
                // it, is not kept as an empty window; the warning says what
                // it held.
                guard restorer.mayShowAnything(controller.mainViewController) else {
                    controller.window?.close()
                    continue
                }
                group.append(controller)
                if index == saved.selectedTab { selected = controller }
            }
            windows.append((saved, group, selected))
        }
        restoringParts = Task { @MainActor [weak self] in
            // The parts, parents first, wherever in the workspace each parent
            // is: the windows are on screen meanwhile.
            await restorer.openParts()
            progress.begin(.windows, total: windows.count)
            var frontmost: NSWindow?
            for controller in restorer.emptyTabs {
                controller.view.window?.close()
            }
            for (saved, group, selected) in windows {
                defer { progress.advance() }
                let open = group.filter { controller in
                    self?.windowControllers.contains { $0 === controller } == true
                }
                let notesWindow = saved.notes.flatMap {
                    NotesWindowController.instance.restore($0, among: open.compactMap(\.window))
                }
                let appTabs = self?.restoreAppTabs(saved.appTabs ?? [],
                                                   into: open.first?.window ?? notesWindow) ?? []
                guard let first = open.first?.window ?? notesWindow ?? appTabs.first?.window else { continue }
                // The frame last: a tab joining the window and a comparison
                // opening in it both fit the window to their content, and
                // the window is to stand where it was left.
                let frame = NSRect(x: saved.frame.x, y: saved.frame.y,
                                   width: saved.frame.width, height: saved.frame.height)
                first.setFrame(first.constrainFrameRect(frame, to: first.screen), display: true)
                let front = saved.notes?.isSelected == true ? notesWindow
                    : appTabs.first(where: \.selected)?.window
                    ?? (selected.flatMap { open.contains($0) ? $0 : nil } ?? open.first)?.window
                if let window = front ?? first as NSWindow? {
                    window.tabGroup?.selectedWindow = window
                    window.makeKeyAndOrderFront(nil)
                    frontmost = window
                }
            }
            if self?.windowControllers.isEmpty == true, self?.openAppTabWindows.isEmpty == true { self?.makeWindow() }
            let carry = WorkspaceCarry(unopened: restorer.unopened, restored: restorer.restoredPanes)
            recorder.carry = carry.isEmpty ? nil : carry
            recorder.currentFolder.noteRestore(openedEverything: carry.isEmpty)
            recorder.isPaused = false
            self?.lastRestoreIssues = restorer.issues
            progress.finish()
            // Down before the warning, which is a sheet of the window in front.
            await popup?.close()
            self?.isRestoring = false
            if popup != nil { frontmost?.makeKeyAndOrderFront(nil) }
            self?.reportRestoreIssues(restorer.issues, carried: !carry.isEmpty,
                                      copy: carry.isEmpty ? nil : recorder.currentFolder.copyBeforeRestoreURL)
        }
        popup?.holdTheApp()
        return !windowControllers.isEmpty
            || workspace.windows.contains { $0.notes != nil || !($0.appTabs ?? []).isEmpty }
    }

    /// Puts the Agent, CPUID Lookup and Analysis Server tabs a workspace kept back among the
    /// tabs of `window` — or the first of them on its own when there is no
    /// window — each at its place, left to right. A kind this build does not
    /// know is passed over.
    func restoreAppTabs(_ states: [AppTabState], into window: NSWindow?)
        -> [(window: NSWindow, selected: Bool)] {
        var restored: [(window: NSWindow, selected: Bool)] = []
        var anchor = window
        for state in states.sorted(by: { $0.position < $1.position }) {
            guard let kind = AppTabKind(rawValue: state.kind) else { continue }
            let made: NSWindow?
            switch kind {
            case .agent: made = agentWindowController.window
            case .cpuidLookup: made = cpuidLookupWindowController.window
            case .analysisServer:
                guard offersAnalysisServer else { continue }
                made = analysisServerWindowController.window
                // It reads the server's catalogue as when it is first shown.
                analysisServerWindowController.serverController.refresh()
                analysisServerWindowController.serverController.restorePanels(state.codePanels ?? [])
            }
            guard let tab = made else { continue }
            let group = anchor.map { $0.tabGroup?.windows ?? [$0] } ?? []
            AppTabWindow.restore(tab, at: state.position, among: group)
            if kind == .agent {
                AppTabWindow.dress(tab, symbol: agentWindowController.tabSymbol, title: agentWindowController.tabTitle)
            } else {
                AppTabWindow.dress(tab, symbol: kind.symbol, title: kind.title)
            }
            anchor = anchor ?? tab
            restored.append((tab, state.isSelected))
        }
        return restored
    }

    /// True from the first window of a restore until its last part is back.
    private(set) var isRestoring = false

    /// The parts still being put back after a restore, and the windows being
    /// settled after them.
    private(set) var restoringParts: Task<Void, Never>?

    /// What the last restore could not bring back as it was.
    private(set) var lastRestoreIssues: [RestoreIssue] = []

    /// Files the Dock, the Finder or "Open With" handed to the app
    /// (`HandedFilesPlacement`): one already open comes forward; otherwise a
    /// window of their own — `windowAtHand` when the launch has just made an
    /// empty one — one file to look at, two to compare, fitted to them within
    /// the screen's area clear of the Dock (`fitToFiles`).
    private func openHandedFiles(_ urls: [URL], windowAtHand: MainWindowController? = nil) {
        let open = urls.count == 1 ? openDocuments.location(of: urls[0], excluding: nil) : nil
        let atHand = windowAtHand.flatMap { controller -> MainWindowController? in
            let model = controller.mainViewController.windowModel
            return model.pane1.isOpen || model.pane2.isOpen ? nil : controller
        }
        switch HandedFilesPlacement.plan(fileCount: urls.count, alreadyOpen: open != nil,
                                         emptyWindowAtHand: atHand != nil) {
        case .bringForward:
            if let (holder, pane) = open { holder.revealOpenFile(inPane: pane) }
        case .windowAtHand:
            atHand?.mainViewController.openFiles(urls)
            atHand?.fitToFiles()
        case .newWindow:
            var made: MainWindowController?
            let tab = MainViewController.openInNewTab(urls, beside: nil) {
                made = makeWindow()
                return made?.mainViewController
            }
            if tab != nil { made?.fitToFiles() }
        }
    }

    /// One warning for everything the restore could not bring back as it was,
    /// on the window in front, once every panel is back
    /// (`Design/WORKSPACE_PLAN.md`, "Restoring"). Nothing to say, no sheet.
    // help: workspace.restore-warning
    private func reportRestoreIssues(_ issues: [RestoreIssue], carried: Bool = false, copy: URL? = nil) {
        guard !issues.isEmpty else { return }
        func list(_ paths: [String]) -> String {
            paths.map { "• " + ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n")
        }
        let missing = issues.compactMap { if case let .missing(path) = $0 { path } else { nil } }
        let changed = issues.compactMap { if case let .changed(path) = $0 { path } else { nil } }
        var sections: [String] = []
        if !missing.isEmpty {
            sections.append(L("No longer found, not opened:") + "\n" + list(missing))
        }
        if !changed.isEmpty {
            sections.append(L("Changed on disk since the last session. Opened without their unsaved changes, segments, parts and tool state:")
                            + "\n" + list(changed))
        }
        let historyLost = issues.compactMap { if case let .historyLost(name) = $0 { name } else { nil } }
        if !historyLost.isEmpty {
            sections.append(L("Their changes came back, but not the steps to undo them: the kept history no longer led back:")
                            + "\n" + list(historyLost))
        }
        let unreadable = issues.compactMap { if case let .unreadable(name) = $0 { name } else { nil } }
        if !unreadable.isEmpty {
            sections.append(L("Their kept changes could not be read. Files were opened as they are on disk and parts as their file holds them; documents with no file were not opened:")
                            + "\n" + list(unreadable))
        }
        let code = issues.compactMap { issue -> String? in
            if case let .codeNotRestored(name, reason) = issue { "\(name): \(reason)" } else { nil }
        }
        if !code.isEmpty {
            sections.append(L("Opened without their code panel. It stays saved, and the next launch tries again:")
                            + "\n" + list(code))
        }
        if carried {
            sections.append(L("What did not open stays in the saved workspace, and the next launch tries again."))
        }
        if let copy {
            sections.append(L("The workspace as it was saved before this launch is copied to:") + "\n"
                            + (copy.path as NSString).abbreviatingWithTildeInPath)
        }
        let alert = NSAlert()
        alert.messageText = L("The workspace was not restored in full")
        alert.informativeText = sections.joined(separator: "\n\n")
        alert.addButton(withTitle: L("OK"))
        if carried { alert.addButton(withTitle: L("Forget What Did Not Open")) }
        let forget: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertSecondButtonReturn else { return }
            self?.workspaceRecorder?.carry = nil
        }
        if let window = frontmostWindowController()?.window {
            alert.beginSheetModal(for: window, completionHandler: forget)
        } else {
            forget(alert.runModal())
        }
    }

    /// File ▸ New Window (⇧⌘N).
    @objc func newWindow(_ sender: Any?) {
        makeWindow()
    }

    /// The last resort for the tab bar's + button and ⌘T: with no window open
    /// there is no window controller to answer them, and the responder chain
    /// reaches the app delegate instead. A tab with nothing to join is a window.
    @objc func newWindowForTab(_ sender: Any?) {
        makeWindow(tabbedWith: NSApp.keyWindow)
    }

    /// ⌘T with no window open, for the same reason.
    @objc func newTab(_ sender: Any?) {
        makeWindow(tabbedWith: NSApp.keyWindow)
    }

    /// Builds a window, wires it to the application's open-file registry, and
    /// shows it.
    ///
    /// Only the first window saves its frame: one autosave name can serve one
    /// window, so every later one steps down and right off the window in front
    /// of it instead (`MainWindowController.showWindow`) — which is also where
    /// a new window belongs on screen.
    @discardableResult
    func makeWindow(tabbedWith anchor: NSWindow? = nil) -> MainWindowController {
        // Only the launch window saves a frame: one autosave name can serve one
        // window, and a second window writing to the same key would fight the
        // first over one saved size.
        let isFirst = windowControllers.isEmpty
        let controller = MainWindowController(
            frameAutosaveName: isFirst ? "MainWindow" : nil)
        controller.mainViewController.openDocuments = openDocuments
        openDocuments.register(controller.mainViewController)
        // Tearing a pane off needs a tab to put it in, and only the app can make
        // one. The new tab joins the window the pane is leaving, so the two sit
        // side by side in the same tab bar.
        controller.mainViewController.makeSiblingTab = { [weak self, weak controller] in
            self?.makeWindow(tabbedWith: controller?.window).mainViewController
        }
        controller.mainViewController.hasOtherTabs = { [weak self] in
            (self?.windowControllers.count ?? 0) > 1
        }
        controller.mainViewController.openProject = { [weak self] url in
            // After the open that got here has unwound: the project closes
            // the window it was asked from.
            DispatchQueue.main.async { self?.openProject(at: url) }
        }
        controller.mainViewController.projectName = currentProjectName
        controller.mainViewController.quitsInsteadOfClosing = { [weak self] in
            guard let self, self.keepsWindowsAtQuit, !self.isSwitchingProjects,
                  self.windowControllers.count == 1, self.openAppTabWindows.isEmpty else { return false }
            NSApp.terminate(nil)
            return true
        }
        windowControllers.append(controller)
        // A tab takes its place from the window it joins, so it is added before
        // being shown; a window on its own is placed by its controller's
        // `showWindow` — the launch window lands where it was left and every
        // later one steps down and right of the one in front.
        if let anchor, let window = controller.window, anchor !== window {
            anchor.addTabbedWindow(window, ordered: .above)
        }
        controller.showWindow(nil)
        return controller
    }

    /// A file opened in a dump tab of its own when no dump window is open:
    /// beside the Annotations window when that is on screen.
    func openInNewTab(_ url: URL) {
        let anchor = openAppTabWindows.first { $0.isVisible }
        MainViewController.openInNewTab([url], beside: anchor) { makeWindow(tabbedWith: anchor).mainViewController }
    }

    /// File ▸ Open Recent ▸ «file» from a tab that holds no dump — Agent,
    /// Annotations, CPUID Lookup, Analysis Server: the row's command finds no
    /// `MainViewController` in the responder chain and comes here. The file
    /// opens as one dropped on that tab does.
    @objc func openRecentFile(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String, FileManager.default.fileExists(atPath: path) else { return }
        let inFront = openAppTabWindows.first { $0.isKeyWindow || $0.isMainWindow }
        openDroppedFiles([URL(fileURLWithPath: path)],
                         tabbedWith: inFront ?? frontmostWindowController()?.window)
    }

    /// Open Recent ▸ **Clear Menu** from there.
    @objc func clearRecentFiles(_ sender: NSMenuItem) {
        RecentFilesStore.clear()
        sender.menu?.removeAllItems()
    }

    /// Files dropped on a tab that holds no dump (`AppTabDropZone`).
    func openDroppedFiles(_ urls: [URL], tabbedWith anchor: NSWindow?) {
        MainViewController.openInNewTab(urls, beside: anchor) { makeWindow(tabbedWith: anchor).mainViewController }
    }

    /// The key window's controller, else the most recently made one.
    private func frontmostWindowController() -> MainWindowController? {
        if let key = NSApp.keyWindow,
           let controller = windowControllers.first(where: { $0.window === key }) {
            return controller
        }
        return windowControllers.last
    }

    /// The Dock, a Finder double-click and "Open With" hand files here, and the
    /// three cannot be told apart. They open in a window of their own
    /// (`openHandedFiles`) — a file launched with the app in the window the
    /// launch made.
    func application(_ application: NSApplication, open urls: [URL]) {
        // A node link an agent wrote: the file, then the node in its tree.
        let links = urls.compactMap(AgentNodeURLs.parse)
        var files = urls.filter { AgentNodeURLs.parse($0) == nil }
        // A project double-clicked in the Finder opens as a project.
        if isReady, let project = files.first(where: \.isByteRipperProject) {
            openProject(at: project)
        }
        if isReady { files.removeAll(where: \.isByteRipperProject) }
        if isReady {
            openNodeLinks(links)
        } else {
            pendingNodeLinks.append(contentsOf: links)
        }
        guard !files.isEmpty else { return }
        if isReady {
            handedFiles.add(files)
        } else {
            pendingOpenURLs.append(contentsOf: files)
        }
    }

    private func openNodeLinks(_ links: [(file: URL, node: String?)]) {
        for link in links {
            Task { @MainActor in await agentService.openNode(file: link.file, id: link.node) }
        }
    }

    /// Coming forward is when to catch up with the shared library: a Mac hears
    /// nothing while it sleeps, and a file watcher cannot report what it did
    /// not see (§11).
    func applicationDidBecomeActive(_ notification: Notification) {
        workspaceRecorder?.start()
        guard !AppModal.isRunningTests else { return }
        FavoritePatternStore.start()
    }

    /// Going to the background is a moment to write the workspace down: the
    /// timer stops until the app comes back, and nothing changes meanwhile.
    func applicationDidResignActive(_ notification: Notification) {
        workspaceRecorder?.record()
        workspaceRecorder?.stop()
    }

    @objc func showSettings(_ sender: Any?) {
        settingsWindowController.showWindow(sender)
    }

    /// Window ▸ Agent (`Design/AGENT_PLAN.md`): the service's state and the log
    /// of what agents have asked. One for the app, built when first shown.
    private lazy var agentWindowController: AgentWindowController = {
        agentWindowMade = true
        let controller = AgentWindowController(service: AgentService.shared)
        controller.showSettings = { [weak self] in self?.showAgentSettings(nil) }
        return controller
    }()

    /// The mark in the menu bar while the service is switched on.
    private var agentStatusItem: AgentStatusItem?

    /// Whether the Agent window has been made yet — reading
    /// `agentWindowController` would make it.
    private var agentWindowMade = false

    /// Window ▸ Agent: the one Agent window, as a tab beside the dump in front
    /// when it is closed — or a window of its own when no dump window is open.
    @objc func showAgentWindow(_ sender: Any?) {
        agentWindowController.show(tabbedWith: appTabAnchor)
    }

    /// The window an app tab joins when it is asked for: the key window when
    /// it is one of the app's tabs — a dump's or an app tab's — else the dump
    /// window in front, else an app tab standing alone.
    private var appTabAnchor: NSWindow? {
        if let key = NSApp.keyWindow, key.tabbingIdentifier == MainWindowController.tabbingIdentifier {
            return key
        }
        return frontmostWindowController()?.window ?? openAppTabWindows.first { $0.isVisible }
    }

    /// The Annotations, Agent and Intel CPUID Lookup windows that are open —
    /// on screen, or tabs behind another.
    var openAppTabWindows: [NSWindow] {
        let windows = [NotesWindowController.shared?.window,
                       agentWindowMade ? agentWindowController.window : nil,
                       cpuidLookupWindowMade ? cpuidLookupWindowController.window : nil,
                       analysisServerWindowMade ? analysisServerWindowController.window : nil]
        return windows.compactMap { $0 }.filter { AppTabWindow.isOpen($0) }
    }

    /// The Agent window, if it has been made — for the workspace recorder.
    var agentWindowIfMade: NSWindow? { agentWindowMade ? agentWindowController.window : nil }

    /// Window ▸ Annotations: the one Annotations window, as a tab beside the
    /// dump in front when it is closed — or a window of its own when no dump
    /// window is open.
    @objc func showNotesWindow(_ sender: Any?) {
        Analytics.shared.record(.noteAction(action: .windowOpened))
        NotesWindowController.instance.show(tabbedWith: appTabAnchor)
    }

    /// The one Intel CPUID Lookup window, made the first time it is asked for.
    private(set) lazy var cpuidLookupWindowController: CPUIDLookupWindowController = {
        cpuidLookupWindowMade = true
        return CPUIDLookupWindowController()
    }()
    private var cpuidLookupWindowMade = false

    /// The CPUID Lookup window, if it has been made — for the workspace
    /// recorder.
    var cpuidLookupWindowIfMade: NSWindow? { cpuidLookupWindowMade ? cpuidLookupWindowController.window : nil }

    /// Window ▸ Intel CPUID Lookup: the processor tables, searched by CPUID,
    /// model or S-SPEC — as a tab beside the dump in front, belonging to no
    /// dump, or brought forward where it is.
    @objc func showCPUIDLookupWindow(_ sender: Any?) {
        cpuidLookupWindowController.present(tabbedWith: appTabAnchor)
    }

    @objc func showAgentSettings(_ sender: Any?) {
        settingsWindowController.showAgent(sender)
    }

    /// Settings ▸ Code Analysis, where the server and its token are set.
    @objc func showCodeAnalysisSettings(_ sender: Any?) {
        settingsWindowController.showCodeAnalysis(sender)
    }

    /// The one Analysis Server window, made the first time it is asked for.
    private lazy var analysisServerWindowController: AnalysisServerWindowController = {
        analysisServerWindowMade = true
        let controller = AnalysisServerWindowController()
        controller.serverController.showSettings = { [weak self] in self?.showCodeAnalysisSettings(nil) }
        controller.serverController.openDocuments = openDocuments
        openDocuments.register(controller.serverController.fragments)
        controller.serverController.makeSiblingTab = { [weak self, weak controller] in
            self?.makeWindow(tabbedWith: controller?.window).mainViewController
        }
        analysisServerObserver = NotificationCenter.default.addObserver(
            forName: CodeAnalysisLocation.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeAnalysisServerWithoutToken() }
        }
        return controller
    }()
    private var analysisServerWindowMade = false
    private var analysisServerObserver: NSObjectProtocol?

    /// Without a token there is no server to show: no Analysis Server tab, no
    /// command for it, as there is no cloud (`syncAnalysisServerItem`).
    /// Settings ▸ Code Analysis, where a token is entered, is always there.
    var offersAnalysisServer: Bool { NSToolbar.analysisLocation.state != .local }

    /// The token is gone: the open tab goes with it, asked first about an
    /// edited panel, as at a quit. On Cancel the tab stays with its edit.
    private func closeAnalysisServerWithoutToken() {
        guard !offersAnalysisServer, let window = analysisServerWindowIfMade,
              AppTabWindow.isOpen(window) || window.isMiniaturized else { return }
        askToClose([analysisServerWindowController.serverController], keeping: { _ in false }) { [weak self] agreed in
            // A token may have been entered while a question was up.
            guard agreed, let self, !self.offersAnalysisServer else { return }
            // Not the app's last window: that would leave nothing on screen.
            if self.windowControllers.isEmpty, !self.openAppTabWindows.contains(where: { $0 !== window }) { self.makeWindow() }
            window.close()
        }
    }

    /// The Analysis Server window, if it has been made — for the workspace
    /// recorder.
    var analysisServerWindowIfMade: NSWindow? {
        analysisServerWindowMade ? analysisServerWindowController.window : nil
    }

    /// Window ▸ Analysis Server, and a click on the server's cloud in a
    /// toolbar: the connection's state and the server's catalogue, as a tab
    /// beside the dump in front, or brought forward where it is.
    @objc func showAnalysisServerWindow(_ sender: Any?) {
        guard offersAnalysisServer else { return }
        analysisServerWindowController.present(tabbedWith: appTabAnchor)
    }

    /// Every item of the Help menu, and the ⌘? that opens the first of them.
    ///
    /// The page to open travels in the item's `representedObject`; an item
    /// without one — which no item here is, but a menu built elsewhere could be
    /// — opens the book at its first page rather than doing nothing.
    ///
    /// It lives on the app delegate because help belongs to no window: it has
    /// to work with none open, which is exactly when a new user needs it.
    ///
    /// **Not `showHelp(_:)`.** That is `NSApplication`'s own action, and
    /// `NSApplication` sits in the responder chain ahead of its delegate — so
    /// an item wired to that name never reached this method at all. AppKit
    /// answered it by looking for the help book named in the Info.plist,
    /// finding none, and putting up "Help isn't available for ByteRipper"
    /// (measured, on every item of the menu). The name is distinctive for the
    /// same reason `increaseHexFontSize` is: these dispatch to whoever answers
    /// first.
    @objc func showHelpBook(_ sender: Any?) {
        let link = (sender as? NSMenuItem)?.representedObject as? HelpLink
        HelpPresenter.show(link ?? .topic(.overview), via: .menu)
    }

    /// App ▸ About ByteRipper: the standard panel, with credits that say where
    /// the names the app shows come from. The command needs no target — like
    /// the standard command it replaces, it travels the responder chain to the
    /// app delegate.
    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: AboutCredits.text(),
        ])
    }

    /// ByteRipper ▸ Check for Update…: Sparkle asks now and answers either
    /// way. The item targets the app delegate explicitly, as Settings… does.
    @objc func checkForUpdate(_ sender: Any?) {
        UpdateController.shared.checkForUpdates()
    }

    /// Zoom In / Zoom Out (§3.2): one step of the hex font size, applied live
    /// to every open window the way the Appearance tab applies it.
    ///
    /// The commands belong to the app, not to a window: the font size is one
    /// app-wide setting, and zooming in one window while another kept its own
    /// size would be a second, invisible preference. Distinctive selector
    /// names because these dispatch through the responder chain to whoever
    /// answers first, and `zoomIn:` is a name several AppKit views use.
    @objc func increaseHexFontSize(_ sender: Any?) {
        AppearanceSettings.zoom(by: AppearanceSettings.fontSizeStep)
    }

    @objc func decreaseHexFontSize(_ sender: Any?) {
        AppearanceSettings.zoom(by: -AppearanceSettings.fontSizeStep)
    }

    /// At either end of the size range there is nothing to do, so the item
    /// dims — the pressed shortcut beeps instead of silently doing nothing.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(increaseHexFontSize(_:)):
            return AppearanceSettings.canZoom(by: AppearanceSettings.fontSizeStep)
        case #selector(decreaseHexFontSize(_:)):
            return AppearanceSettings.canZoom(by: -AppearanceSettings.fontSizeStep)
        case #selector(checkForUpdate(_:)):
            // A build made on a developer's Mac has no feed to ask.
            return UpdateController.shared.isAvailable
        case #selector(openRecentFile(_:)):
            return (menuItem.representedObject as? String).map(FileManager.default.fileExists(atPath:)) ?? false
        case #selector(clearRecentFiles(_:)):
            return !RecentFilesStore.recent.isEmpty
        case #selector(showAnalysisServerWindow(_:)):
            menuItem.isHidden = !offersAnalysisServer
            return offersAnalysisServer
        default:
            return true
        }
    }

    /// Opens Settings on the Favorites tab — **Manage Favorites…** in the Find
    /// bar's search menu (§11).
    func showFavoritePatternSettings() {
        settingsWindowController.showFavorites(nil)
    }

    #if DEBUG
    /// ⌘⇧A flips light and dark, in a debug build only: for looking at a
    /// change in both themes without a trip to Settings. Not stored — the
    /// next launch, or a change in Settings, puts the chosen theme back.
    private func installThemeToggle() {
        themeToggleMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            // By the key, not the character: in a Russian layout the same key
            // types «ф», and the shortcut is the key under the finger.
            // 0 is kVK_ANSI_A.
            guard modifiers == [.command, .shift], event.keyCode == 0 else { return event }
            let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            NSApp.appearance = NSAppearance(named: isDark ? .aqua : .darkAqua)
            return nil
        }
    }
    #endif

    /// Maps the stored theme onto `NSApp.appearance`: nil for system (follow the
    /// OS), an explicit appearance for light/dark.
    private func applyTheme() {
        NSApp.appearance = AppTheme.current.appearance
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Removes the socket file, so a relay started later finds nothing
        // there rather than a file nobody answers on.
        agentService.stop()
        // A change made a moment ago is written now, not on a turn of the run
        // loop that will not come.
        agentService.annotationTools.saveNow()
        // The agent's calls since the last summary (`UsageStatistics`).
        Analytics.shared.sendAgentCalls()
        // The last snapshot was taken and written before the quit was
        // agreed to (`applicationShouldTerminate`): nothing is written here,
        // where nothing could be waited for without stopping the main thread.
        workspaceRecorder?.stop()
        if let themeObserver {
            NotificationCenter.default.removeObserver(themeObserver)
        }
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Not while one project's windows give way to another's.
        !isSwitchingProjects
    }

    /// True while the windows of one project close for another's to open.
    var isSwitchingProjects: Bool {
        get { switchingProjects }
        set { switchingProjects = newValue }
    }

    /// ⌘Q. Every window is asked what closing it would ask — the parts it
    /// holds, then its files — one at a time, and the app goes only when all of
    /// them agree.
    ///
    /// Quit used to take everything unsaved in the app with it. The prompt each
    /// window puts up is a *close* prompt, and terminating closes nothing: no
    /// window was ever asked.
    ///
    /// Answered here where every window can answer on the spot; a window whose
    /// answer needs a sheet — an untitled file has to be given a location, a
    /// part is being put back — makes the quit wait for it instead. That wait
    /// runs its own run loop, so a window must always answer, either way: it
    /// is why the flows it goes through report a backed-out sheet as an answer
    /// rather than saying nothing.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Half a restore holds nothing of its own to ask about: the person had
        // no window to edit in, and the workspace on disk is the one it reads.
        if isRestoring { return .terminateNow }
        // A project keeps everything, the switch or not: it is a file the
        // person made to keep. The session keeps the same while the switch is
        // on. What it keeps is written first, off the main thread, and the
        // quit goes on once it is on disk.
        guard let recorder = workspaceRecorder,
              recorder.project != nil || recorder.keepsSession else {
            return askBeforeQuitting(sender, keeping: { _ in false })
        }
        recorder.recordFinal { [weak self, weak sender] in
            guard let self, let sender else { return }
            let keeper = recorder.keeper
            let reply = self.askBeforeQuitting(sender, keeping: { keeper.holdsCurrentBytes(of: $0) })
            if reply != .terminateLater { sender.reply(toApplicationShouldTerminate: reply == .terminateNow) }
        }
        return .terminateLater
    }

    /// What quitting does not ask about: with the workspace on, an untitled
    /// document, a part or a file's unsaved changes the workspace holds as
    /// they are now come back at the next launch, still unsaved
    /// (`Design/WORKSPACE_PLAN.md`, "Untitled documents"); `kept` says which,
    /// after a snapshot taken for it. Every window is then asked the rest.
    /// Agreed, the quit waits for one more snapshot — a file saved under a
    /// new name in the questions is in it by that name — and goes once it is
    /// written: the reply comes from there, never from a wait on the main
    /// thread.
    private func askBeforeQuitting(_ sender: NSApplication,
                                   keeping kept: @escaping (PaneViewModel) -> Bool) -> NSApplication.TerminateReply {
        let unsaved = tabsWithPanels.reduce(0) { $0 + $1.unsavedDocumentCount(keeping: kept) }
        // The questions below bring each window to the front in turn; the
        // workspace keeps the order the person left.
        workspaceRecorder?.freezeOrder()
        if unsaved > 1 {
            switch confirmReviewingChanges(unsaved) {
            case .alertSecondButtonReturn:  // Discard Changes
                return quitAfterLastSnapshot(sender)
            case .alertThirdButtonReturn:  // Cancel
                workspaceRecorder?.thawOrder()
                return .terminateCancel
            default:  // Review Changes…
                break
            }
        }
        var inThisCall = true
        var answer: NSApplication.TerminateReply?
        askToClose(tabsWithPanels, keeping: kept) { [weak sender, weak self] agreed in
            guard let self, let sender else { return }
            if !agreed { self.workspaceRecorder?.thawOrder() }
            let reply = agreed ? self.quitAfterLastSnapshot(sender) : .terminateCancel
            if inThisCall {
                answer = reply
            } else if !agreed {
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        inThisCall = false
        return answer ?? .terminateLater
    }

    /// The last snapshot, written before the app goes; the quit is answered
    /// once it is on disk.
    private func quitAfterLastSnapshot(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let recorder = workspaceRecorder else { return .terminateNow }
        recorder.recordFinal { [weak sender] in sender?.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    /// The one question asked before the queue of them: review, throw it all
    /// away, or stay.
    private func confirmReviewingChanges(_ count: Int) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = L("You have %1$@ documents with unsaved changes. Do you want to review these changes before quitting?", count)
        alert.informativeText = L("If you don’t review your documents, all your changes will be lost.")
        alert.addButton(withTitle: L("Review Changes…"))
        alert.addButton(withTitle: L("Discard Changes"))
        alert.addButton(withTitle: L("Cancel"))
        // Cancel in tests: quitting must never be the thing that throws work
        // away while a suite is running.
        return AppModal.present(alert, defaultInTest: .alertThirdButtonReturn)
    }

    /// The tabs that hold documents: every dump's, and the Analysis Server's
    /// with its panels of code.
    var tabsWithPanels: [any PanelDockTab] {
        var tabs: [any PanelDockTab] = windowControllers.map(\.mainViewController)
        if analysisServerWindowMade { tabs.append(analysisServerWindowController.serverController) }
        return tabs
    }

    /// Asks the tabs in `queue` one at a time, stopping at the first that
    /// says no. A tab with nothing to ask about is not brought forward.
    func askToClose(_ queue: [any PanelDockTab],
                            keeping kept: @escaping (PaneViewModel) -> Bool,
                            then done: @escaping (Bool) -> Void) {
        var rest = queue
        guard let tab = rest.first else {
            done(true)
            return
        }
        rest.removeFirst()
        guard tab.unsavedDocumentCount(keeping: kept) > 0 else {
            askToClose(rest, keeping: kept, then: done)
            return
        }
        // The questions are alerts that name a file, not a window, and a tab
        // that is not in front is a question about something nobody can see —
        // so the window being asked about comes to the front to ask it.
        tab.view.window?.makeKeyAndOrderFront(nil)
        tab.confirmClose(keeping: kept) { [weak self] agreed in
            guard agreed, let self else {
                done(agreed)
                return
            }
            self.askToClose(rest, keeping: kept, then: done)
        }
    }
}
