import XCTest
@testable import Analytics

@MainActor
private final class RecordingSink: AnalyticsSink {
    var started: [[String: AnalyticsValue]] = []
    var stopped = 0
    var captured: [(String, [String: AnalyticsValue])] = []

    func start(superProperties: [String: AnalyticsValue]) { started.append(superProperties) }
    func stop() { stopped += 1 }
    func capture(_ name: String, properties: [String: AnalyticsValue]) { captured.append((name, properties)) }
}

@MainActor
final class AnalyticsTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "AnalyticsTests"

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suite)
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testNothingIsSentUntilTheUserAgrees() {
        let sink = RecordingSink()
        let analytics = Analytics(sink: sink, defaults: defaults)
        XCTAssertEqual(analytics.consent, .undecided)
        analytics.record(.toolOpened(tool: "dev.maxik.tool.fit"))
        XCTAssertTrue(sink.captured.isEmpty)
        XCTAssertTrue(sink.started.isEmpty)

        analytics.setConsent(.granted)
        XCTAssertEqual(sink.started.count, 1)
        analytics.record(.toolOpened(tool: "dev.maxik.tool.fit"))
        XCTAssertEqual(sink.captured.map(\.0), ["tool_opened"])
    }

    func testDecliningStopsSendingAndForgets() {
        let sink = RecordingSink()
        let analytics = Analytics(sink: sink, defaults: defaults)
        analytics.setConsent(.granted)
        analytics.setConsent(.declined)
        XCTAssertEqual(sink.stopped, 1)
        analytics.record(.findUsed(kind: .smart))
        XCTAssertTrue(sink.captured.isEmpty)
    }

    func testDecliningFromUndecidedHasNothingToStop() {
        let sink = RecordingSink()
        let analytics = Analytics(sink: sink, defaults: defaults)
        analytics.setConsent(.declined)
        XCTAssertEqual(sink.stopped, 0)
        XCTAssertEqual(analytics.consent, .declined)
    }

    func testAnAgreementGivenAtAnEarlierLaunchStartsAtConfigure() {
        defaults.set(AnalyticsConsent.granted.rawValue, forKey: Analytics.consentKey)
        let sink = RecordingSink()
        Analytics.configure(sink: sink, defaults: defaults, superProperties: ["edition": .string("macos")])
        XCTAssertEqual(sink.started, [["edition": .string("macos")]])
        Analytics.configure(sink: nil, defaults: defaults, superProperties: [:])
    }

    func testWithoutASinkNothingIsAvailable() {
        let analytics = Analytics(sink: nil, defaults: defaults)
        XCTAssertFalse(analytics.isAvailable)
        analytics.setConsent(.granted)
        analytics.record(.findUsed(kind: .pattern))  // must not crash
    }

    func testACommandRepeatedQuicklyCountsOnce() {
        let sink = RecordingSink()
        let analytics = Analytics(sink: sink, defaults: defaults)
        analytics.setConsent(.granted)
        var time = Date(timeIntervalSince1970: 0)
        analytics.now = { time }
        analytics.record(.commandUsed(command: "menu.edit.find-next", via: .key))
        time += 1
        analytics.record(.commandUsed(command: "menu.edit.find-next", via: .key))
        time += 1.5
        analytics.record(.commandUsed(command: "menu.edit.find-next", via: .key))  // still within 2 s of the last
        analytics.record(.commandUsed(command: "menu.edit.undo", via: .key))
        time += 3
        analytics.record(.commandUsed(command: "menu.edit.undo", via: .menu))
        XCTAssertEqual(sink.captured.map { $0.1["command"] },
                       [.string("menu.edit.find-next"), .string("menu.edit.undo"), .string("menu.edit.undo")])
    }

    func testAnythingButAnIdentifierIsDropped() {
        let sink = RecordingSink()
        let analytics = Analytics(sink: sink, defaults: defaults)
        analytics.setConsent(.granted)
        analytics.record(.commandUsed(command: "Edit ▸ Find", via: .menu))
        analytics.record(.commandUsed(command: "dev.maxik.tool.fit", via: .menu))
        analytics.record(.toolOpened(tool: "/Users/someone/dump.bin"))
        analytics.record(.toolOpened(tool: String(repeating: "a", count: 65)))
        XCTAssertTrue(sink.captured.isEmpty)
    }

    func testTheEventsCarryTheContractsNamesAndValues() {
        XCTAssertEqual(AnalyticsEvent.commandUsed(command: "menu.edit.find", via: .menu).properties,
                       ["command": .string("menu.edit.find"), "via": .string("menu")])
        XCTAssertEqual(AnalyticsEvent.fileOpened(size: .upTo16MB, comparing: true).name, "file_opened")
        XCTAssertEqual(AnalyticsEvent.fileOpened(size: .upTo16MB, comparing: true).properties,
                       ["size": .string("up_to_16mb"), "comparing": .bool(true)])
        XCTAssertEqual(AnalyticsEvent.findUsed(kind: .code).properties, ["kind": .string("code")])
    }

    func testSizeBucketsFollowTheChipSizesInclusively() {
        let mib: UInt64 = 1024 * 1024
        XCTAssertEqual(FileSizeBucket(bytes: 0), .upTo1MB)
        XCTAssertEqual(FileSizeBucket(bytes: 128 * 1024), .upTo1MB)
        XCTAssertEqual(FileSizeBucket(bytes: mib), .upTo1MB)
        XCTAssertEqual(FileSizeBucket(bytes: mib + 1), .upTo4MB)
        XCTAssertEqual(FileSizeBucket(bytes: 8 * mib), .upTo8MB)
        XCTAssertEqual(FileSizeBucket(bytes: 16 * mib), .upTo16MB)
        XCTAssertEqual(FileSizeBucket(bytes: 32 * mib), .upTo32MB)
        XCTAssertEqual(FileSizeBucket(bytes: 32 * mib + 1), .over32MB)
    }
}
