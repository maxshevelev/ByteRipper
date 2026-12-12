import Cocoa
import Sparkle

/// The app's updater: Sparkle, with its own windows — the offer with the
/// release notes, the download with its progress bar, the check of the
/// EdDSA signature, and Install and Relaunch.
///
/// Only a build whose Info.plist names a feed has one (`SUFeedURL`, which
/// only `Skills/release` fills), so a local build never offers to replace
/// itself with a published release. Nothing runs under test.
///
/// When it asks:
/// - at every launch, once the session is back in full (`start()`, called by
///   the app delegate after the restore), so the offer is not covered by the
///   windows the restore brings forward;
/// - then once a day while the app runs (`SUScheduledCheckInterval`).
///
/// A version the reader skips (**Skip This Version**) is not offered again;
/// **Remind Me Later** offers it at the next check. **Check for Update…**
/// always asks and always answers.
@MainActor
final class UpdateController: NSObject {
    static let shared = UpdateController()

    private var controller: SPUStandardUpdaterController?
    private var started = false

    /// Whether this build has an updater at all.
    var isAvailable: Bool { controller != nil }

    private override init() {
        super.init()
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
        guard let feed, !feed.isEmpty, !AppDefaults.isUnderTest else { return }
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil,
                                                  userDriverDelegate: nil)
    }

    /// Starts the updater and asks at once: the launch's check. Called once
    /// the workspace is restored.
    // help: app.update-offer
    func start() {
        guard let controller, !started else { return }
        started = true
        controller.startUpdater()
        controller.updater.checkForUpdatesInBackground()
    }

    /// ByteRipper ▸ Check for Update….
    /// Chosen before the restore has finished, it starts the updater itself:
    /// someone asked.
    func checkForUpdates() {
        guard let controller else { return }
        if !started {
            started = true
            controller.startUpdater()
        }
        controller.checkForUpdates(nil)
    }
}
