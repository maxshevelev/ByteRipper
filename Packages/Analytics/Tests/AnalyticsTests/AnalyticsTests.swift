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

    func testSentUnlessSwitchedOff() {
        let sink = RecordingSink()
        let analytics = Analytics(sink: sink, defaults: defaults)
        XCTAssertTrue(analytics.isEnabled, "on until the user switches it off")
        analytics.record(.toolOpened(tool: "dev.maxik.tool.fit", via: .menu))
        XCTAssertEqual(sink.captured.map(\.0), ["tool_opened"])
    }

    func testSwitchingOffStopsSendingAndForgets() {
        let sink = RecordingSink()
        let analytics = Analytics(sink: sink, defaults: defaults)
        analytics.setEnabled(false)
        XCTAssertEqual(sink.stopped, 1)
        analytics.record(.findUsed(kind: .smart))
        XCTAssertTrue(sink.captured.isEmpty)

        analytics.setEnabled(true)
        XCTAssertEqual(sink.started.count, 1)
        analytics.record(.findUsed(kind: .smart))
        XCTAssertEqual(sink.captured.count, 1)
    }

    func testNothingIsRecordedWhileTheAppActsForAnAgent() {
        let sink = RecordingSink()
        let analytics = Analytics(sink: sink, defaults: defaults)
        analytics.withoutRecording {
            analytics.record(.fileOpened(size: .upTo1MB, comparing: false))
            analytics.withoutRecording { analytics.record(.findUsed(kind: .smart)) }
            analytics.record(.findUsed(kind: .pattern))
        }
        XCTAssertTrue(sink.captured.isEmpty)
        analytics.record(.findUsed(kind: .code))
        XCTAssertEqual(sink.captured.map(\.0), ["find_used"])
    }

    func testSettingTheSameValueAgainDoesNothing() {
        let sink = RecordingSink()
        let analytics = Analytics(sink: sink, defaults: defaults)
        analytics.setEnabled(true)
        XCTAssertTrue(sink.started.isEmpty)
        XCTAssertEqual(sink.stopped, 0)
    }

    func testConfigureStartsUnlessSwitchedOff() {
        let sink = RecordingSink()
        Analytics.configure(sink: sink, defaults: defaults, superProperties: ["edition": .string("macos")])
        XCTAssertEqual(sink.started, [["edition": .string("macos")]])

        defaults.set(false, forKey: Analytics.enabledKey)
        let off = RecordingSink()
        Analytics.configure(sink: off, defaults: defaults, superProperties: [:])
        XCTAssertTrue(off.started.isEmpty)
        Analytics.configure(sink: nil, defaults: defaults, superProperties: [:])
    }

    func testWithoutASinkNothingHappens() {
        let analytics = Analytics(sink: nil, defaults: defaults)
        analytics.setEnabled(false)
        analytics.setEnabled(true)
        analytics.record(.findUsed(kind: .pattern))  // must not crash
    }

    func testACommandRepeatedQuicklyCountsOnce() {
        let sink = RecordingSink()
        let analytics = Analytics(sink: sink, defaults: defaults)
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
        analytics.record(.commandUsed(command: "Edit ▸ Find", via: .menu))
        analytics.record(.commandUsed(command: "dev.maxik.tool.fit", via: .menu))
        analytics.record(.toolOpened(tool: "/Users/someone/dump.bin", via: .menu))
        analytics.record(.toolOpened(tool: String(repeating: "a", count: 65), via: .toolbar))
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

    func testAToolActionCarriesOnlyWhatItWasGiven() {
        XCTAssertEqual(AnalyticsEvent.toolAction(tool: "dev.maxik.tool.fit", action: "microcode_add",
                                                 option: nil, on: nil).properties,
                       ["tool": .string("dev.maxik.tool.fit"), "action": .string("microcode_add")])
        XCTAssertEqual(AnalyticsEvent.toolAction(tool: "dev.maxik.tool.uefi", action: "filter",
                                                 option: "hide_padding", on: true).properties,
                       ["tool": .string("dev.maxik.tool.uefi"), "action": .string("filter"),
                        "option": .string("hide_padding"), "on": .bool(true)])
        XCTAssertEqual(AnalyticsEvent.toolOpened(tool: "dev.maxik.tool.fit", via: .toolbar).properties,
                       ["tool": .string("dev.maxik.tool.fit"), "via": .string("toolbar")])
    }

    func testAToolActionWithAnythingButIdentifiersIsDropped() {
        XCTAssertFalse(AnalyticsEvent.toolAction(tool: "dev.maxik.tool.uefi", action: "node_search",
                                                 option: "8C8CE578-8A3D", on: nil).isWellFormed)
        XCTAssertFalse(AnalyticsEvent.toolAction(tool: "dev.maxik.tool.uefi", action: "Search DXE",
                                                 option: nil, on: nil).isWellFormed)
        XCTAssertTrue(AnalyticsEvent.toolAction(tool: "dev.maxik.tool.uefi", action: "node_search",
                                                option: nil, on: nil).isWellFormed)
    }

    func testAHelpPageCarriesItsIdAndRoute() {
        XCTAssertEqual(AnalyticsEvent.helpPageViewed(page: "usage-statistics", via: .button).name, "help_page_viewed")
        XCTAssertEqual(AnalyticsEvent.helpPageViewed(page: "term.fpt", via: .search).properties,
                       ["page": .string("term.fpt"), "via": .string("search")])
        XCTAssertEqual(AnalyticsEvent.helpTermViewed(term: "fpt").name, "help_term_viewed")
        XCTAssertEqual(AnalyticsEvent.helpTermViewed(term: "fpt").properties, ["term": .string("fpt")])
        XCTAssertFalse(AnalyticsEvent.helpPageViewed(page: "Usage Statistics", via: .menu).isWellFormed)
        XCTAssertFalse(AnalyticsEvent.helpTermViewed(term: "UTFL field").isWellFormed)
    }

    func testASearchCarriesWhatItWasTakenAsAndWhereItFound() {
        XCTAssertEqual(AnalyticsEvent.findUsed(kind: .pattern, masked: true).properties,
                       ["kind": .string("pattern"), "masked": .bool(true)])
        XCTAssertEqual(AnalyticsEvent.findUsed(kind: .smart, smartAs: .text, encoding: .utf16le).properties,
                       ["kind": .string("smart"), "smart_as": .string("text"), "encoding": .string("utf16le")])
        XCTAssertEqual(AnalyticsEvent.findUsed(kind: .smart, smartAs: .hex, encoding: AnalyticsEvent.FoundEncoding.none).properties["encoding"],
                       .string("none"))
    }

    func testStepsAndResultClicksInARunCountOnce() {
        let sink = RecordingSink()
        let analytics = Analytics(sink: sink, defaults: defaults)
        var time = Date(timeIntervalSince1970: 1000)
        analytics.now = { time }
        analytics.record(.findStep(direction: .next))
        time += 1
        analytics.record(.findStep(direction: .next))
        analytics.record(.findStep(direction: .previous))
        analytics.record(.searchResults(action: .rowClicked))
        analytics.record(.searchResults(action: .rowClicked))
        analytics.record(.searchResults(action: .shown))
        analytics.record(.searchResults(action: .shown))
        time += 3
        analytics.record(.findStep(direction: .next))
        XCTAssertEqual(sink.captured.map(\.0), ["find_step", "find_step", "search_results", "search_results",
                                                "search_results", "find_step"])
    }

    func testAgentCallsGoAsOneSummaryPerToolAndClient() {
        let sink = RecordingSink()
        let analytics = Analytics(sink: sink, defaults: defaults)
        for _ in 0..<3 { analytics.countAgentCall(tool: "uefi_find", client: .claudeCode) }
        analytics.countAgentCall(tool: "read", client: .codex)
        analytics.countAgentCall(tool: "Read Bytes", client: .codex)
        XCTAssertTrue(sink.captured.isEmpty)
        analytics.sendAgentCalls()
        XCTAssertEqual(sink.captured.map(\.1), [
            ["tool": .string("read"), "calls": .int(1), "client": .string("codex")],
            ["tool": .string("uefi_find"), "calls": .int(3), "client": .string("claude-code")],
        ])
        XCTAssertFalse(analytics.hasAgentCalls)
        analytics.sendAgentCalls()
        XCTAssertEqual(sink.captured.count, 2)
    }

    func testAgentCallsAreNotKeptWhileSwitchedOff() {
        let sink = RecordingSink()
        let analytics = Analytics(sink: sink, defaults: defaults)
        analytics.countAgentCall(tool: "read", client: .other)
        analytics.setEnabled(false)
        analytics.countAgentCall(tool: "read", client: .other)
        XCTAssertFalse(analytics.hasAgentCalls)
    }

    func testAClientIsNamedOnlyByItsKind() {
        XCTAssertEqual(AnalyticsEvent.AgentClient(clientName: "claude-code"), .claudeCode)
        XCTAssertEqual(AnalyticsEvent.AgentClient(clientName: "codex-mcp-client"), .codex)
        XCTAssertEqual(AnalyticsEvent.AgentClient(clientName: "cursor-vscode"), .cursor)
        XCTAssertEqual(AnalyticsEvent.AgentClient(clientName: "my-own-client"), .other)
        XCTAssertEqual(AnalyticsEvent.AgentClient(clientName: nil), .other)
    }

    func testCountsAreExactUpToTen() {
        XCTAssertEqual(CountBucket.value(0), "0")
        XCTAssertEqual(CountBucket.value(10), "10")
        XCTAssertEqual(CountBucket.value(11), "over_10")
    }

    func testTheSettingsStateCarriesTheContractsNames() {
        let state = SettingsState(languageExplicit: true, theme: .system, appearance: .dark, sessionRestore: true,
                                  agentEnabled: true, agentEdits: false, agentLaunchesApp: false, agentKeptDumps: 4,
                                  reviewReadiness: true, newMarks: true, layout: .leftRight, wordSize: 1,
                                  warnShiftingEdits: true, undoHistoryMiB: 256, undoSteps: 0,
                                  patternsScope: .shared, patternsCount: 25,
                                  notesByPerson: 3, notesByAgent: 0, projectOpen: false)
        let properties = AnalyticsEvent.settingsState(state).properties
        XCTAssertEqual(AnalyticsEvent.settingsState(state).name, "settings_state")
        XCTAssertEqual(properties.count, 20)
        XCTAssertEqual(properties["theme"], .string("system"))
        XCTAssertEqual(properties["patterns_count"], .string("over_10"))
        XCTAssertEqual(properties["notes_by_person"], .string("3"))
        XCTAssertEqual(properties["word_size"], .int(1))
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
