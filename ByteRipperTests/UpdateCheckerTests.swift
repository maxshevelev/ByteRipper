import XCTest
@testable import ByteRipper

/// The update offer: asked at launch and once a day while the app is in
/// front, and each version offered once.
@MainActor
final class UpdateCheckerTests: XCTestCase {
    private final class Source: ReleaseSource, @unchecked Sendable {
        var release: Release?
        var asked = 0
        func latestRelease() async throws -> Release? {
            asked += 1
            return release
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
}
