import Cocoa
import AgentKit
import AppPalette
import HelpBook
import HelpUI
import Localization

/// What an agent's client is configured with to reach this copy of the app
/// (`Design/AGENT_PLAN.md`, "The relay"): the relay inside the bundle, by its
/// real path, so a copy of the app moved to another folder hands out its own.
///
/// Every client is told the same three things — a name, the stdio transport,
/// the relay's path — and each wants them in its own form: a command, a JSON
/// block for a file, or fields in a settings screen.
enum AgentClientConfiguration {
    /// The name the server is registered under in every client.
    static let serverName = "byteripper"

    /// The relay a client's configuration names: the copy the app installs
    /// beside the socket at every launch (`AgentRelayInstall`), not the helper
    /// inside the bundle the app happens to be running from — a bundled path
    /// changes with the folder the app was built in, which is what made a
    /// configuration go stale after a build. Where this launch installed no
    /// copy — the app has not finished launching, or could not write — the
    /// bundled helper answers instead, as it always did: a copy an earlier build
    /// left there is not this app's relay.
    static var relayPath: String {
        AgentRelayInstall.installedAtLaunch
            ? AgentEndpoint.relayPath() : AgentRelayInstall.bundledHelper.path
    }

    enum Client: String, CaseIterable {
        case claudeCode
        case claudeDesktop
        case codex
        case cursor
        case deepSeek
        case gemini
        case antigravity
        case openCode
        /// GitHub Copilot in VS Code, and Copilot's own command line: one file.
        case vsCode
        /// Any other MCP client: the parameters as a list, for a settings
        /// screen that asks for them one by one.
        case other

        /// The name in the client menu. Product names, except the last.
        var title: String {
            switch self {
            case .claudeCode: return "Claude Code"
            case .claudeDesktop: return "Claude Desktop"
            case .codex: return "Codex"
            case .cursor: return "Cursor"
            case .deepSeek: return "DeepSeek Harness"
            case .gemini: return "Gemini CLI"
            case .antigravity: return "Antigravity"
            case .openCode: return "OpenCode"
            case .vsCode: return "VS Code (GitHub Copilot)"
            case .other: return L("Other Client")
            }
        }

        /// Where the text goes, said above the preview.
        var destination: String {
            switch self {
            case .claudeCode, .codex, .gemini:
                return L("Run this command once in Terminal. It adds ByteRipper to %1$@ for every folder.", title)
            case .claudeDesktop:
                return L("Add this to Claude Desktop's configuration file, %1$@, and restart Claude Desktop.",
                         "~/Library/Application Support/Claude/claude_desktop_config.json")
            case .cursor:
                return L("Add this to Cursor's configuration file, %1$@, for every project — or to %2$@ in one project.",
                         "~/.cursor/mcp.json", ".cursor/mcp.json")
            case .openCode:
                // Version 1 has no such option: a named server always goes into
                // its global configuration.
                return L("Run this command once in Terminal. It adds ByteRipper to OpenCode 2 for every folder. For OpenCode 1, leave out %1$@.", "--global")
            case .deepSeek:
                return L("In DeepSeek Harness, open Plugins and switch on Connectors there. Then add an MCP server of the local command kind with these parameters.")
            case .antigravity:
                return L("Add this to %1$@'s configuration file, %2$@.", title, "~/.gemini/config/mcp_config.json")
            case .vsCode:
                return L("Add this to %1$@'s configuration file, %2$@.", "GitHub Copilot", "~/.copilot/mcp-config.json")
            case .other:
                return L("Enter these parameters in the client's MCP server settings.")
            }
        }

        /// How a review is started in a session of the client.
        enum ReviewStart: Equatable {
            /// The client makes a command of a server's prompt.
            case command(String)
            /// The client has no commands for prompts, or does not document
            /// their form, and its agent reads MCP resources: the role is one.
            case message(String)

            var text: String {
                switch self {
                case .command(let text), .message(let text): return text
                }
            }
        }

        /// The lead's role, which the app's MCP gives from the server's kit
        /// (`ReviewKit`) as a prompt and as a resource; the text is the same.
        static let roleURI = "byteripper://kit/review-roles/roles/review.md"

        /// nil for a client whose agents, a subagent included, are not known to
        /// read MCP resources: the rules of a review are resources.
        /// Checked in the clients' documentation and sources, 2026-12-31.
        var reviewStart: ReviewStart? {
            switch self {
            case .claudeCode: return .command("/mcp__\(serverName)__review")
            // Gemini puts a prefix before the name when another command holds it.
            case .gemini: return .command("/review")
            case .openCode: return .command("/\(serverName):review")
            case .codex, .deepSeek, .other:
                // Read by the agent, so in English in every language of the app.
                return .message("Read the resource \(Self.roleURI) of the MCP server \(serverName). It is your role in this session: work by it.")
            case .claudeDesktop, .cursor, .antigravity, .vsCode: return nil
            }
        }
    }

    /// Whether the configuration handed out lets the relay start the app
    /// (`AgentEndpoint.launchKey`): the launch switch of the tab, off until
    /// the person turns it on. The relay reads no setting of the app's, so
    /// the choice travels in the client's configuration, and takes effect
    /// once it is copied there again.
    static let launchesAppKey = "AgentClientLaunchesApp"

    static var launchesApp: Bool {
        get { AppDefaults.store.bool(forKey: launchesAppKey) }
        set { AppDefaults.store.set(newValue, forKey: launchesAppKey) }
    }

    /// The text for `client`, naming `relay`; with `launches` on, the
    /// variable that lets the relay start the app goes with it.
    static func text(for client: Client, relay: String = relayPath, launches: Bool = launchesApp) -> String {
        let environment = launches ? [AgentEndpoint.launchKey: "1"] : [:]
        func variables(_ option: String) -> String {
            environment.sorted { $0.key < $1.key }.map { " \(option) \($0.key)=\($0.value)" }.joined()
        }
        switch client {
        case .claudeCode:
            // User scope: a technician talks to the app from whatever folder
            // they are in.
            // `--env` after the name: it takes every word up to the next
            // option, and put first it would take the name too.
            return "claude mcp add --scope user \(serverName)\(variables("--env")) -- " + quoted(relay)
        case .codex:
            return "codex mcp add \(serverName)\(variables("--env")) -- " + quoted(relay)
        case .gemini:
            return "gemini mcp add --scope user\(variables("-e")) \(serverName) " + quoted(relay)
        case .openCode:
            return "opencode mcp add \(serverName) --global\(variables("--env")) -- " + quoted(relay)
        case .claudeDesktop, .cursor, .antigravity, .vsCode:
            // They read the same block; Copilot wants two members more. A file that already lists servers
            // takes the inner entry beside them.
            var server: [String: JSONValue] = ["command": .string(relay)]
            if client == .vsCode {
                server["type"] = "stdio"
                server["tools"] = ["*"]
            }
            if !environment.isEmpty { server["env"] = .object(environment.mapValues { .string($0) }) }
            let value: JSONValue = .object(["mcpServers": .object([serverName: .object(server)])])
            return value.prettyText
        case .deepSeek, .other:
            let rows: [(String, String)] = [
                (L("Name"), serverName),
                (L("Transport"), "stdio"),
                (L("Command"), relay),
                (L("Arguments"), L("none")),
                (L("Environment"), environment.isEmpty
                    ? L("none") : environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
            ]
            let width = rows.map(\.0.count).max() ?? 0
            return rows.map { $0.0.padding(toLength: width, withPad: " ", startingAt: 0) + "  " + $0.1 }
                .joined(separator: "\n")
        }
    }

    /// A path quoted for the shell: `/Applications/ByteRipper.app` has no
    /// space, but a copy in "My Tools" does.
    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// The Agent tab of the Settings window: the switch that opens the agent
/// socket, what it does, whether it is running, and what each kind of client
/// is configured with — shown in full before it is copied, so the person sees
/// the form the text is in and where it goes.
final class AgentSettingsViewController: NSViewController {
    /// The service the tab switches. The app's own unless a test hands it
    /// another.
    var service: AgentService? = AgentService.shared {
        didSet { refresh() }
    }

    private let enableCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let editsCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let launchCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let filesPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let memoryPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let statusLabel = NSTextField(labelWithString: "")
    private let clientMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    private let destinationLabel = NSTextField(wrappingLabelWithString: "")
    private let preview = CopyableTextView(copyHelp: L("Copy to the clipboard"))
    private var observer: NSObjectProtocol?

    override func loadView() {
        let root = NSView()

        enableCheckbox.title = L("Let agents connect to ByteRipper")
        enableCheckbox.target = self
        enableCheckbox.action = #selector(enableChanged(_:))

        let caption = NSTextField(wrappingLabelWithString:
            L("An agent — Claude Code, Claude Desktop or another MCP client on this Mac — can then list the files open here, read their bytes and show places in them. It cannot save a file. The connection is local, but what the agent reads, its program passes to the model behind it."))

        // help: settings.agent.edits
        editsCheckbox.title = L("Let agents edit open files")
        editsCheckbox.target = self
        editsCheckbox.action = #selector(editsChanged(_:))
        let editsCaption = NSTextField(wrappingLabelWithString:
            L("An agent's edit goes into the open file as one step of its undo and shows red until the file is saved, like an edit made by hand. Saving stays with you. A file opened read-only is never changed."))
        editsCaption.font = .systemFont(ofSize: 11)
        editsCaption.textColor = .secondaryLabelColor
        caption.font = .systemFont(ofSize: 11)
        caption.textColor = .secondaryLabelColor

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.lineBreakMode = .byTruncatingMiddle

        // help: settings.agent.launch
        launchCheckbox.title = L("Start ByteRipper when an agent connects")
        launchCheckbox.target = self
        launchCheckbox.action = #selector(launchChanged(_:))
        let launchCaption = NSTextField(wrappingLabelWithString:
            L("On, the configuration below lets the client start ByteRipper when the agent needs it and ByteRipper is not open. Off, the agent reaches ByteRipper only while it is open, and quitting it keeps it closed. Copy the configuration into the client again after changing this."))
        launchCaption.font = .systemFont(ofSize: 11)
        launchCaption.textColor = .secondaryLabelColor

        // help: settings.agent.background
        let filesLabel = NSTextField(labelWithString: L("Dumps kept open:"))
        for count in AgentBackgroundLimits.fileChoices {
            filesPopup.addItem(withTitle: "\(count)")
            filesPopup.lastItem?.representedObject = NSNumber(value: count)
        }
        filesPopup.target = self
        filesPopup.action = #selector(filesChanged(_:))
        ControlHelp.describe(filesPopup, L("How many dumps an agent opened by path stay read and parsed at once"))
        let memoryLabel = NSTextField(labelWithString: L("Memory for them:"))
        for mib in AgentService.memoryChoicesMiB {
            memoryPopup.addItem(withTitle: Self.memoryTitle(mib: mib))
            memoryPopup.lastItem?.representedObject = NSNumber(value: mib)
        }
        memoryPopup.target = self
        memoryPopup.action = #selector(memoryChanged(_:))
        ControlHelp.describe(memoryPopup, L("How much memory the dumps an agent opened by path may hold between them"))
        let limitsGrid = NSGridView(views: [[filesLabel, filesPopup], [memoryLabel, memoryPopup]])
        limitsGrid.rowSpacing = 8
        limitsGrid.columnSpacing = 8
        limitsGrid.column(at: 0).xPlacement = .trailing
        let limitsCaption = NSTextField(wrappingLabelWithString:
            L("An agent can open a dump by its path, without a window. The dumps it opened last stay parsed, so another question about one of them is answered without reading it again. Past either limit, the dump not asked about for the longest time is closed; named again, it is read again. Counted are the bytes read from the files and what their compressed sections decompressed to. At most a quarter of this Mac's memory is offered."))
        limitsCaption.font = .systemFont(ofSize: 11)
        limitsCaption.textColor = .secondaryLabelColor

        let clientLabel = NSTextField(labelWithString: L("Configuration for:"))
        clientMenu.addItems(withTitles: AgentClientConfiguration.Client.allCases.map(\.title))
        clientMenu.target = self
        clientMenu.action = #selector(clientChanged)
        ControlHelp.describe(clientMenu, L("The program the agent runs in, whose configuration is shown below"))

        destinationLabel.font = .systemFont(ofSize: 11)
        destinationLabel.textColor = .secondaryLabelColor

        // The whole text, wrapped: what is copied is all on screen.
        preview.setAccessibilityLabel(L("Configuration text"))

        let help = HelpButton.standard(for: .topic(.agent))

        for subview in [enableCheckbox, caption, statusLabel, editsCheckbox, editsCaption,
                        launchCheckbox, launchCaption, limitsGrid, limitsCaption, clientLabel, clientMenu,
                        destinationLabel, preview, help] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            help.centerYAnchor.constraint(equalTo: enableCheckbox.centerYAnchor),
            help.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            enableCheckbox.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            enableCheckbox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),

            caption.topAnchor.constraint(equalTo: enableCheckbox.bottomAnchor, constant: 8),
            caption.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 38),
            caption.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            statusLabel.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 8),
            statusLabel.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            clientLabel.firstBaselineAnchor.constraint(equalTo: clientMenu.firstBaselineAnchor),
            clientLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            editsCheckbox.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 16),
            editsCheckbox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),

            editsCaption.topAnchor.constraint(equalTo: editsCheckbox.bottomAnchor, constant: 8),
            editsCaption.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            editsCaption.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            launchCheckbox.topAnchor.constraint(equalTo: editsCaption.bottomAnchor, constant: 16),
            launchCheckbox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),

            launchCaption.topAnchor.constraint(equalTo: launchCheckbox.bottomAnchor, constant: 8),
            launchCaption.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            launchCaption.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            limitsGrid.topAnchor.constraint(equalTo: launchCaption.bottomAnchor, constant: 16),
            limitsGrid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),

            limitsCaption.topAnchor.constraint(equalTo: limitsGrid.bottomAnchor, constant: 8),
            limitsCaption.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            limitsCaption.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            clientMenu.topAnchor.constraint(equalTo: limitsCaption.bottomAnchor, constant: 20),
            clientMenu.leadingAnchor.constraint(equalTo: clientLabel.trailingAnchor, constant: 8),

            destinationLabel.topAnchor.constraint(equalTo: clientMenu.bottomAnchor, constant: 8),
            destinationLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            destinationLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            preview.topAnchor.constraint(equalTo: destinationLabel.bottomAnchor, constant: 8),
            preview.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            preview.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            preview.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),

            SettingsMetrics.pinnedWidth(of: root),
        ])
        view = root
        observer = NotificationCenter.default.addObserver(
            forName: AgentService.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        showClient()
        refresh()
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    /// Reads the switch and the socket's state into the tab.
    func refresh() {
        guard isViewLoaded else { return }
        enableCheckbox.state = service?.isEnabled == true ? .on : .off
        enableCheckbox.isEnabled = service != nil
        editsCheckbox.state = service?.editsAllowed == true ? .on : .off
        editsCheckbox.isEnabled = service != nil
        launchCheckbox.state = AgentClientConfiguration.launchesApp ? .on : .off
        filesPopup.isEnabled = service != nil
        memoryPopup.isEnabled = service != nil
        if let service {
            filesPopup.selectItem(at: filesPopup.indexOfItem(withRepresentedObject: NSNumber(value: service.backgroundFileLimit)))
            memoryPopup.selectItem(at: memoryPopup.indexOfItem(withRepresentedObject: NSNumber(value: service.backgroundMemoryLimitMiB)))
        }
        statusLabel.stringValue = Self.statusText(of: service)
        statusLabel.textColor = service?.failure == nil ? .secondaryLabelColor : SemanticColors.bad
    }

    /// One line on what the service is doing — the same words the Agent
    /// window and the menu bar use.
    static func statusText(of service: AgentService?) -> String {
        guard let service else { return L("The agent service is not available in this copy of the app.") }
        if let failure = service.failure { return L("Could not start: %1$@", failure) }
        guard service.isRunning else { return L("Switched off.") }
        switch service.connectionCount {
        case 0: return L("Waiting for a connection.")
        case 1: return L("Connected.")
        default: return L("Connections: %1$@.", service.connectionCount)
        }
    }

    // MARK: - The client's configuration

    private var client: AgentClientConfiguration.Client {
        let all = AgentClientConfiguration.Client.allCases
        let index = clientMenu.indexOfSelectedItem
        return all.indices.contains(index) ? all[index] : .claudeCode
    }

    private func showClient() {
        destinationLabel.stringValue = client.destination
        preview.text = AgentClientConfiguration.text(for: client)
        // Another client's text has another length: the window follows it.
        (view.window?.windowController as? SettingsWindowController)?.fitToCurrentTab()
    }

    @objc private func clientChanged() {
        showClient()
    }

    @objc private func editsChanged(_ sender: NSButton) {
        service?.editsAllowed = sender.state == .on
        refresh()
    }

    /// The configuration shown follows at once: it is what the choice is.
    @objc private func launchChanged(_ sender: NSButton) {
        AgentClientConfiguration.launchesApp = sender.state == .on
        showClient()
    }

    @objc private func filesChanged(_ sender: NSPopUpButton) {
        guard let count = (sender.selectedItem?.representedObject as? NSNumber)?.intValue else { return }
        service?.backgroundFileLimit = count
    }

    @objc private func memoryChanged(_ sender: NSPopUpButton) {
        guard let mib = (sender.selectedItem?.representedObject as? NSNumber)?.intValue else { return }
        service?.backgroundMemoryLimitMiB = mib
    }

    /// "256 MB", "1 GB": in the units the Mac's own memory is told in.
    static func memoryTitle(mib: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(mib) << 20, countStyle: .memory)
    }

    @objc private func enableChanged(_ sender: NSButton) {
        service?.isEnabled = sender.state == .on
        refresh()
    }

    // MARK: - For tests

    /// The switch's state.
    var isEnabledShown: Bool { enableCheckbox.state == .on }

    /// Clicks the switch.
    func toggleForTesting() {
        enableCheckbox.performClick(nil)
    }

    /// The edit switch's state, and a click on it.
    var editsAllowedShown: Bool { editsCheckbox.state == .on }

    func toggleEditsForTesting() {
        editsCheckbox.performClick(nil)
    }

    /// The launch switch's state, and a click on it.
    var launchesAppShown: Bool { launchCheckbox.state == .on }

    func toggleLaunchForTesting() {
        launchCheckbox.performClick(nil)
    }

    /// The two limits as the popups show them, and a choice in each.
    var limitsShown: (files: String?, memory: String?) {
        (filesPopup.titleOfSelectedItem, memoryPopup.titleOfSelectedItem)
    }

    func chooseLimits(files: Int, memoryMiB: Int) {
        filesPopup.selectItem(at: filesPopup.indexOfItem(withRepresentedObject: NSNumber(value: files)))
        filesChanged(filesPopup)
        memoryPopup.selectItem(at: memoryPopup.indexOfItem(withRepresentedObject: NSNumber(value: memoryMiB)))
        memoryChanged(memoryPopup)
    }

    /// Picks `client` in the menu, as a click would.
    func choose(_ client: AgentClientConfiguration.Client) {
        clientMenu.selectItem(at: AgentClientConfiguration.Client.allCases.firstIndex(of: client) ?? 0)
        clientChanged()
    }

    /// What the preview shows, and the line above it.
    var previewText: String { preview.text }
    var destinationText: String { destinationLabel.stringValue }
}
