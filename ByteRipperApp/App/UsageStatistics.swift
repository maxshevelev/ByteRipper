import Analytics
import AnalyticsPostHog
import Cocoa
import ToolModuleKit
import CodeView
import Localization

/// The app's side of the anonymous usage statistics (`Design/ANALYTICS.md`):
/// where they go, and the menu commands — the one source of events that needs
/// no call at its site.
///
/// Sent unless switched off in Settings ▸ General; a Debug build, and a build
/// with no project token, send nothing.
@MainActor
enum UsageStatistics {
    /// The PostHog project's token (`phc_…`). Public by PostHog's design — it
    /// can only send events, not read them. Empty: statistics are off.
    static let projectToken = "phc_oAgeUoiUcPhX7ETgzCFYx3FRpREqwWgi4WcDcap9AJoY"
    /// The project's ingestion host: the EU cloud.
    static let host = "https://eu.i.posthog.com"

    /// What the edition is called in the statistics; the web edition sends
    /// `web`, its desktop build `windows`.
    static let edition = "macos"

    /// Whether this build sends at all. Not a Debug build: its launches, its
    /// crashes and the commands tried while developing are not anybody's use
    /// of the app. The gate and the menu observer still run, so the Settings
    /// switch and the events are tried the same in both.
    #if DEBUG
    static let buildSends = false
    #else
    static let buildSends = true
    #endif

    private static var menuObserver: NSObjectProtocol?
    private static var agentSummaryTimer: Timer?

    /// How often the agent's tool calls go as a summary, when there were any
    /// since the last one; the rest go at quit.
    static let agentSummaryInterval: TimeInterval = 10 * 60

    /// Called once at launch. `sending` is false in the test host, which must
    /// never reach PostHog.
    static func start(sending: Bool) {
        let sink: AnalyticsSink? = !sending || !buildSends || projectToken.isEmpty
            ? nil : PostHogSink(projectToken: projectToken, host: host)
        Analytics.configure(sink: sink, defaults: AppDefaults.store, superProperties: [
            "edition": .string(edition),
            "app_language": .string(Localization.appLanguage.rawValue),
        ])
        // A menu item's action, from a click or from its key equivalent, posts
        // this; every command of the menu bar carries its `MenuCommandID` as
        // the item's identifier. Items without one — Open Recent's files, the
        // Window menu's windows — are not commands and are not counted.
        agentSummaryTimer = Timer.scheduledTimer(withTimeInterval: agentSummaryInterval, repeats: true) { _ in
            MainActor.assumeIsolated {
                if Analytics.shared.hasAgentCalls { Analytics.shared.sendAgentCalls() }
            }
        }
        menuObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didSendActionNotification, object: nil, queue: .main
        ) { notification in
            let item = notification.userInfo?["MenuItem"] as? NSMenuItem
            // Posted on the main queue: the menu bar and the current event
            // are read where they live.
            MainActor.assumeIsolated {
                guard let item, let id = item.identifier?.rawValue, MenuCommand.isCommandID(id),
                      isInMenuBar(item) else { return }
                // `key` also when an open menu is walked with the arrows and
                // Return: that is the keyboard too.
                let route: AnalyticsEvent.CommandRoute = NSApp.currentEvent?.type == .keyDown ? .key : .menu
                Analytics.shared.record(.commandUsed(command: id, via: route))
            }
        }
    }

    /// Whether `item` is in the menu bar, rather than in a pull-down built
    /// from the same items — the toolbar's Tools, whose rows carry the Tools
    /// menu's command identifiers but are counted as `tool_opened` from the
    /// toolbar, not as commands.
    static func isInMenuBar(_ item: NSMenuItem) -> Bool {
        guard let bar = NSApp.mainMenu, var menu = item.menu else { return false }
        while let parent = menu.supermenu { menu = parent }
        return menu === bar
    }

    /// A button of a window's toolbar was clicked: counted as the menu bar's
    /// command with the same action, from the toolbar. A button no command
    /// of the menu bar shares — the Tools pull-down's rows, counted as
    /// `tool_opened` — is not counted here.
    static func toolbarAction(_ action: Selector) {
        guard let id = commandID(for: action) else { return }
        Analytics.shared.record(.commandUsed(command: id, via: .toolbar))
    }

    /// The `MenuCommandID` of the menu bar's item that sends `action` — the
    /// first one: an action several items share (`activateTool`,
    /// `setWordSize`) would name only that one, and no toolbar button sends
    /// either.
    static func commandID(for action: Selector) -> String? {
        func search(_ menu: NSMenu) -> String? {
            for item in menu.items {
                if item.action == action, let id = item.identifier?.rawValue, MenuCommand.isCommandID(id) { return id }
                if let submenu = item.submenu, let id = search(submenu) { return id }
            }
            return nil
        }
        return NSApp.mainMenu.flatMap(search)
    }

    /// How the Tools item `item` was chosen: from the toolbar's pull-down, or
    /// from the menu bar by a click or by its key.
    static func toolRoute(of item: NSMenuItem) -> AnalyticsEvent.ToolRoute {
        guard isInMenuBar(item) else { return .toolbar }
        return NSApp.currentEvent?.type == .keyDown ? .key : .menu
    }
}

extension UsageStatistics {
    /// The settings in force, sent once a launch, after the workspace is back
    /// (`settings_state`).
    static func sendSettingsState(_ app: AppDelegate) {
        // The test host sends nothing, and its agent service is not to be made.
        guard !MainViewController.isRunningTests else { return }
        let service = app.agentService
        let notes = service.annotationTools.all()
        let state = SettingsState(
            languageExplicit: Localization.choice != .system,
            theme: {
                switch AppTheme.current {
                case .system: return .system
                case .light: return .light
                case .dark: return .dark
                }
            }(),
            appearance: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light,
            sessionRestore: WorkspaceSettings.restoresWorkspace,
            agentEnabled: service.isEnabled,
            agentEdits: service.editsAllowed,
            agentLaunchesApp: AgentClientConfiguration.launchesApp,
            agentKeptDumps: service.backgroundFileLimit,
            reviewReadiness: CodeReadinessDisplay.showsReadiness,
            newMarks: CodeRevisionSeen.tracksNewMarks,
            layout: LayoutSettings.isVertical ? .leftRight : .topBottom,
            wordSize: WordSize.current.rawValue,
            warnShiftingEdits: EditingSettings.warnsBeforeShiftingEdits,
            undoHistoryMiB: EditingSettings.undoHistoryMiB,
            undoSteps: EditingSettings.undoSteps,
            patternsScope: FavoritePatternStore.sharedFolder == nil ? .local : .shared,
            patternsCount: FavoritePatternStore.favorites.count,
            notesByPerson: notes.filter { $0.author == .person }.count,
            notesByAgent: notes.filter { $0.author == .agent }.count,
            projectOpen: app.currentProject != nil)
        Analytics.shared.record(.settingsState(state))
    }
}
