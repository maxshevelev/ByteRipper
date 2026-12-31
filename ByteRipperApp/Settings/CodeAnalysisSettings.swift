import Cocoa
import AppPalette
import CodeAnalysis
import CodeView
import GhidraHost
import HelpBook
import HelpUI
import Localization
import ToolModuleKit

/// The Code Analysis tab of the Settings window: the ByteRipper server or one
/// of the person's own with its address, the token, and whether the server is
/// reached (`Design/SERVER_PLAN.md` §5). The ByteRipper server's address is not
/// shown. A token
/// this Mac keeps is shown as kept, never its text, and can be removed: the
/// tab then says that only the copy on this Mac is read.
final class CodeAnalysisSettingsViewController: NSViewController {
    /// The location the tab sets. The app's own unless a test hands it
    /// another.
    var location: CodeAnalysisLocation = .shared {
        didSet { refresh() }
    }
    /// The review kit the app's MCP offers, which says whether this server
    /// gives this token the review roles. The app's own unless a test hands
    /// it another.
    var reviewKit: ReviewKitCache = AgentService.reviewKit {
        didSet { refresh() }
    }

    private let byteRipperRadio = NSButton(radioButtonWithTitle: "", target: nil, action: nil)
    private let ownRadio = NSButton(radioButtonWithTitle: "", target: nil, action: nil)
    /// Shown in a build that comes with a server.
    private let choiceRows = NSStackView()
    /// The address of the person's own server, the token, and where to get one.
    private var grid = NSGridView()
    private let getTokenButton = NSButton(title: "", target: nil, action: nil)
    private let addressField = NSTextField()
    private let tokenField = NSSecureTextField()
    /// Stands in the field's place while a token is kept.
    private let keptToken = NSStackView()
    private let removeTokenButton = NSButton(title: "", target: nil, action: nil)
    private let connectButton = NSButton(title: "", target: nil, action: nil)
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    /// How to start the review session: shown while the server is
    /// connected and gives this token the review kit.
    let reviewAgents = NSStackView()
    /// The commands and what each role is, under the block's disclosure
    /// triangle: folded away unless the person opened it before.
    let reviewAgentsBody = NSStackView()
    private let reviewAgentsDisclosure = NSButton(title: "", target: nil, action: nil)
    /// Where the disclosure's state is kept between launches.
    static let reviewAgentsExpandedKey = "CodeAnalysisReviewAgentsExpanded"
    /// Whether the UEFI tree draws how far a module's review has got.
    private let readinessCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    /// Whether the Code panel marks what a new revision changed as New.
    private let newMarksCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let reviewClientMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    private lazy var reviewStartLabel = small("")
    private let reviewStartText = CopyableTextView(copyHelp: L("Copy to the clipboard"))
    private var reviewCheck: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    private var accessObserver: NSObjectProtocol?

    override func loadView() {
        let root = NSView()

        // help: settings.code-analysis
        let heading = NSTextField(labelWithString: L("Analysis server"))
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let caption = small(L("A server is shared: every Mac that names it reads the same analyses."))

        // help: settings.code-analysis.server
        for (radio, title, help) in [
            (byteRipperRadio, L("ByteRipper server"), L("Read the analyses from the server ByteRipper comes with")),
            (ownRadio, L("Your own server"), L("Read the analyses from a server whose address you enter")),
        ] {
            radio.title = title
            radio.target = self
            radio.action = #selector(choiceChanged(_:))
            ControlHelp.describe(radio, help)
        }
        choiceRows.setViews([byteRipperRadio, ownRadio], in: .leading)
        choiceRows.orientation = .vertical
        choiceRows.alignment = .leading
        choiceRows.spacing = 6
        let addressLabel = NSTextField(labelWithString: L("Address:"))
        addressField.placeholderString = "http://100.64.0.7:8765"
        ControlHelp.describe(addressField, L("The analysis server's address, as http://host:port"))
        addressField.delegate = self
        let tokenLabel = NSTextField(labelWithString: L("Token:"))
        ControlHelp.describe(tokenField, L("The token made for this Mac in the server's console"))
        let keptMark = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil) ?? NSImage())
        keptMark.contentTintColor = SemanticColors.good
        removeTokenButton.title = L("Remove Token…")
        removeTokenButton.bezelStyle = .rounded
        removeTokenButton.target = self
        removeTokenButton.action = #selector(askToRemoveToken)
        ControlHelp.describe(removeTokenButton, L("Delete the token from this Mac and disconnect from the server"))
        keptToken.setViews([keptMark, NSTextField(labelWithString: L("Kept on this Mac")), removeTokenButton], in: .leading)
        keptToken.spacing = 6
        let tokenCell = NSStackView(views: [tokenField, keptToken])
        tokenField.delegate = self
        getTokenButton.title = L("Get Token…")
        getTokenButton.bezelStyle = .rounded
        getTokenButton.target = self
        getTokenButton.action = #selector(getToken)
        ControlHelp.describe(getTokenButton, L("Open the server's site in the browser: a token is made there, in your account"))
        tokenCell.orientation = .vertical
        tokenCell.alignment = .leading
        connectButton.title = L("Connect")
        connectButton.bezelStyle = .rounded
        connectButton.target = self
        connectButton.action = #selector(connect)
        ControlHelp.describe(connectButton, L("Read the analyses from this server"))
        grid = NSGridView(views: [[addressLabel, addressField], [tokenLabel, tokenCell], [NSGridCell.emptyContentView, getTokenButton]])
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        for row in 0..<2 { grid.row(at: row).yPlacement = .center }
        addressField.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        tokenField.widthAnchor.constraint(equalTo: addressField.widthAnchor).isActive = true

        statusLabel.font = .systemFont(ofSize: 11)
        buildReviewAgents()
        let server = NSStackView(views: [choiceRows, grid])
        server.orientation = .vertical
        server.alignment = .leading
        server.spacing = 10
        let tail = NSStackView(views: [statusLabel, reviewAgents])
        tail.orientation = .vertical
        tail.alignment = .leading
        tail.spacing = 8
        statusLabel.widthAnchor.constraint(equalTo: tail.widthAnchor).isActive = true
        reviewAgents.widthAnchor.constraint(equalTo: tail.widthAnchor).isActive = true

        let help = HelpButton.standard(for: .topic(.codeAnalyses))

        // Both switches are read where they are drawn — the tree's badge and
        // the Code panel's marks — and both are told when they move, so a
        // panel on screen follows at once.
        // help: settings.code-analysis.readiness
        readinessCheckbox.title = L("Show how far a module's review has got")
        readinessCheckbox.target = self
        readinessCheckbox.action = #selector(readinessChanged(_:))
        ControlHelp.describe(readinessCheckbox, L("In the UEFI tree, a circle after an analysed module: empty, half filled or filled as its review progresses"))
        // help: settings.code-analysis.new-marks
        newMarksCheckbox.title = L("Mark what a new revision changed as New")
        newMarksCheckbox.target = self
        newMarksCheckbox.action = #selector(newMarksChanged(_:))
        ControlHelp.describe(newMarksCheckbox, L("The Code panel marks the functions and descriptions a newer revision changed until they are opened"))
        let displayLabel = NSTextField(labelWithString: L("Display"))
        displayLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        for subview in [heading, caption, server, connectButton, tail, displayLabel, readinessCheckbox, newMarksCheckbox, help] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            help.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
            help.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            heading.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            heading.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            caption.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
            caption.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 38),
            caption.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            server.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 12),
            server.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            connectButton.centerYAnchor.constraint(equalTo: tokenCell.centerYAnchor),
            connectButton.leadingAnchor.constraint(equalTo: grid.trailingAnchor, constant: 8),
            connectButton.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),

            tail.topAnchor.constraint(equalTo: server.bottomAnchor, constant: 8),
            tail.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            tail.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            displayLabel.topAnchor.constraint(equalTo: tail.bottomAnchor, constant: 16),
            displayLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            readinessCheckbox.topAnchor.constraint(equalTo: displayLabel.bottomAnchor, constant: 8),
            readinessCheckbox.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            readinessCheckbox.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            newMarksCheckbox.topAnchor.constraint(equalTo: readinessCheckbox.bottomAnchor, constant: 6),
            newMarksCheckbox.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            newMarksCheckbox.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            newMarksCheckbox.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),

            SettingsMetrics.pinnedWidth(of: root),
        ])
        view = root
        observer = NotificationCenter.default.addObserver(
            forName: CodeAnalysisLocation.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // The account's level can change while the connection stays.
        accessObserver = NotificationCenter.default.addObserver(
            forName: CodeAnalysisLocation.agentAccessDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkReviewAgents() }
        }
        addressField.stringValue = location.serverAddress
        refresh()
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let accessObserver { NotificationCenter.default.removeObserver(accessObserver) }
        reviewCheck?.cancel()
    }

    /// How to start the session that runs this Mac's reviews, under a
    /// disclosure triangle. What it does, what it needs and why its command
    /// is typed in it is the help page's to say.
    // help: settings.code-analysis.review-agents
    private func buildReviewAgents() {
        reviewAgentsDisclosure.bezelStyle = .disclosure
        reviewAgentsDisclosure.setButtonType(.pushOnPushOff)
        reviewAgentsDisclosure.title = ""
        reviewAgentsDisclosure.target = self
        reviewAgentsDisclosure.action = #selector(reviewAgentsToggled(_:))
        ControlHelp.describe(reviewAgentsDisclosure, L("Show or hide how to start the review agents"))
        let title = NSTextField(labelWithString: L("Review agents"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        title.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(reviewAgentsTitleClicked)))
        let header = NSStackView(views: [reviewAgentsDisclosure, title])
        header.orientation = .horizontal
        header.spacing = 4
        reviewClientMenu.addItems(withTitles: Self.reviewClients.map(\.title))
        let kept = AppDefaults.store.string(forKey: Self.reviewClientKey).flatMap(AgentClientConfiguration.Client.init)
        reviewClientMenu.selectItem(at: kept.flatMap(Self.reviewClients.firstIndex(of:)) ?? 0)
        reviewClientMenu.target = self
        reviewClientMenu.action = #selector(reviewClientChanged)
        ControlHelp.describe(reviewClientMenu, L("The program the review agents run in"))
        let clientRow = NSStackView(views: [NSTextField(labelWithString: L("Client:")), reviewClientMenu])
        clientRow.orientation = .horizontal
        clientRow.alignment = .firstBaseline
        clientRow.spacing = 8
        let body = [clientRow, reviewStartLabel, reviewStartText,
                    small(L("The session gives each module to an agent of its own and checks the result."))]
        showReviewClient()
        for view in body {
            reviewAgentsBody.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: reviewAgentsBody.widthAnchor).isActive = true
        }
        reviewAgentsBody.orientation = .vertical
        reviewAgentsBody.alignment = .leading
        reviewAgentsBody.spacing = 6
        reviewAgents.addArrangedSubview(header)
        reviewAgents.addArrangedSubview(reviewAgentsBody)
        reviewAgentsBody.widthAnchor.constraint(equalTo: reviewAgents.widthAnchor).isActive = true
        reviewAgents.orientation = .vertical
        reviewAgents.alignment = .leading
        reviewAgents.spacing = 8
        reviewAgents.isHidden = true
        let expanded = AppDefaults.store.bool(forKey: Self.reviewAgentsExpandedKey)
        reviewAgentsDisclosure.state = expanded ? .on : .off
        reviewAgentsBody.isHidden = !expanded
    }

    /// Whether the commands are shown under the block's title.
    var reviewAgentsExpanded: Bool { !reviewAgentsBody.isHidden }

    /// Opens or folds the commands, as a click on the triangle does.
    func toggleReviewAgentsForTesting() { reviewAgentsDisclosure.performClick(nil) }

    @objc private func reviewAgentsTitleClicked() { reviewAgentsDisclosure.performClick(nil) }

    @objc private func reviewAgentsToggled(_ sender: NSButton) {
        let expanded = sender.state == .on
        AppDefaults.store.set(expanded, forKey: Self.reviewAgentsExpandedKey)
        reviewAgentsBody.isHidden = !expanded
        (view.window?.windowController as? SettingsWindowController)?.fitToCurrentTab()
    }

    /// The clients a review can be started in.
    static let reviewClients = AgentClientConfiguration.Client.allCases.filter { $0.reviewStart != nil }
    static let reviewClientKey = "CodeAnalysisReviewClient"

    private var reviewClient: AgentClientConfiguration.Client {
        let index = reviewClientMenu.indexOfSelectedItem
        return Self.reviewClients.indices.contains(index) ? Self.reviewClients[index] : .claudeCode
    }

    /// What is typed in the session of the chosen client. A prompt's command
    /// is never given to a client as it starts: Claude Code knows a server's
    /// prompts only after connecting to it, and answers "Unknown command".
    private func showReviewClient() {
        guard let start = reviewClient.reviewStart else { return }
        switch start {
        case .command:
            reviewStartLabel.stringValue = L("Type this command in the session, then say which module to review:")
        case .message:
            reviewStartLabel.stringValue = L("Send this message in the session, then say which module to review:")
        }
        reviewStartText.text = start.text
    }

    @objc private func reviewClientChanged() {
        AppDefaults.store.set(reviewClient.rawValue, forKey: Self.reviewClientKey)
        showReviewClient()
        (view.window?.windowController as? SettingsWindowController)?.fitToCurrentTab()
    }

    /// Chooses a client, as the menu does.
    func chooseReviewClientForTesting(_ client: AgentClientConfiguration.Client) {
        reviewClientMenu.selectItem(at: Self.reviewClients.firstIndex(of: client) ?? 0)
        reviewClientChanged()
    }

    /// Whether a review can be started: the server is connected, and the last
    /// fetch of its kit took it — a token without `ghidra.use` is refused it —
    /// with the role in it, which an older server's kit has not got.
    static func showsReviewAgents(state: CodeAnalysisLocation.State, kitFetched: Bool?, hasRole: Bool) -> Bool {
        guard case .connected = state else { return false }
        return kitFetched == true && hasRole
    }

    /// Asks the server for its kit again and shows or hides the commands.
    private func checkReviewAgents() {
        reviewCheck?.cancel()
        let state = location.state
        guard case .connected = state else {
            if !reviewAgents.isHidden {
                reviewAgents.isHidden = true
                (view.window?.windowController as? SettingsWindowController)?.fitToCurrentTab()
            }
            return
        }
        let kit = reviewKit
        reviewCheck = Task { [weak self] in
            let current = await kit.current(force: true)
            let fetched = await kit.fetched
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                let hidden = !Self.showsReviewAgents(state: self.location.state, kitFetched: fetched,
                                                     hasRole: current?.prompts.isEmpty == false)
                guard self.reviewAgents.isHidden != hidden else { return }
                self.reviewAgents.isHidden = hidden
                // The block's height comes and goes with it: the window follows.
                (self.view.window?.windowController as? SettingsWindowController)?.fitToCurrentTab()
            }
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    private func small(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        return label
    }

    /// Reads the choice and the connection into the tab.
    func refresh() {
        guard isViewLoaded else { return }
        choiceRows.isHidden = location.byteRipperServer == nil
        let builtIn = location.choice == .byteRipper
        byteRipperRadio.state = builtIn ? .on : .off
        ownRadio.state = builtIn ? .off : .on
        showToken()
        readinessCheckbox.state = CodeReadinessDisplay.showsReadiness ? .on : .off
        newMarksCheckbox.state = CodeRevisionSeen.tracksNewMarks ? .on : .off
        statusLabel.stringValue = Self.statusText(of: location.state, copyingList: location.isCopyingList)
        switch location.state {
        case .unreachable, .refused:
            statusLabel.textColor = SemanticColors.bad
        default:
            statusLabel.textColor = .secondaryLabelColor
        }
        checkReviewAgents()
    }

    /// The kept token where the tab names the server it is for; another
    /// server's has to be entered. Connect stands where there is something to
    /// connect: a token typed, an address whose token is kept, or a server that
    /// is not reached, to be tried at once.
    private func showToken() {
        let builtIn = location.choice == .byteRipper
        let kept = builtIn ? location.hasByteRipperToken : location.hasToken(for: addressField.stringValue)
        tokenField.isHidden = kept
        keptToken.isHidden = !kept
        let typed = addressField.stringValue.trimmingCharacters(in: .whitespaces)
        var isConnected = false
        if case .connected = location.state { isConnected = true }
        connectButton.isHidden = kept && isConnected && (builtIn || typed == location.serverAddress)
        connectButton.isEnabled = kept || !tokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let height = (grid.row(at: 0).isHidden, grid.row(at: 2).isHidden)
        grid.row(at: 0).isHidden = builtIn
        grid.row(at: 2).isHidden = !builtIn || kept
        if height != (grid.row(at: 0).isHidden, grid.row(at: 2).isHidden) {
            (view.window?.windowController as? SettingsWindowController)?.fitToCurrentTab()
        }
    }

    /// Types an address or a token, and a click on Connect, for a test.
    func typeAddressForTesting(_ text: String) {
        addressField.stringValue = text
        showToken()
    }
    func typeTokenForTesting(_ text: String) {
        tokenField.stringValue = text
        showToken()
    }
    func chooseForTesting(_ choice: CodeAnalysisLocation.Choice) {
        (choice == .byteRipper ? byteRipperRadio : ownRadio).performClick(nil)
    }
    /// What the tab shows, for a test.
    var showsChoice: Bool { !choiceRows.isHidden }
    var showsAddress: Bool { !grid.row(at: 0).isHidden }
    var showsGetToken: Bool { !grid.row(at: 2).isHidden }
    var canConnect: Bool { !connectButton.isHidden && connectButton.isEnabled }
    func connectForTesting() { connectButton.performClick(nil) }

    /// One line on where the analyses are read from now.
    static func statusText(of state: CodeAnalysisLocation.State, copyingList: Bool = false) -> String {
        switch state {
        case .local:
            return L("No token: only the analyses copied to this Mac are shown.")
        case .connecting:
            return L("Connecting to the analysis server…")
        case .connected:
            return copyingList ? L("Connected. The list of analyses is being loaded…")
                : L("Connected. Analyses are read from the server and follow it.")
        case .refused(let reason):
            // The reason is the whole story — no token kept, a token the
            // server does not know, a right it lacks — so it leads the line.
            return L("%1$@ What this Mac has read is shown.", reason)
        case .unreachable(let reason):
            return L("The server cannot be reached; what this Mac has read is shown. %1$@", reason)
        }
    }

    // MARK: - Actions

    @objc private func choiceChanged(_ sender: NSButton) {
        // What was typed for one server is not for the other.
        tokenField.stringValue = ""
        location.choose(sender === byteRipperRadio ? .byteRipper : .own)
        refresh()
    }

    @objc private func getToken() {
        guard let site = location.byteRipperServer else { return }
        NSWorkspace.shared.open(site)
    }

    /// The server shows a token's text once, so one removed by a slip is gone:
    /// asked first.
    @objc private func askToRemoveToken() {
        let alert = NSAlert()
        alert.messageText = L("Remove the token from this Mac?")
        alert.informativeText = L("ByteRipper disconnects from the server and shows only the analyses copied to this Mac. To connect again, a token has to be entered.")
        alert.addButton(withTitle: L("Remove Token"))
        alert.addButton(withTitle: L("Cancel"))
        guard let window = view.window else { return }
        alert.beginSheetModal(for: window) { [weak self] answer in
            MainActor.assumeIsolated {
                if answer == .alertFirstButtonReturn { self?.removeToken() }
            }
        }
    }

    /// What the sheet's button does.
    func removeToken() {
        do {
            try location.removeToken()
            refresh()
        } catch {
            say(error)
        }
    }

    /// What the tab shows of the token, for a test.
    var showsKeptToken: Bool { !keptToken.isHidden && tokenField.isHidden }

    @objc private func readinessChanged(_ sender: NSButton) {
        CodeReadinessDisplay.set(showsReadiness: sender.state == .on)
    }

    @objc private func newMarksChanged(_ sender: NSButton) {
        CodeRevisionSeen.set(tracksNewMarks: sender.state == .on)
    }

    /// The two display switches, and a click on each, for a test.
    var showsReadinessShown: Bool { readinessCheckbox.state == .on }
    var tracksNewMarksShown: Bool { newMarksCheckbox.state == .on }
    func toggleReadinessForTesting() { readinessCheckbox.performClick(nil) }
    func toggleNewMarksForTesting() { newMarksCheckbox.performClick(nil) }

    @objc private func connect() {
        do {
            // What was typed while another address stood there is not for this one.
            let token = tokenField.isHidden ? nil : tokenField.stringValue
            if location.choice == .byteRipper {
                try location.connectToByteRipper(token: token)
            } else {
                try location.connect(server: addressField.stringValue, token: token)
            }
            tokenField.stringValue = ""
        } catch {
            return say(error)
        }
        refresh()
    }

    private func say(_ error: Error) {
        statusLabel.stringValue = (error as? RemoteStore.Failure).map(Self.words) ?? error.localizedDescription
        statusLabel.textColor = SemanticColors.bad
    }

    private static func words(_ failure: RemoteStore.Failure) -> String {
        if case .unexpected(let reason) = failure { return reason }
        return failure.description
    }
}

extension CodeAnalysisSettingsViewController: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) { showToken() }
}
