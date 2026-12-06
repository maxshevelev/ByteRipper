import Cocoa
import HelpUI
import Localization

/// When to ask about a newer version, and whether to offer it — the rules,
/// apart from AppKit and the network, so a test can state them.
///
/// - The app asks at launch, and then once a day while it runs — but only
///   while it is the active app: a check that ends in a question must not
///   reach a bench that is looking at something else.
/// - A version is offered once. Whatever the answer, the same version is
///   never offered again; the next one is.
struct UpdateOfferPolicy {
    /// How long a check holds before the next one is due.
    static let interval: TimeInterval = 24 * 60 * 60

    static func isDue(lastCheck: Date?, now: Date) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval
    }

    /// Whether `release` is to be offered: newer than the build running, and
    /// newer than the last version offered.
    static func shouldOffer(_ release: Release, running: AppVersion?, alreadyOffered: AppVersion?) -> Bool {
        guard let running, release.isNewer(than: running) else { return false }
        if let alreadyOffered, release.version <= alreadyOffered { return false }
        return true
    }
}

/// Asks github.com whether a newer version is published and offers it, once
/// per version (`UpdateOfferPolicy`).
///
/// The offer is a dialog with the version, the opening paragraph of its
/// release notes — the same paragraph the landing screen shows — and a button
/// to its page, where the download is. The app does not download or install
/// anything itself: it is ad-hoc signed and installed by hand from a `.dmg`.
///
/// A check that fails says nothing, as the landing screen's does: offline is
/// the normal state of a bench.
@MainActor
final class UpdateChecker {
    /// The one the app runs; nil under test.
    static var shared: UpdateChecker?

    /// The defaults key holding the last version offered.
    static let offeredVersionKey = "UpdateOfferedVersion"

    private let source: ReleaseSource
    private let defaults: UserDefaults
    private let running: () -> AppVersion?
    private let now: () -> Date
    private let isActive: () -> Bool
    /// Whether something already holds the user — a modal panel or alert, or
    /// a sheet on the key window. The offer is not stacked over it; it waits.
    private let isBusy: () -> Bool
    /// Shows the offer and returns when it is answered.
    private let present: (Release, AppVersion) -> Void
    /// Tells the answer of a check someone asked for: a title and a sentence.
    private let inform: (String, String) -> Void

    private(set) var lastCheck: Date?
    private var checking = false
    /// Check for Update… is waiting for its answer: a scheduled check that
    /// gets the same answer leaves it to that one to show.
    private var askedByHand = false
    /// One of this checker's dialogs is on screen. `runModal` spins the main
    /// run loop, so a check finishing meanwhile must not put a second one
    /// over it.
    private(set) var presenting = false
    /// The request both kinds of check share while it runs.
    private var answerTask: Task<Release?, Error>?
    /// A release found while the app was in the background or busy with a
    /// modal or a sheet, offered when it comes forward or on the next tick.
    private(set) var pending: Release?
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?

    init(source: ReleaseSource,
         defaults: UserDefaults,
         running: @escaping () -> AppVersion? = { .current },
         now: @escaping () -> Date = Date.init,
         isActive: @escaping () -> Bool = { NSApp.isActive },
         isBusy: @escaping () -> Bool = { NSApp.modalWindow != nil || NSApp.keyWindow?.attachedSheet != nil },
         present: ((Release, AppVersion) -> Void)? = nil,
         inform: ((String, String) -> Void)? = nil) {
        self.source = source
        self.defaults = defaults
        self.running = running
        self.now = now
        self.isActive = isActive
        self.isBusy = isBusy
        self.present = present ?? UpdateChecker.showOffer
        self.inform = inform ?? UpdateChecker.showAnswer
    }

    /// Checks now — the launch — and from then on whenever the app is active
    /// and a day has passed: on coming forward, and on an hourly tick for an
    /// app that stays in front.
    func start() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appBecameActive() }
        })
        let timer = Timer(timeInterval: 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        timer.tolerance = 5 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        Task { await check() }
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        timer?.invalidate()
        timer = nil
    }

    var offeredVersion: AppVersion? {
        defaults.string(forKey: Self.offeredVersionKey).flatMap(AppVersion.init)
    }

    func appBecameActive() {
        offerPendingIfActive()
        checkIfDue()
    }

    /// An offer that waited, and a check, when the app is in front and the
    /// last answer is a day old.
    func checkIfDue() {
        offerPendingIfActive()
        guard isActive(), UpdateOfferPolicy.isDue(lastCheck: lastCheck, now: now()) else { return }
        Task { await check() }
    }

    /// The newest release, asked once for any number of callers waiting at
    /// the same time.
    private func latestAnswer() async throws -> Release? {
        if let answerTask { return try await answerTask.value }
        let source = source
        let task = Task { try await source.refreshedLatestRelease() }
        answerTask = task
        defer { if answerTask == task { answerTask = nil } }
        return try await task.value
    }

    /// Shows one dialog, and marks that one is on screen while it is.
    private func showing(_ body: () -> Void) {
        presenting = true
        defer { presenting = false }
        body()
    }

    /// Asks the source and offers what it answers, if that is to be offered.
    func check() async {
        guard !checking, !askedByHand else { return }
        checking = true
        defer { checking = false }
        // Only an answer starts the day: a check that could not be made — a
        // bench offline at launch — is tried again on the next tick.
        // `try?` would fold "could not ask" and "nothing published" into one
        // nil; they differ here.
        let answer: Release?
        do {
            answer = try await latestAnswer()
        } catch {
            return
        }
        lastCheck = now()
        // Check for Update… was chosen while this one waited: it has the same
        // answer and shows it.
        guard !askedByHand else { return }
        guard let release = answer,
              UpdateOfferPolicy.shouldOffer(release, running: running(), alreadyOffered: offeredVersion)
        else { return }
        pending = release
        offerPendingIfActive()
    }

    /// Check for Update…: asked now, whatever the day, and answered either
    /// way — a newer version is offered even if it was offered before, since
    /// this time someone asked.
    ///
    /// With one of these dialogs already on screen, or the same question
    /// already asked by hand, it does nothing: the answer is on its way or in
    /// front of the reader.
    func checkNow() async {
        guard !presenting, !askedByHand, let running = running() else { return }
        askedByHand = true
        defer { askedByHand = false }
        let answer: Release?
        do {
            answer = try await latestAnswer()
        } catch {
            guard !presenting else { return }
            showing { inform(L("Could Not Check for Updates"), Self.failure(error)) }
            return
        }
        lastCheck = now()
        guard !presenting else { return }
        guard let release = answer, release.isNewer(than: running) else {
            showing { inform(L("No Update Available"), L("%1$@ is the latest version.", "ByteRipper \(running.text)")) }
            return
        }
        pending = nil
        defaults.set(release.version.text, forKey: Self.offeredVersionKey)
        showing { present(release, running) }
    }

    /// Why a check failed, in the words of the Windows edition: a network
    /// that is down is the reader's to look at, a spent limit only has to
    /// wait, and an error answer is GitHub's own trouble.
    static func failure(_ error: Error) -> String {
        if case ReleaseCheckError.badResponse(let status) = error {
            if status == 403 || status == 429 {
                return L("GitHub is limiting requests from this network for now. Try again in about an hour.")
            }
            return L("github.com answered %1$@. Try again in a few minutes.", String(status))
        }
        return L("github.com could not be reached. Check the internet connection and try again.")
    }

    private static func showAnswer(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: L("OK"))
        alert.runModal()
    }

    private func offerPendingIfActive() {
        guard !presenting, let release = pending, isActive(), !isBusy(), let running = running() else { return }
        pending = nil
        // Recorded before the dialog: the answer does not matter, the
        // version has been offered.
        defaults.set(release.version.text, forKey: Self.offeredVersionKey)
        showing { present(release, running) }
    }

    // help: app.update-offer
    private static func showOffer(_ release: Release, running: AppVersion) {
        let alert = NSAlert()
        alert.messageText = L("ByteRipper %1$@ is available", release.version.text)
        var info = L("You have version %1$@.", running.text)
        if let summary = release.summary {
            info += "\n\n" + summary
        }
        alert.informativeText = info
        alert.addButton(withTitle: L("Open Release Page"))
        alert.addButton(withTitle: L("Later"))
        ControlHelp.describe(alert.buttons[0], L("Open the page of version %1$@ on GitHub, where the download is",
                                                 release.version.text))
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(release.page)
        }
    }
}
