import Analytics
import AnalyticsPostHog
import Cocoa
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

    /// How the Tools item `item` was chosen: from the toolbar's pull-down, or
    /// from the menu bar by a click or by its key.
    static func toolRoute(of item: NSMenuItem) -> AnalyticsEvent.ToolRoute {
        guard isInMenuBar(item) else { return .toolbar }
        return NSApp.currentEvent?.type == .keyDown ? .key : .menu
    }
}
