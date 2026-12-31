import AgentKit
import Workspace
import XCTest
@testable import ByteRipper

/// The agent service as the person sees it: the Settings tab that switches it,
/// the Agent window that logs it, the Window menu's way there, and the text a
/// client is configured with (`Design/AGENT_PLAN.md`, stage 2).
@MainActor
final class AgentUITests: XCTestCase {
    private var defaultsName = ""
    private var defaults: UserDefaults!
    private var service: AgentService!

    override func setUp() {
        super.setUp()
        (defaultsName, defaults) = isolatedDefaults(for: self)
        service = AgentService(desk: AgentDesk(controllers: { [] }, keyController: { nil }),
                               defaults: defaults,
                               socketPath: "/tmp/br-\(UUID().uuidString.prefix(8)).sock")
    }

    override func tearDown() {
        service.stop()
        discardIsolatedDefaults(defaultsName, defaults)
        super.tearDown()
    }

    // MARK: - Settings ▸ Agent

    func testTheTabSwitchesTheServiceOnAndOffAndSaysSo() {
        let tab = AgentSettingsViewController()
        tab.service = service
        _ = tab.view
        XCTAssertFalse(tab.isEnabledShown, "off after installation")
        XCTAssertEqual(AgentSettingsViewController.statusText(of: service), "Switched off.")

        tab.toggleForTesting()
        XCTAssertTrue(service.isEnabled)
        XCTAssertTrue(service.isRunning)
        XCTAssertEqual(AgentSettingsViewController.statusText(of: service), "Waiting for a connection.")

        tab.toggleForTesting()
        XCTAssertFalse(service.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.socketPath))
    }

    /// A second copy of the app keeps its hands off the first one's socket,
    /// and says why it is not running.
    func testASocketAnotherCopyHoldsIsReportedNotTaken() throws {
        let other = UnixSocketListener(path: service.socketPath)
        try other.start { _ in }
        defer { other.stop() }
        service.isEnabled = true
        XCTAssertFalse(service.isRunning)
        XCTAssertTrue(AgentSettingsViewController.statusText(of: service).hasPrefix("Could not start: "),
                      AgentSettingsViewController.statusText(of: service))
    }

    func testTheSettingsWindowHasAnAgentTab() {
        XCTAssertTrue(SettingsWindowController.toolbarLabels.contains("Agent"))
    }

    // MARK: - What a client is configured with

    func testTheClaudeCodeCommandNamesTheRelayQuotedForTheShell() {
        XCTAssertEqual(
            AgentClientConfiguration.text(for: .claudeCode,
                                          relay: "/Applications/My Tools/ByteRipper.app/Contents/Helpers/byteripper-mcp"),
            "claude mcp add --scope user byteripper -- '/Applications/My Tools/ByteRipper.app/Contents/Helpers/byteripper-mcp'")
        XCTAssertEqual(AgentClientConfiguration.text(for: .claudeCode, relay: "/a/it's"),
                       #"claude mcp add --scope user byteripper -- '/a/it'\''s'"#)
    }

    /// Claude Desktop and Cursor read the same block, laid out for a file a
    /// person edits by hand.
    func testClaudeDesktopAndCursorGetTheSameJSONBlockOneMemberPerLine() throws {
        for client in [AgentClientConfiguration.Client.claudeDesktop, .cursor] {
            let text = AgentClientConfiguration.text(for: client, relay: "/x/byteripper-mcp")
            let value = try JSONValue.parse(Data(text.utf8))
            XCTAssertEqual(value["mcpServers"]?["byteripper"]?["command"], "/x/byteripper-mcp")
            XCTAssertGreaterThan(text.split(separator: "\n").count, 3, "pretty, not one line: \(text)")
        }
    }

    /// The command of each client that has one, with the launch variable where
    /// that client takes it.
    func testEachClientsCommand() throws {
        func text(_ client: AgentClientConfiguration.Client, _ launches: Bool) -> String {
            AgentClientConfiguration.text(for: client, relay: "/x/My Tools/r", launches: launches)
        }
        XCTAssertEqual(text(.codex, false), "codex mcp add byteripper -- '/x/My Tools/r'")
        XCTAssertEqual(text(.codex, true), "codex mcp add byteripper --env BYTERIPPER_LAUNCH=1 -- '/x/My Tools/r'")
        XCTAssertEqual(text(.gemini, false), "gemini mcp add --scope user byteripper '/x/My Tools/r'")
        XCTAssertEqual(text(.gemini, true), "gemini mcp add --scope user -e BYTERIPPER_LAUNCH=1 byteripper '/x/My Tools/r'")
        XCTAssertEqual(text(.openCode, true),
                       "opencode mcp add byteripper --global --env BYTERIPPER_LAUNCH=1 -- '/x/My Tools/r'")
        let copilot = try JSONValue.parse(Data(text(.vsCode, false).utf8))["mcpServers"]?["byteripper"]
        XCTAssertEqual(copilot?["type"], "stdio")
        XCTAssertEqual(copilot?["command"], "/x/My Tools/r")
        XCTAssertEqual(copilot?["tools"], ["*"])
    }

    func testAnOtherClientIsGivenTheParametersOneByOne() {
        let text = AgentClientConfiguration.text(for: .other, relay: "/x/byteripper-mcp")
        XCTAssertEqual(text.split(separator: "\n").map { $0.split(separator: " ").first.map(String.init) },
                       ["Name", "Transport", "Command", "Arguments", "Environment"])
        XCTAssertTrue(text.contains("stdio"))
        XCTAssertTrue(text.contains("/x/byteripper-mcp"))
    }

    /// The tab shows the text it would copy, and says where it goes.
    func testTheTabPreviewsEachClientsConfiguration() {
        let tab = AgentSettingsViewController()
        tab.service = service
        _ = tab.view
        XCTAssertTrue(tab.previewText.hasPrefix("claude mcp add"), tab.previewText)
        tab.choose(.cursor)
        XCTAssertTrue(tab.previewText.contains(#""mcpServers""#), tab.previewText)
        XCTAssertTrue(tab.destinationText.contains("~/.cursor/mcp.json"), tab.destinationText)
        tab.choose(.other)
        XCTAssertTrue(tab.previewText.hasPrefix("Name"), tab.previewText)
        for client in AgentClientConfiguration.Client.allCases {
            tab.choose(client)
            XCTAssertEqual(tab.previewText, AgentClientConfiguration.text(for: client))
        }
        if let path = ProcessInfo.processInfo.environment["BR_SNAPSHOT_DIR"] {
            let window = NSWindow(contentViewController: tab)
            defer { window.close() }
            for client in [AgentClientConfiguration.Client.claudeCode, .cursor] {
                tab.choose(client)
                window.setContentSize(tab.view.fittingSize)
                tab.view.layoutSubtreeIfNeeded()
                let view = tab.view
                if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: path).appendingPathComponent("agent-settings-\(client).png"))
                }
            }
        }
    }

    /// The relay starts the app only when the client's configuration says
    /// so: off by default, the switch puts the variable in every form.
    func testTheLaunchSwitchPutsTheLaunchVariableInEveryConfiguration() throws {
        XCTAssertEqual(AgentClientConfiguration.text(for: .claudeCode, relay: "/x/byteripper-mcp", launches: true),
                       "claude mcp add --scope user byteripper --env BYTERIPPER_LAUNCH=1 -- '/x/byteripper-mcp'")
        for client in [AgentClientConfiguration.Client.claudeDesktop, .cursor] {
            let on = try JSONValue.parse(Data(AgentClientConfiguration.text(for: client, relay: "/x/r", launches: true).utf8))
            XCTAssertEqual(on["mcpServers"]?["byteripper"]?["env"]?["BYTERIPPER_LAUNCH"], "1")
            let off = try JSONValue.parse(Data(AgentClientConfiguration.text(for: client, relay: "/x/r", launches: false).utf8))
            XCTAssertNil(off["mcpServers"]?["byteripper"]?["env"])
        }
        XCTAssertTrue(AgentClientConfiguration.text(for: .other, relay: "/x/r", launches: true)
            .contains("BYTERIPPER_LAUNCH=1"))

        let saved = AgentClientConfiguration.launchesApp
        defer { AgentClientConfiguration.launchesApp = saved }
        AppDefaults.store.removeObject(forKey: AgentClientConfiguration.launchesAppKey)
        let tab = AgentSettingsViewController()
        tab.service = service
        _ = tab.view
        XCTAssertFalse(tab.launchesAppShown, "off by default: the app is not started behind the person's back")
        XCTAssertFalse(tab.previewText.contains("BYTERIPPER_LAUNCH"))
        tab.toggleLaunchForTesting()
        XCTAssertTrue(AgentClientConfiguration.launchesApp)
        XCTAssertTrue(tab.previewText.contains("--env BYTERIPPER_LAUNCH=1"), "the preview follows: \(tab.previewText)")
    }

    /// The two bounds on the dumps an agent opened by path: shown as kept,
    /// and a choice is kept.
    func testTheTabSetsTheBoundsOnDumpsOpenedByPath() {
        let tab = AgentSettingsViewController()
        tab.service = service
        _ = tab.view
        XCTAssertEqual(tab.limitsShown.files, "\(service.backgroundFileLimit)")
        XCTAssertEqual(tab.limitsShown.memory, AgentSettingsViewController.memoryTitle(mib: service.backgroundMemoryLimitMiB))
        tab.chooseLimits(files: 32, memoryMiB: 512)
        XCTAssertEqual(service.backgroundFileLimit, 32)
        XCTAssertEqual(service.backgroundMemoryLimitMiB, 512)
        XCTAssertEqual(service.desk.background.memoryLimit, 512 << 20)
    }

    /// The relay the button hands out is the **installed** copy, beside the
    /// socket — one path for every copy of the app, which is what keeps a
    /// configuration good across builds — and it is this build's helper: the
    /// app installs it at every launch (`AgentRelayInstall`).
    func testTheRelayHandedOutIsTheInstalledCopyOfThisBuildsHelper() throws {
        let bundled = AgentRelayInstall.bundledHelper
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bundled.path),
                      "the build embeds the relay: \(bundled.path)")
        XCTAssertEqual(AgentClientConfiguration.relayPath, AgentEndpoint.relayPath(),
                       "the configuration names the installed copy, not a path inside a build folder")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: AgentClientConfiguration.relayPath),
                      "and the app has installed it: \(AgentClientConfiguration.relayPath)")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: AgentClientConfiguration.relayPath)),
                       try Data(contentsOf: bundled),
                       "the installed copy is this build's helper, byte for byte")
    }

    // MARK: - Window ▸ Agent

    func testTheWindowLogsEachCallWithItsArgumentsAndResult() async {
        let controller = AgentWindowController(service: service)
        _ = controller.window
        let connection = service.connect(send: { _ in })
        await connection.receive(Data((#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"read","arguments":{"offset":"0x10"}}}"# + "\n").utf8))
        await connection.waitUntilIdle()
        let logged = await awaitUntil(1) { self.service.log.count == 1 }
        XCTAssertTrue(logged)
        controller.refresh()
        XCTAssertEqual(controller.shownText(row: 0, column: "tool"), "read")
        XCTAssertEqual(controller.shownText(row: 0, column: "arguments"), #"{"offset":"0x10"}"#)
        XCTAssertEqual(controller.shownText(row: 0, column: "result"), "No file is open in ByteRipper.")

        service.clearLog()
        controller.refresh()
        XCTAssertNil(controller.shownText(row: 0, column: "tool"))
    }

    /// The Tools page lists every tool the agent is offered, grouped and
    /// classed, with what it has been used for; the details give the tool as
    /// the agent reads it.
    func testTheToolsPageListsEveryToolWithItsUseAndWhatTheAgentReads() async throws {
        let controller = AgentWindowController(service: service)
        _ = controller.window
        let connection = service.connect(send: { _ in })
        for id in 1...2 {
            await connection.receive(Data((#"{"jsonrpc":"2.0","id":"# + "\(id)"
                + #","method":"tools/call","params":{"name":"read","arguments":{}}}"# + "\n").utf8))
        }
        await connection.waitUntilIdle()
        let logged = await awaitUntil(1) { self.service.toolStats["read"]?.calls == 2 }
        XCTAssertTrue(logged)
        controller.refresh()
        controller.showTools()
        let page = controller.toolsPage
        XCTAssertEqual(Set(page.rows.map(\.tool.name)), Set(service.server.tools.map(\.name)), "every tool")
        XCTAssertEqual(page.rows.count, service.server.tools.count)
        // A section to each group, headed by its name, in the order the groups come.
        XCTAssertEqual(page.sectionTitles.first, "Files and View")
        XCTAssertTrue(page.sectionTitles.contains("UEFI Structure"))
        XCTAssertEqual(page.sectionTitles.count, Set(page.sectionTitles).count, "each group once")
        XCTAssertTrue(page.table.delegate?.tableView?(page.table, isGroupRow: 0) == true)
        XCTAssertFalse(page.table.delegate?.tableView?(page.table, shouldSelectRow: 0) ?? true, "a heading is not chosen")
        // A heading stands out: a size above the names, with room above it;
        // the names stand in from their heading.
        let firstTool = try XCTUnwrap(page.table.delegate?.tableView?(
            page.table, viewFor: page.table.tableColumns.first, row: 1) as? NSTableCellView)
        XCTAssertGreaterThan(AgentToolsPage.headingFont.pointSize,
                             try XCTUnwrap(firstTool.textField?.font?.pointSize), "a heading is larger than a name")
        XCTAssertGreaterThanOrEqual(page.table.delegate?.tableView?(page.table, heightOfRow: 0) ?? 0,
                                    page.table.rowHeight + 10, "room above a heading")
        firstTool.frame = NSRect(x: 0, y: 0, width: 140, height: page.table.rowHeight)
        firstTool.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(firstTool.textField?.frame.minX), AgentToolsPage.toolIndent,
                                    "the names stand in from their heading")
        // What the window adds goes to the last column and to no other.
        XCTAssertEqual(page.table.columnAutoresizingStyle, .lastColumnOnlyAutoresizingStyle)
        XCTAssertEqual(page.table.tableColumns.map { $0.resizingMask.contains(.autoresizingMask) },
                       page.table.tableColumns.indices.map { $0 == page.table.tableColumns.count - 1 })
        let read = try XCTUnwrap(page.row(of: "read"))
        XCTAssertEqual(page.shownText(row: read, column: "kind"), "Read")
        XCTAssertEqual(page.shownText(row: read, column: "calls"), "2")
        XCTAssertEqual(page.shownText(row: read, column: "failures"), "2", "no file was open")
        let write = try XCTUnwrap(page.row(of: "write"))
        XCTAssertEqual(page.shownText(row: write, column: "kind"), "Edits a File")
        XCTAssertEqual(page.shownText(row: write, column: "calls"), "")
        let fix = try XCTUnwrap(page.rows.first { $0.tool.name == "uefi_fix_checksum" })
        XCTAssertEqual(fix.group.title, "UEFI Structure")
        XCTAssertEqual(fix.kind, .edit)

        page.select(read)
        let tool = try XCTUnwrap(service.server.tools.first { $0.name == "read" })
        XCTAssertEqual(page.shownTexts.first, tool.description, "the description as the agent reads it")
        XCTAssertEqual(page.shownTexts.last, tool.inputSchema.prettyText)

        service.resetToolStats()
        controller.refresh()
        XCTAssertEqual(page.shownText(row: read, column: "calls"), "")
    }

    /// The window's width goes to one column in the Tools list: Last Call,
    /// the last. The others keep the widths they were given.
    func testTheLastColumnTakesWhatTheWindowAddsInTools() {
        let controller = AgentWindowController(service: service)
        _ = controller.window
        for table in [controller.toolsPage.table] {
            XCTAssertEqual(table.columnAutoresizingStyle, .lastColumnOnlyAutoresizingStyle)
            XCTAssertEqual(table.tableColumns.map { $0.resizingMask.contains(.autoresizingMask) },
                           table.tableColumns.indices.map { $0 == table.tableColumns.count - 1 })
        }
        XCTAssertEqual(controller.toolsPage.table.tableColumns.last?.title, "Last Call")
    }

    /// The log shows a request while the tool is still working on it, and the
    /// row is the same one when the answer comes.
    func testTheLogShowsARequestWhileItRuns() async throws {
        let controller = AgentWindowController(service: service)
        _ = controller.window
        let connection = service.connect(send: { _ in })
        // `survey` over no files answers at once; `open_dump` of a path that
        // does not exist fails at once: neither holds still, so the running
        // record is made by hand and then replaced by the finished one.
        let running = AgentCallRecord(client: "test", tool: "read", arguments: ["offset": "0x10"],
                                      started: Date(), duration: .zero, finished: Date(),
                                      answerBytes: 0, outcome: .running)
        service.recordForTesting(running)
        controller.refresh()
        XCTAssertEqual(controller.shownRows.map(\.tool), ["read"])
        XCTAssertEqual(controller.shownText(row: 0, column: "result"), "Running…")
        XCTAssertEqual(controller.shownText(row: 0, column: "duration"), "0 s", "counts up while it runs")
        XCTAssertEqual(controller.shownText(row: 0, column: "size"), "")

        let done = AgentCallRecord(id: running.id, client: "test", tool: "read", arguments: ["offset": "0x10"],
                                   started: running.started, duration: .milliseconds(12), finished: Date(),
                                   answerBytes: 100, outcome: .answered)
        service.recordForTesting(done)
        controller.refresh()
        XCTAssertEqual(controller.shownRows.count, 1, "the finished call took the running one's place")
        XCTAssertEqual(controller.shownText(row: 0, column: "result"), "Answered")
        XCTAssertEqual(service.toolStats["read"]?.calls, 1, "counted once, when it ended")
        _ = connection
    }

    /// Each request says which connection it came on — the slot's number in
    /// the column, the client process behind the relay on hover and in the
    /// details — so two Claude Code sessions, both called `claude-code`, are
    /// told apart.
    func testTheLogSaysWhichConnectionARequestCameOn() {
        XCTAssertEqual(AgentService.connectionAbout(
            AgentPeer(relayPID: 65490, clientPID: 42531, clientName: "claude")), "claude, PID 42531")
        XCTAssertEqual(AgentService.connectionAbout(
            AgentPeer(relayPID: 65490, clientPID: nil, clientName: nil)), "PID 65490")
        XCTAssertNil(AgentService.connectionAbout(nil))

        let controller = AgentWindowController(service: service)
        _ = controller.window
        let slot = AgentConnectionTag(number: 3, about: "claude, PID 42531")
        let record = AgentCallRecord(client: "claude-code", connection: slot, tool: "read",
                                     arguments: [:], duration: .milliseconds(3), finished: Date(),
                                     answerBytes: 10, outcome: .answered)
        service.recordForTesting(record)
        controller.refresh()
        XCTAssertEqual(controller.shownText(row: 0, column: "connection"), "3", "the column is the number alone")
        let fields = AgentWindowController.detailFields(of: record)
        XCTAssertEqual(fields.first { $0.label == "Slot" }?.value, "3 — claude, PID 42531")
    }

    /// The service is active while a call runs, and for `activityHold` after
    /// the last one ends: the toolbar's red dot blinks over that stretch.
    func testTheServiceIsActiveWhileACallRunsAndAMomentAfter() async throws {
        XCTAssertFalse(service.isActive)
        let running = AgentCallRecord(client: "test", tool: "read", arguments: [:],
                                      started: Date(), duration: .zero, finished: Date(),
                                      answerBytes: 0, outcome: .running)
        service.recordForTesting(running)
        XCTAssertTrue(service.isActive)
        try await Task.sleep(for: AgentService.activityHold + .milliseconds(300))
        XCTAssertTrue(service.isActive, "a running call keeps it active however long it takes")

        let done = AgentCallRecord(id: running.id, client: "test", tool: "read", arguments: [:],
                                   started: running.started, duration: .milliseconds(12), finished: Date(),
                                   answerBytes: 10, outcome: .answered)
        service.recordForTesting(done)
        XCTAssertTrue(service.isActive, "still active just after the answer")
        try await Task.sleep(for: AgentService.activityHold + .milliseconds(300))
        XCTAssertFalse(service.isActive)
    }

    /// The dot sits on the Agent button and blinks while active, and is gone
    /// otherwise.
    func testTheActivityBadgeBlinksOnTheAgentButton() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let button = NSButton(frame: NSRect(x: 10, y: 10, width: 30, height: 24))
        button.action = #selector(AppDelegate.showAgentWindow(_:))
        window.contentView?.addSubview(button)
        let badge = AgentActivityBadge()

        badge.sync(in: window, active: true)
        XCTAssertTrue(badge.superview === button)
        XCTAssertFalse(badge.isHidden)
        if #available(macOS 26, *) {
            // Inside the glass round the button, which clips what lies outside:
            // the circle of the right end cap.
            let radius = min(button.bounds.width, button.bounds.height) / 2
            let cap = NSPoint(x: button.bounds.maxX - radius, y: button.bounds.midY)
            let distance = hypot(badge.frame.midX - cap.x, badge.frame.midY - cap.y)
            XCTAssertLessThanOrEqual(distance + AgentActivityBadge.side / 2, radius - AgentActivityBadge.inset + 0.001,
                                     "the whole dot is inside the glass")
            XCTAssertGreaterThan(badge.frame.midX, cap.x, "towards the right")
            XCTAssertEqual(badge.frame.midY < cap.y, button.isFlipped, "towards the top")
        } else {
            XCTAssertEqual(badge.frame.maxX, button.bounds.maxX + AgentActivityBadge.overhang,
                           "on the button's corner, past its edge where the button is no wider than its symbol")
        }
        XCTAssertEqual(badge.isBlinking, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)

        badge.sync(in: window, active: false)
        XCTAssertTrue(badge.isHidden)
        XCTAssertFalse(badge.isBlinking)
    }

    /// The Agent window joins the dumps' tab bar, with a toolbar as theirs
    /// have, and asked for again it is the same window brought forward.
    func testTheWindowIsATabBesideTheDumps() throws {
        let controller = AgentWindowController(service: service)
        let window = try XCTUnwrap(controller.window)
        defer { window.orderOut(nil) }
        XCTAssertEqual(window.tabbingIdentifier, MainWindowController.tabbingIdentifier)
        // The dumps' toolbar, item for item; what acts on a dump disabled.
        // Less the title, which stands alone in a window of its own, and the
        // flexible space beside it.
        var shown = (window.toolbar?.items.map(\.itemIdentifier) ?? []).filter { $0 != .agentWindow }
        if let title = shown.firstIndex(of: .appTabTitle) { shown.remove(at: title); shown.remove(at: title) }
        XCTAssertEqual(shown, AppTabToolbar.itemIdentifiers)
        XCTAssertEqual(AppTabToolbar.itemIdentifiers.suffix(2), [.flexibleSpace, .help],
                       "no differences, pane arrangement or minimap: the help book at the right")
        window.toolbar?.validateVisibleItems()
        let items = window.toolbar?.items ?? []
        for identifier in [NSToolbarItem.Identifier.help, .notes] {
            let item = try XCTUnwrap(items.first { $0.itemIdentifier == identifier }, "\(identifier)")
            XCTAssertTrue(item.isEnabled, "\(identifier) is enabled in the Agent tab")
        }
        for identifier in [NSToolbarItem.Identifier.goTo, .find, .wordSize, .tools] {
            let item = try XCTUnwrap(items.first { $0.itemIdentifier == identifier }, "\(identifier)")
            item.validate()
            XCTAssertFalse(item.isEnabled, "\(identifier) is disabled in the Agent tab")
        }
        controller.show(tabbedWith: nil)
        controller.show(tabbedWith: nil)
        XCTAssertTrue(AppTabWindow.isOpen(window))
        XCTAssertTrue(window.tab.attributedTitle?.string.hasSuffix(controller.tabTitle) == true)
    }

    /// The tab's title says the state of the connections; the line above the
    /// lists is left for a service that could not start.
    func testTheTabTitleSaysTheConnections() throws {
        let controller = AgentWindowController(service: service)
        let window = try XCTUnwrap(controller.window)
        defer { window.orderOut(nil) }
        controller.show(tabbedWith: nil)
        XCTAssertEqual(controller.tabTitle, "Agent — off")
        let tab = AgentSettingsViewController()
        tab.service = service
        _ = tab.view
        tab.toggleForTesting()
        defer { if service.isRunning { tab.toggleForTesting() } }
        controller.refresh()
        XCTAssertEqual(controller.tabTitle, "Agent — waiting for a connection")
        XCTAssertEqual(controller.tabSymbol, AgentService.symbolName(connected: false),
                       "the picture is the hollow one until an agent connects")
        XCTAssertTrue(window.tab.attributedTitle?.string.hasSuffix("Agent — waiting for a connection") == true,
                      window.tab.attributedTitle?.string ?? "")
        XCTAssertEqual(controller.statusText, "", "the connections are in the title, not over the lists")
        window.layoutIfNeeded()
        let header = controller.headerFramesForTesting
        XCTAssertEqual(header.help.midY, header.pages.midY, accuracy: 1, "help is in the pages' row")
        let top = try XCTUnwrap(window.contentView?.bounds.maxY)
        XCTAssertEqual(top - header.pages.maxY, 14, accuracy: 2, "the pages' row is the first")
    }

    /// Alone in its window, with no tab bar to name it, the tab's picture and
    /// name are in the toolbar; joined by another tab, the tab bar names it
    /// and the toolbar does not.
    func testTheTitleIsInTheToolbarWhileTheTabBarIsHidden() throws {
        let controller = AgentWindowController(service: service)
        let window = try XCTUnwrap(controller.window)
        defer { window.orderOut(nil) }
        // Tabbing as the app has it, which tests switch off.
        window.tabbingMode = .preferred
        controller.show(tabbedWith: nil)
        let toolbar = try XCTUnwrap(window.toolbar?.delegate as? AppTabToolbar)
        XCTAssertTrue(toolbar.showsTitle, "alone: the title is in the toolbar")
        XCTAssertEqual(toolbar.titleText.trimmingCharacters(in: .whitespaces).hasSuffix(controller.tabTitle), true,
                       toolbar.titleText)

        window.setFrame(NSRect(x: 100, y: 100, width: MainViewController.launchContentWidth(), height: 600),
                        display: true)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let items = window.toolbar?.items ?? []
        let hidden = items.filter { !$0.isVisible }.map(\.itemIdentifier.rawValue)
        XCTAssertEqual(hidden, [], "every item, the title too, fits the width a dump window opens at")
        let title = try XCTUnwrap(items.first { $0.itemIdentifier == .appTabTitle }?.view as? NSTextField)
        XCTAssertGreaterThanOrEqual(title.frame.width, title.intrinsicContentSize.width - 1,
                                    "the whole name, not cut short, at that width")
        // Narrow: one line, cut short with an ellipsis, in the toolbar's
        // middle rather than lifted by a second line.
        title.setFrameSize(NSSize(width: 40, height: title.frame.height))
        let line = title.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 40, height: 1000)).height ?? 0
        let font = NSFont.titleBarFont(ofSize: NSFont.systemFontSize)
        XCTAssertLessThan(line, (font.ascender - font.descender + font.leading) * 2 - 1,
                          "the name keeps to one line when it has no room")
        XCTAssertEqual(title.maximumNumberOfLines, 1)
        // And at the width the Agent window opens at on its own.
        window.setFrame(NSRect(origin: window.frame.origin, size: AgentWindowController.initialSize), display: true)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual((window.toolbar?.items ?? []).filter { !$0.isVisible }.map(\.itemIdentifier.rawValue), [],
                       "every item fits the Agent window's own width")

        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.tabbingIdentifier = window.tabbingIdentifier
        other.tabbingMode = .preferred
        window.addTabbedWindow(other, ordered: .above)
        defer { other.orderOut(nil) }
        _ = pumpUntil(2) { !toolbar.showsTitle }
        XCTAssertFalse(toolbar.showsTitle, "beside another tab: the tab bar names it")
        other.close()
        _ = pumpUntil(2) { toolbar.showsTitle }
        XCTAssertTrue(toolbar.showsTitle, "alone again: back in the toolbar")
    }

    /// Asked for from another window, the tab moves there from the window
    /// of its own it stood in.
    func testAskedForElsewhereTheTabMovesIntoThatWindow() throws {
        let controller = AgentWindowController(service: service)
        let window = try XCTUnwrap(controller.window)
        window.tabbingMode = .preferred
        controller.show(tabbedWith: nil)
        defer { window.orderOut(nil) }
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.tabbingIdentifier = MainWindowController.tabbingIdentifier
        // Ordered in on its own — with tabs preferred it would join the key
        // window by itself — then open to tabs.
        other.tabbingMode = .disallowed
        other.makeKeyAndOrderFront(nil)
        other.tabbingMode = .preferred
        defer { other.orderOut(nil) }
        XCTAssertNotEqual(other.tabGroup?.windows.contains(window), true, "a window of its own first")
        controller.show(tabbedWith: other)
        XCTAssertEqual(other.tabGroup?.windows.contains(window), true, "a tab of the window it was asked from")
        XCTAssertTrue(window.tabGroup?.selectedWindow === window, "and in front there")
    }

    /// Taken out of a dumps' window, the tab goes back to the size the Agent
    /// window last had of its own, not the dumps' window's.
    func testTakenOutTheTabTakesTheAgentWindowsOwnSize() throws {
        let key = AgentWindowController.ownSizeKey
        let kept = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(kept, forKey: key) }
        let controller = AgentWindowController(service: service)
        let window = try XCTUnwrap(controller.window)
        window.tabbingMode = .preferred
        controller.show(tabbedWith: nil)
        defer { window.orderOut(nil) }
        let own = NSSize(width: 610, height: 470)
        window.setFrame(NSRect(origin: window.frame.origin, size: own), display: true)
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)

        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.tabbingIdentifier = MainWindowController.tabbingIdentifier
        other.tabbingMode = .disallowed
        other.setFrame(NSRect(x: 100, y: 100, width: 980, height: 690), display: true)
        other.makeKeyAndOrderFront(nil)
        other.tabbingMode = .preferred
        defer { other.orderOut(nil) }
        controller.show(tabbedWith: other)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(window.frame.size, other.frame.size, "a tab has its window's size")
        // Resized while a tab: the group's size, not the Agent window's own.
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)

        window.moveTabToNewWindow(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(window.tabGroup?.windows.count, 1)
        XCTAssertEqual(window.frame.size, own, "taken out, the Agent window's own size")

        // The neighbour taken out instead: the Agent tab stays where it is,
        // at its window's size.
        controller.show(tabbedWith: other)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let shared = window.frame
        XCTAssertEqual(shared.size, other.frame.size)
        other.moveTabToNewWindow(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(window.tabGroup?.windows.count, 1, "the Agent tab alone in its window")
        XCTAssertEqual(window.frame, shared, "and not resized: it was not taken out")

        // Closed while a tab, it is not taken out either.
        controller.show(tabbedWith: other)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let tabbed = window.frame
        window.orderOut(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(window.frame.size, tabbed.size, "a closed tab keeps its frame")
    }

    /// An open Agent tab is part of the workspace, at its place among the
    /// window's tabs.
    func testAnOpenAgentTabIsRecordedInTheWorkspace() throws {
        let window = try XCTUnwrap(AgentWindowController(service: service).window)
        let folderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentTabWorkspace-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folderURL) }
        let recorder = WorkspaceRecorder(folder: WorkspaceFolder(url: folderURL), controllers: { [] },
                                         notes: { nil }, appTabs: { [("agent", window)] })
        XCTAssertTrue(recorder.snapshot().isEmpty, "a closed tab is not kept")
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let saved = recorder.snapshot()
        XCTAssertEqual(saved.windows.count, 1)
        XCTAssertEqual(saved.windows.first?.appTabs, [AppTabState(kind: "agent", position: 0, isSelected: true)])
        XCTAssertFalse(saved.isEmpty)
    }

    /// The window opens tall the first time and keeps the frame it was left in.
    func testTheWindowOpensTallAndKeepsItsFrame() throws {
        let key = "NSWindow Frame " + AgentWindowController.frameAutosaveName
        UserDefaults.standard.removeObject(forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }

        let first = try XCTUnwrap(AgentWindowController(service: service).window)
        XCTAssertEqual(first.frameAutosaveName, AgentWindowController.frameAutosaveName,
                       "the name survives the window controller taking the window")
        let room = try XCTUnwrap((first.screen ?? NSScreen.main)?.visibleFrame.height) - 40
        XCTAssertGreaterThanOrEqual(first.frame.height, min(AgentWindowController.initialSize.height, room))

        first.setFrame(NSRect(x: 120, y: 140, width: 640, height: 500), display: false)
        first.saveFrame(usingName: AgentWindowController.frameAutosaveName)
        let second = try XCTUnwrap(AgentWindowController(service: service).window)
        XCTAssertEqual(second.frame.width, 640, accuracy: 1)
        XCTAssertEqual(second.frame.height, 500, accuracy: 1)
        XCTAssertEqual(second.frame.origin.x, 120, accuracy: 1)
    }

    /// The table cuts the arguments to a column; the details under it give
    /// the selected call whole, each argument on a row of its own.
    func testTheDetailsShowTheSelectedCallWhole() async {
        let controller = AgentWindowController(service: service)
        _ = controller.window
        let connection = service.connect(send: { _ in })
        let arguments = #"{"offset":"0x10","length":64,"title":"Model","related_to":["a1","a2"]}"#
        await connection.receive(Data((#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"annotate","arguments":"#
            + arguments + "}}\n").utf8))
        await connection.waitUntilIdle()
        let logged = await awaitUntil(1) { self.service.log.count == 1 }
        XCTAssertTrue(logged)
        controller.refresh()
        XCTAssertTrue(controller.shownDetails.isEmpty, "nothing selected: the placeholder")
        XCTAssertTrue(controller.detailsPane.isFoldedWhileEmpty, "nothing selected: no details pane")
        XCTAssertTrue(controller.toolsPage.detailPane.isFoldedWhileEmpty, "no tool chosen: no details pane")

        controller.selectLogRow(0)
        XCTAssertFalse(controller.detailsPane.isFoldedWhileEmpty, "a request chosen: its details")
        let shown = Dictionary(uniqueKeysWithValues: controller.shownDetails.map { ($0.label, $0.value) })
        XCTAssertEqual(shown["Result"], "No annotation a1. Call `annotations` for the ones there are.")
        XCTAssertEqual(controller.shownArguments, """
            {
              "length" : 64,
              "offset" : "0x10",
              "related_to" : [
                "a1",
                "a2"
              ],
              "title" : "Model"
            }
            """, "the whole JSON, laid out")

        // Space or the corner button opens it over the window, as a tool
        // panel's details open.
        XCTAssertTrue(controller.detailsPane.showQuickLook())
        XCTAssertTrue(controller.detailsPane.isQuickLookShown)
        controller.detailsPane.closeQuickLook()
        XCTAssertFalse(controller.detailsPane.isQuickLookShown)
        controller.close()
    }

    /// A new request leaves the selected row selected and the log where the
    /// reader left it; with Follow New Requests on, the log goes to it.
    func testTheLogKeepsItsSelectionAndFollowsOnlyWhenAsked() async {
        let saved = AgentWindowController.follows
        defer { AgentWindowController.follows = saved }
        let controller = AgentWindowController(service: service)
        controller.window?.setContentSize(NSSize(width: 760, height: 420))
        controller.showWindow(nil)
        defer { controller.close() }
        let connection = service.connect(send: { _ in })
        func call(_ id: Int) async {
            await connection.receive(Data((#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"read","arguments":{"offset":"0x10"}}}"#
                + "\n").utf8))
            await connection.waitUntilIdle()
        }
        for id in 0..<40 { await call(id) }
        _ = await awaitUntil(2) { self.service.log.count == 40 }
        controller.setFollowsForTesting(false)
        controller.refresh()
        controller.window?.layoutIfNeeded()
        controller.selectLogRow(3)
        controller.logScrollToTopForTesting()
        let before = controller.logVisibleRows

        await call(40)
        _ = await awaitUntil(2) { self.service.log.count == 41 }
        controller.refresh()
        XCTAssertEqual(controller.logSelection, [3], "the same call stays selected")
        XCTAssertEqual(controller.logVisibleRows, before, "and the log stays where it was")

        controller.setFollowsForTesting(true)
        await call(41)
        _ = await awaitUntil(2) { self.service.log.count == 42 }
        controller.refresh()
        XCTAssertTrue(controller.logVisibleRows.contains(41), "following: the newest is on screen")
        XCTAssertEqual(controller.logSelection, [3], "and the selection is still the reader's")
    }

    func testTheWindowMenuLeadsToTheAgentWindow() throws {
        // Held here: a menu item holds its target weakly.
        let target = NSObject()
        let menu = MainMenu.build(appTarget: target)
        let window = try XCTUnwrap(menu.items.compactMap(\.submenu).first { $0.title == "Window" })
        let item = try XCTUnwrap(window.items.first { $0.title == "Agent" })
        XCTAssertEqual(item.action, #selector(AppDelegate.showAgentWindow(_:)))
        XCTAssertTrue(item.target === target, "aimed at the app, not at whichever window is key")
    }

    /// The keyboard lands on the list in view — when the window is shown, and
    /// on the new page's list when another page is picked.
    func testTheKeyboardIsOnThePagesList() throws {
        let controller = AgentWindowController(service: nil)
        let window = try XCTUnwrap(controller.window)
        controller.showWindow(nil)
        defer { window.close() }
        controller.focusList()
        XCTAssertTrue(window.firstResponder === controller.shownList)
        controller.showTools()
        XCTAssertTrue(window.firstResponder === controller.toolsPage.table)
    }
}
