import XCTest
@testable import ByteRipper

/// The update offer: asked at launch and once a day while the app is in
/// front, and each version offered once.
@MainActor
final class UpdateCheckerTests: XCTestCase {
    private final class Source: ReleaseSource, @unchecked Sendable {
        struct Offline: Error {}
        var release: Release?
        var offline = false
        var asked = 0
        /// When set, an answer waits until the test opens it.
        var held: CheckedContinuation<Void, Never>?
        var holds = false
        func latestRelease() async throws -> Release? {
            asked += 1
            if holds { await withCheckedContinuation { held = $0 } }
            if offline { throw Offline() }
            return release
        }
        func open() {
            holds = false
            held?.resume()
            held = nil
        }
    }

    private var defaults: UserDefaults!
    private let suite = "UpdateCheckerTests"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func release(_ version: String, body: String? = "Bookmarks travel with the file.\n\n### More") -> Release {
        Release(version: AppVersion(version)!, page: URL(string: "https://github.com/x/y/releases/tag/v\(version)")!,
                body: body)
    }

    func testPolicyOffersANewerVersionOnce() {
        let running = AppVersion("0.9.0")
        XCTAssertTrue(UpdateOfferPolicy.shouldOffer(release("0.9.1"), running: running, alreadyOffered: nil))
        XCTAssertFalse(UpdateOfferPolicy.shouldOffer(release("0.9.0"), running: running, alreadyOffered: nil))
        XCTAssertFalse(UpdateOfferPolicy.shouldOffer(release("0.9.1"), running: running,
                                                     alreadyOffered: AppVersion("0.9.1")))
        XCTAssertTrue(UpdateOfferPolicy.shouldOffer(release("0.9.2"), running: running,
                                                    alreadyOffered: AppVersion("0.9.1")))
        XCTAssertFalse(UpdateOfferPolicy.shouldOffer(release("0.9.1"), running: nil, alreadyOffered: nil),
                       "no version to compare with, no offer")
    }

    func testPolicyIsDueOnceADay() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        XCTAssertTrue(UpdateOfferPolicy.isDue(lastCheck: nil, now: start))
        XCTAssertFalse(UpdateOfferPolicy.isDue(lastCheck: start, now: start.addingTimeInterval(23 * 3600)))
        XCTAssertTrue(UpdateOfferPolicy.isDue(lastCheck: start, now: start.addingTimeInterval(24 * 3600)))
    }

    /// The same version is offered once, across checks and across launches.
    func testAVersionIsOfferedOnce() async {
        let source = Source()
        source.release = release("0.9.1")
        var offered: [(String, String)] = []
        let make = {
            UpdateChecker(source: source, defaults: self.defaults, running: { AppVersion("0.9.0") },
                          isActive: { true }, present: { offered.append(($0.version.text, $1.text)) })
        }
        let checker = make()
        await checker.check()
        await checker.check()
        await make().check()   // the next launch
        XCTAssertEqual(offered.map(\.0), ["0.9.1"])
        XCTAssertEqual(offered.first?.1, "0.9.0")

        source.release = release("0.9.2")
        await checker.check()
        XCTAssertEqual(offered.map(\.0), ["0.9.1", "0.9.2"])
    }

    /// Found while the app was behind another, the offer waits for it to
    /// come forward.
    func testTheOfferWaitsForTheAppToBeActive() async {
        let source = Source()
        source.release = release("1.0")
        var active = false
        var offered = 0
        let checker = UpdateChecker(source: source, defaults: defaults, running: { AppVersion("0.9") },
                                    isActive: { active }, present: { _, _ in offered += 1 })
        await checker.check()
        XCTAssertEqual(offered, 0)
        XCTAssertNotNil(checker.pending)
        XCTAssertNil(checker.offeredVersion, "not offered yet, so not recorded")

        active = true
        checker.appBecameActive()
        XCTAssertEqual(offered, 1)
        XCTAssertEqual(checker.offeredVersion, AppVersion("1.0"))
    }

    /// The daily check runs only when a day has passed and the app is in
    /// front.
    func testTheDailyCheckNeedsADayAndTheFocus() async {
        let source = Source()
        var clock = Date(timeIntervalSinceReferenceDate: 0)
        var active = true
        let checker = UpdateChecker(source: source, defaults: defaults, running: { AppVersion("0.9") },
                                    now: { clock }, isActive: { active }, present: { _, _ in })
        await checker.check()                      // launch
        XCTAssertEqual(source.asked, 1)

        clock = clock.addingTimeInterval(12 * 3600)
        checker.checkIfDue()
        await Task.yield()
        XCTAssertEqual(source.asked, 1, "half a day: not due")

        clock = clock.addingTimeInterval(13 * 3600)
        active = false
        checker.checkIfDue()
        await Task.yield()
        XCTAssertEqual(source.asked, 1, "due, but the app is behind another")

        active = true
        checker.checkIfDue()
        for _ in 0..<20 where source.asked < 2 { await Task.yield() }
        XCTAssertEqual(source.asked, 2)
    }

    /// A check that could not be made does not start the day: the next tick
    /// asks again.
    func testAFailedCheckIsRetriedOnTheNextTick() async {
        let source = Source()
        source.offline = true
        var clock = Date(timeIntervalSinceReferenceDate: 0)
        let checker = UpdateChecker(source: source, defaults: defaults, running: { AppVersion("0.9") },
                                    now: { clock }, isActive: { true }, present: { _, _ in })
        await checker.check()                      // launch, offline
        XCTAssertNil(checker.lastCheck)

        source.offline = false
        clock = clock.addingTimeInterval(3600)
        checker.checkIfDue()
        for _ in 0..<20 where source.asked < 2 { await Task.yield() }
        XCTAssertEqual(source.asked, 2, "an hour later it asks again")
    }

    /// The offer is not stacked over a modal panel or a sheet; it waits for
    /// the next tick.
    func testTheOfferWaitsWhileSomethingModalIsUp() async {
        let source = Source()
        source.release = release("1.0")
        var busy = true
        var offered = 0
        let checker = UpdateChecker(source: source, defaults: defaults, running: { AppVersion("0.9") },
                                    isActive: { true }, isBusy: { busy }, present: { _, _ in offered += 1 })
        await checker.check()
        XCTAssertEqual(offered, 0)
        XCTAssertNotNil(checker.pending)

        busy = false
        checker.checkIfDue()
        XCTAssertEqual(offered, 1)
        XCTAssertNil(checker.pending)
    }

    /// The daily check is asked of github.com again, not answered by what
    /// the landing screen's earlier question left held.
    func testTheRefreshedReleaseIsNotTheHeldOne() async throws {
        final class Box: @unchecked Sendable { var version = "0.9.1" }
        let box = Box()
        let releases = GitHubReleases(fetch: {
            Release(version: AppVersion(box.version)!, page: URL(string: "https://github.com")!)
        })
        let first = try await releases.latestRelease()
        XCTAssertEqual(first?.version.text, "0.9.1")

        box.version = "0.9.2"
        let refreshed = try await releases.refreshedLatestRelease()
        XCTAssertEqual(refreshed?.version.text, "0.9.2")
        let held = try await releases.latestRelease()
        XCTAssertEqual(held?.version.text, "0.9.2", "and the landing screen gets it too")
    }

    /// Check for Update… answers either way, and offers a version again
    /// even if it was offered before.
    func testCheckNowAnswersEitherWay() async {
        let source = Source()
        var offered: [String] = []
        var told: [String] = []
        let checker = UpdateChecker(source: source, defaults: defaults, running: { AppVersion("0.9") },
                                    isActive: { true }, present: { r, _ in offered.append(r.version.text) },
                                    inform: { title, _ in told.append(title) })
        source.release = release("0.9")
        await checker.checkNow()
        XCTAssertEqual(told, ["No Update Available"])

        source.release = release("1.0")
        await checker.check()
        await checker.checkNow()
        XCTAssertEqual(offered, ["1.0", "1.0"], "asked for, it is offered again")

        source.offline = true
        await checker.checkNow()
        XCTAssertEqual(told.last, "Could Not Check for Updates")
    }

    func testFailureSentences() {
        XCTAssertTrue(UpdateChecker.failure(ReleaseCheckError.badResponse(status: 403)).contains("limiting"))
        XCTAssertTrue(UpdateChecker.failure(ReleaseCheckError.badResponse(status: 502)).contains("502"))
        XCTAssertTrue(UpdateChecker.failure(URLError(.notConnectedToInternet)).contains("could not be reached"))
    }

    /// A dialog shown the way `runModal` shows it: the main run loop spins
    /// while it is up, so what finishes meanwhile runs under it.
    private func modal(_ depth: inout Int, _ deepest: inout Int, _ spin: TimeInterval = 0.3) {
        depth += 1
        deepest = max(deepest, depth)
        let until = Date().addingTimeInterval(spin)
        while Date() < until { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        depth -= 1
    }

    /// A scheduled check and Check for Update… waiting on the same answer
    /// show it once.
    func testAScheduledCheckAndCheckNowShowOneDialog() async {
        let source = Source()
        source.release = release("1.0")
        source.holds = true
        var depth = 0, deepest = 0, shown = 0
        let checker = UpdateChecker(source: source, defaults: defaults, running: { AppVersion("0.9") },
                                    isActive: { true }, isBusy: { false },
                                    present: { _, _ in shown += 1; self.modal(&depth, &deepest) },
                                    inform: { _, _ in shown += 1; self.modal(&depth, &deepest) })
        let scheduled = Task { await checker.check() }
        for _ in 0..<50 where source.held == nil { await Task.yield() }
        let byHand = Task { await checker.checkNow() }
        for _ in 0..<50 { await Task.yield() }
        source.open()
        await scheduled.value
        await byHand.value
        XCTAssertEqual(shown, 1)
        XCTAssertEqual(deepest, 1)
        XCTAssertEqual(source.asked, 1, "one request for both")
    }

    /// While a dialog is up the checker says so — the flag that keeps the
    /// offer and Check for Update… from putting a second one over it.
    func testTheCheckerKnowsADialogIsUp() async {
        let source = Source()
        source.release = release("1.0")
        var checker: UpdateChecker!
        var seen: [Bool] = []
        checker = UpdateChecker(source: source, defaults: defaults, running: { AppVersion("0.9") },
                                isActive: { true }, isBusy: { false },
                                present: { _, _ in seen.append(checker.presenting) },
                                inform: { _, _ in seen.append(checker.presenting) })
        await checker.check()
        await checker.checkNow()
        XCTAssertEqual(seen, [true, true])
        XCTAssertFalse(checker.presenting)
    }
}
