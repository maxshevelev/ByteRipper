import Analytics
import Cocoa
import Localization

/// The app's side of the anonymous usage statistics (`Design/ANALYTICS.md`):
/// where they go, the question asked once, and the menu commands — the one
/// source of events that needs no call at its site.
///
/// Nothing is sent before the user agrees, and a build with no project token
/// sends nothing and never asks.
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

    private static var menuObserver: NSObjectProtocol?

    /// Called once at launch. `sending` is false in the test host, which must
    /// never reach PostHog nor be asked.
    static func start(sending: Bool) {
        let sink: AnalyticsSink? = !sending || projectToken.isEmpty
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
            guard let item = notification.userInfo?["MenuItem"] as? NSMenuItem,
                  let id = item.identifier?.rawValue, MenuCommand.isCommandID(id) else { return }
            let route: AnalyticsEvent.CommandRoute = NSApp.currentEvent?.type == .keyDown ? .key : .menu
            MainActor.assumeIsolated {
                Analytics.shared.record(.commandUsed(command: id, via: route))
            }
        }
        // The question waits for the first window to be up, so it is not the
        // first thing a new user sees, nor lost behind a window being restored.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { askOnceIfUndecided() }
    }

    /// Asks once — at the first launch of a build that can send — whether
    /// statistics may be sent. Closing the question without an answer is a no;
    /// Settings ▸ General changes it later.
    static func askOnceIfUndecided() {
        let analytics = Analytics.shared
        guard analytics.isAvailable, analytics.consent == .undecided, NSApp.modalWindow == nil else { return }
        // help: alert.usage-statistics
        let alert = NSAlert()
        alert.messageText = L("Send anonymous usage statistics?")
        alert.informativeText = L("ByteRipper can tell its author which commands and tools are used, the approximate size of opened files and the country you work from. File names, contents, addresses and anything you type are never sent. You can change this at any time in Settings ▸ General.")
        alert.addButton(withTitle: L("Send Statistics"))
        alert.addButton(withTitle: L("Don't Send"))
        let answer = alert.runModal()
        analytics.setConsent(answer == .alertFirstButtonReturn ? .granted : .declined)
    }
}
