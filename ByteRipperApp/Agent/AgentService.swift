import Analytics
import Cocoa
import AgentDocuments
import AgentKit
import CodeAnalysis
import GhidraHost
import Localization
import ToolModuleKit

/// The agent service: the socket an agent's client reaches the app on, the
/// connections made to it, and the log of what they asked
/// (`Design/AGENT_PLAN.md`).
///
/// A service of the app, not a tool-module: one tool-module is open per tab
/// and it stops when another is picked, while an agent has to keep working
/// whatever the left panel shows. It lives as long as the app, and is off
/// until the person switches it on in Settings.
@MainActor
final class AgentService {
    /// Posted whenever what the Agent window or the status bar shows has
    /// changed: the switch, the socket, a connection, a call.
    static let didChange = Notification.Name("dev.maxik.ByteRipper.agentServiceDidChange")

    /// The app's one service, for the Settings tab and the Agent window to
    /// show. Set at launch; nil in the test host, which never opens the
    /// socket, and in a test that builds a service of its own.
    static weak var shared: AgentService?

    /// Where the switch is kept.
    static let enabledKey = "AgentServiceEnabled"
    /// Where the edit switch is kept: whether an agent may change an open
    /// file. Off after an install, and independent of the service's switch.
    static let editsKey = "AgentEditsAllowed"
    /// Where the bounds on the files an agent opened by path are kept: how
    /// many, and how many MiB between them (`AgentBackgroundLimits`).
    static let backgroundFilesKey = "AgentBackgroundFileLimit"
    static let backgroundMemoryKey = "AgentBackgroundMemoryLimitMiB"
    /// The Mac's memory, which the memory bound offered is a share of.
    static let physicalMemory = ProcessInfo.processInfo.physicalMemory
    /// How many calls the log keeps.
    static let logLimit = 500

    let desk: AgentDesk
    let socketPath: String
    private let defaults: UserDefaults
    private let hostTools: AgentHostTools
    /// The agent's annotations, which the Agent window lists and clears too.
    let annotationTools: AgentAnnotationTools
    /// Background documents, surveys and findings; the window lists the
    /// findings.
    let dumpTools: AgentDumpTools
    /// `write`, and the gate every module's edit goes through.
    let editTools: AgentEditTools
    private let moduleTools: AgentModuleTools
    /// `diff`, `compare` and `reveal_diff`.
    let diffTools: AgentDiffTools
    let findTools: AgentFindTools
    let refsTools: AgentRefsTools
    /// The stored code analysis of a Code panel, read as a model.
    let codeTools: AgentCodeTools
    /// The review in Ghidra, relayed to the analysis server.
    let ghidraTools: AgentGhidraTools
    private let modules: [any ToolModule.Type]
    /// What the tools of the code are listed by: the account's level on the
    /// analysis server. Everything where no location is given, as in a test.
    private var access: AgentAccess
    private let location: CodeAnalysisLocation?
    /// Counts the changes of `access`, for `AgentConnection.serve`.
    private var turn = 0
    /// Built again when `access` changes; the open connections are given it.
    private(set) lazy var server = makeServer()

    private func makeServer() -> AgentServer {
        let access = self.access, known = Set(everyTool.map(\.tool.name))
        return AgentServer(
            info: AgentServerInfo(name: "byteripper", version: Self.appVersion, title: "ByteRipper"),
            instructions: Self.instructions,
            tools: catalogue.map { trimming(linking(noted($0.tool))) },
            content: Self.kitContent,
            // The analysis server's bound: a large function's C or listing is one
            // answer, which at 24 KiB a review could not read at all.
            limits: .init(maxAnswerBytes: 96 << 10),
            leftOut: { access.refusal(of: $0, among: known) })
    }

    /// The account's level, the token or the server changed: the tools appear
    /// and go in the sessions that are open.
    @objc private func accessMayHaveChanged() {
        guard let now = location?.agentAccess, now != access else { return }
        access = now
        catalogue = listed()
        server = makeServer()
        turn += 1
        for connection in served.values {
            Task { [server, turn] in await connection.serve(server, turn: turn) }
        }
        changed()
    }

    /// The review kit of the analysis server Settings ▸ Code Analysis names —
    /// the lead's role as a prompt, its subagents' roles and the review rules as
    /// resources (`ReviewKit`) — kept beside the store so a session started while the
    /// server cannot be reached still has the last copy. Nothing is offered
    /// without a server: the kit describes a server's tools.
    // help: agent.review-kit
    static let reviewKit = ReviewKitCache(
        folder: CodeAnalysisPaths.defaultRoot.deletingLastPathComponent()
            .appendingPathComponent("Review Kit", isDirectory: true),
        source: {
            await MainActor.run { () -> ReviewKitCache.Source? in
                let location = CodeAnalysisLocation.shared
                guard location.agentAccess.offersKit, let server = location.server else { return nil }
                return GhidraRemote(base: server.url, token: server.token).kitSource
            }
        })

    private static let kitContent = ReviewKitContent(cache: reviewKit, mac: { macName })

    /// This Mac's name, which a role puts in the name its agents give the
    /// server ("Reviewer · Bench-Mac").
    nonisolated static var macName: String {
        Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    }

    /// The tools an agent is given, in the order `tools/list` gives them, with
    /// where each comes from and what it does — what the Agent window's Tools
    /// page lists.
    private(set) lazy var catalogue: [AgentToolEntry] = listed()

    private func listed() -> [AgentToolEntry] {
        let given = Dictionary(access.tools(of: everyTool.map(\.tool)).map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        return everyTool.compactMap { entry in
            given[entry.tool.name].map { AgentToolEntry(tool: $0, group: entry.group, kind: entry.kind) }
        }
    }

    /// Every tool this build has, whatever the account may use.
    private lazy var everyTool: [AgentToolEntry] = {
        func entries(_ tools: [AgentTool], _ group: AgentToolGroup) -> [AgentToolEntry] {
            tools.map { tool in
                AgentToolEntry(tool: tool, group: group,
                               kind: group.isEdits ? .edit : tool.annotations.readOnly ? .read : .screen)
            }
        }
        var list = entries(hostTools.tools(), .files)
        list += entries(annotationTools.tools(), .annotations)
        list += entries(dumpTools.tools(), .dumps)
        list += entries(diffTools.tools(), .comparison)
        list += entries(findTools.tools() + refsTools.tools(), .search)
        list += entries(codeTools.tools(), .panels)
        list += entries(ghidraTools.tools() + [Self.kitContent.rulesTool()], .ghidra)
        list += entries(editTools.tools(), .edits)
        // A module's tools under the module; its edits are edits.
        let modules = self.modules
        for tool in moduleTools.tools(modules: modules) {
            let module = modules.first { module in
                (module.agentQueries.map(\.name) + module.agentComparisons.map(\.name)
                    + module.agentEdits.map(\.name) + module.agentActions.map(\.name)).contains(tool.name)
            }
            let edits = module?.agentEdits.contains { $0.name == tool.name } ?? false
            list.append(AgentToolEntry(tool: tool, group: module.map { .module($0) } ?? .panels,
                                       kind: edits ? .edit : tool.annotations.readOnly ? .read : .screen))
        }
        return list
    }()

    /// How each tool has been used since the app started, by name. Kept
    /// apart from the log, which keeps only its last calls.
    private(set) var toolStats: [String: AgentToolStats] = [:]

    /// `tool`, bringing the background files back inside their bounds once
    /// it has answered: a file grows as it is asked about, and whatever the
    /// call opened or parsed is counted now.
    private func trimming(_ tool: AgentTool) -> AgentTool {
        AgentTool(name: tool.name, title: tool.title, description: tool.description,
                  inputSchema: tool.inputSchema, annotations: tool.annotations) { [weak self] call in
            do {
                let answer = try await tool.run(call)
                await self?.desk.background.trim()
                return answer
            } catch {
                await self?.desk.background.trim()
                throw error
            }
        }
    }

    /// `tool`, with a `link` beside every UEFI node's `label` in its answer
    /// when the answer's `document` is a file on disk (`AgentNodeURLs`).
    /// The links are added after the tool has cut its page, so the tool is
    /// given a quarter less room; an answer they would still push over the
    /// bound goes without them.
    private func linking(_ tool: AgentTool) -> AgentTool {
        AgentTool(name: tool.name, title: tool.title, description: tool.description,
                  inputSchema: tool.inputSchema, annotations: tool.annotations) { [weak self] call in
            var arguments = call.arguments
            let bound = arguments.answerBound
            arguments.answerBound = bound / 4 * 3
            let answer = try await tool.run(AgentCall(tool: call.tool, arguments: arguments, progress: call.progress))
            guard case .json(var value) = answer, case .string(let id)? = value["document"] else { return answer }
            // The document by the name the person knows it by.
            if case .object(var members) = value, let label = await self?.label(of: id), label != id {
                members["document_label"] = .string(label)
                value = .object(members)
            }
            guard let file = await self?.diskFile(of: id) else { return .json(value) }
            let linked = AgentNodeURLs.adding(to: value, file: file)
            return linked.jsonText.utf8.count <= bound ? .json(linked) : .json(value)
        }
    }

    /// Opens node `id` of the file at `file` in the UEFI Structure panel — the
    /// tab that has the file, or a new one — as a click on an agent's node
    /// link asks (`AgentNodeURLs`). The same steps an agent takes: the panel,
    /// then the node, each a step of the navigation history.
    // help: agent.node-link
    func openNode(file: URL, id: String?) async {
        guard FileManager.default.fileExists(atPath: file.path) else {
            Self.say(L("The file is not there"), L("“%1$@” has been moved or deleted since the agent named it.", file.path))
            return
        }
        var place = desk.onScreenPlace(of: file)
        if place == nil {
            dumpTools.openInNewTab(file)
            place = desk.onScreenPlace(of: file)
        }
        guard let place, let controller = place.controller else { return }
        desk.bringForward(place)
        NSApp.activate(ignoringOtherApps: true)
        controller.view.window?.makeKeyAndOrderFront(nil)
        let tools = server.tools
        func run(_ name: String, _ arguments: [String: JSONValue]) async -> String? {
            guard let tool = tools.first(where: { $0.name == name }) else { return "no \(name)" }
            do {
                _ = try await tool.run(AgentCall(tool: name, arguments: AgentArguments(arguments)))
                return nil
            } catch {
                return "\(error)"
            }
        }
        // A link to the file itself stops here, the file in front.
        guard let id else { return }
        _ = await run("open_panel", ["document": .string(place.id), "module": "uefi-structure"])
        if await run("uefi_select", ["document": .string(place.id), "node": .string(id)]) != nil {
            Self.say(L("The node is not there"), L("“%1$@” has no node the link names; the file may have changed since.",
                                                    file.lastPathComponent))
        }
    }

    private static func say(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    /// What document `id` is called to the person.
    private func label(of id: String) -> String? {
        desk.places().first { $0.id == id }?.label
    }

    /// The file on disk document `id` is, as a whole — not a part, not a
    /// document never saved: what a node link can name.
    private func diskFile(of id: String) -> URL? {
        guard let place = desk.places().first(where: { $0.id == id }), place.pane.origin == nil,
              !place.pane.isUntitled, let document = place.pane.document else { return nil }
        return document.url
    }

    /// `tool`, saying so when the call names a document that is not the
    /// focused one but its part or its parent: the focus is on the decoded
    /// block and the call went to the dump it came from, or the other way
    /// round. Read before the call — `open_part` moves the focus — and added
    /// to a refusal too, where it most often explains one: a node id of one
    /// of the two is not a node of the other.
    private func noted(_ tool: AgentTool) -> AgentTool {
        AgentTool(name: tool.name, title: tool.title, description: tool.description,
                  inputSchema: tool.inputSchema, annotations: tool.annotations) { [weak self] call in
            let note = await self?.focusNote(call.arguments)
            do {
                let answer = try await tool.run(call)
                guard let note, case .json(.object(var members)) = answer else { return answer }
                members["focus_note"] = .string(note)
                return .json(.object(members))
            } catch let error as AgentToolError {
                guard let note else { throw error }
                throw AgentToolError(error.message + " " + note)
            }
        }
    }

    func focusNote(_ arguments: AgentArguments) -> String? {
        guard let named = try? arguments.optionalString("document"), let focused = desk.focused(),
              focused.id != named, let place = try? desk.place(named: named) else { return nil }
        if Self.isPart(focused.pane, of: place.pane) {
            return "The focus is on \(focused.id), a part of \(named); this call went to \(named), as `document` asked. "
                + "The part's nodes have ids of their own."
        }
        if Self.isPart(place.pane, of: focused.pane) {
            return "The focus is on \(focused.id); this call went to \(named), a part of it, as `document` asked. "
                + "The part's nodes have ids of their own."
        }
        return nil
    }

    /// Whether `pane` was taken out of `other`, directly or through parts.
    private static func isPart(_ pane: PaneViewModel, of other: PaneViewModel) -> Bool {
        var parent = pane.origin?.parent
        while let at = parent {
            if at === other { return true }
            parent = at.origin?.parent
        }
        return false
    }

    private var listener: UnixSocketListener?
    private var connections: [ObjectIdentifier: UnixSocketConnection] = [:]
    /// What answers each of them.
    private var served: [ObjectIdentifier: AgentConnection] = [:]
    /// The number the next connection gets in the log, from 1 each launch.
    private var nextConnectionNumber = 1
    /// The connections whose client has sent a message. A socket alone is
    /// not an agent: Claude Desktop, starting its servers, launches the relay,
    /// abandons it a second later for a fresh one, and leaves the first
    /// running with its pipes open. That relay connects and never speaks,
    /// and counting it showed two agents where there was one.
    private var clients: Set<ObjectIdentifier> = []

    /// Why the socket could not be opened, when it could not — another copy
    /// of the app holds it, the folder cannot be written. Nil while running
    /// or switched off.
    private(set) var failure: String?
    /// The calls made, oldest first, at most `logLimit` of them.
    private(set) var log: [AgentCallRecord] = []

    init(desk: AgentDesk, defaults: UserDefaults = .standard,
         socketPath: String = AgentEndpoint.socketPath(),
         modules: [any ToolModule.Type] = ToolRegistry.modules,
         location: CodeAnalysisLocation? = nil) {
        self.location = location
        self.access = location?.agentAccess ?? .earlier
        self.desk = desk
        self.defaults = defaults
        self.socketPath = socketPath
        self.modules = modules
        self.hostTools = AgentHostTools(desk: desk)
        self.annotationTools = AgentAnnotationTools(desk: desk)
        self.dumpTools = AgentDumpTools(desk: desk)
        self.editTools = AgentEditTools(desk: desk)
        self.diffTools = AgentDiffTools(desk: desk, modules: { modules })
        self.findTools = AgentFindTools(desk: desk, diff: diffTools)
        self.refsTools = AgentRefsTools(desk: desk, diff: diffTools)
        self.codeTools = AgentCodeTools(desk: desk)
        self.ghidraTools = AgentGhidraTools(desk: desk)
        self.moduleTools = AgentModuleTools(desk: desk, edits: editTools, modules: { modules })
        editTools.isAllowed = { [weak self] in self?.editsAllowed ?? false }
        editTools.locate = { [diffTools] host, range in
            await diffTools.locate(host, [range]).first?.map(AgentDiffTools.placeJSON) ?? []
        }
        annotationTools.onChange = { [weak self] in self?.changed() }
        annotationTools.openInNewTab = { [weak dumpTools] url in dumpTools?.openInNewTab(url) }
        annotationTools.locate = { [diffTools] host, range in
            await diffTools.locate(host, [range]).first?.map(AgentDiffTools.placeJSON) ?? []
        }
        // Every pane draws the annotations on its bytes from here, and every
        // tab's Notes panel lists them.
        AgentAnnotationTools.current = annotationTools
        PaneViewModel.annotationSource = { [weak annotationTools] pane in annotationTools?.annotations(for: pane) ?? [] }
        PaneViewModel.annotationTitles = { [weak annotationTools] in annotationTools?.titles() ?? [:] }
        desk.background.fileLimit = backgroundFileLimit
        desk.background.memoryLimit = backgroundMemoryLimitMiB << 20
        // A survey runs the other tools; it finds them in the finished list.
        dumpTools.toolNamed = { [weak self] name in self?.server.tools.first { $0.name == name } }
        if let location {
            NotificationCenter.default.addObserver(self, selector: #selector(accessMayHaveChanged),
                                                   name: CodeAnalysisLocation.agentAccessDidChange, object: location)
        }
    }

    // MARK: - The switch

    var isEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        set {
            defaults.set(newValue, forKey: Self.enabledKey)
            apply()
        }
    }

    /// Whether an agent may write into an open file (`AgentEditTools`).
    var editsAllowed: Bool {
        get { defaults.bool(forKey: Self.editsKey) }
        set {
            defaults.set(newValue, forKey: Self.editsKey)
            changed()
        }
    }

    /// How many files an agent opened by path stay parsed at once.
    var backgroundFileLimit: Int {
        get {
            AgentBackgroundLimits.snapped(defaults.object(forKey: Self.backgroundFilesKey) as? Int,
                                          to: AgentBackgroundLimits.fileChoices,
                                          fallback: AgentBackgroundLimits.defaultFiles)
        }
        set {
            defaults.set(newValue, forKey: Self.backgroundFilesKey)
            desk.background.fileLimit = backgroundFileLimit
            changed()
        }
    }

    /// The memory bounds this Mac is offered, in MiB.
    static var memoryChoicesMiB: [Int] {
        AgentBackgroundLimits.memoryChoicesMiB(physicalMemory: physicalMemory)
    }

    /// How many MiB those files may hold between them.
    var backgroundMemoryLimitMiB: Int {
        get {
            AgentBackgroundLimits.snapped(defaults.object(forKey: Self.backgroundMemoryKey) as? Int,
                                          to: Self.memoryChoicesMiB,
                                          fallback: AgentBackgroundLimits.defaultMemoryMiB(physicalMemory: Self.physicalMemory))
        }
        set {
            defaults.set(newValue, forKey: Self.backgroundMemoryKey)
            desk.background.memoryLimit = backgroundMemoryLimitMiB << 20
            changed()
        }
    }

    var isRunning: Bool { listener != nil }
    /// The agents connected: the connections whose client has spoken.
    var connectionCount: Int { clients.count }

    /// Whether an agent is at work: a call is running, or one ended less than
    /// `activityHold` ago. A call often takes a few milliseconds, and a mark
    /// that showed only the running ones would never be seen; held a moment
    /// after each, a run of calls reads as one stretch of work.
    private(set) var isActive = false
    static let activityHold: Duration = .seconds(2)
    private var activityEnd: Task<Void, Never>?

    /// The service's picture: a plug, hollow while no agent is connected and
    /// filled while one is. One name for every place that shows the service —
    /// the menu bar, the window's toolbar, the Settings tab — so they cannot
    /// disagree about it. The plug is macOS 15's; macOS 14 has no such symbol
    /// and keeps the three joined points it had before.
    static func symbolName(connected: Bool) -> String {
        if #available(macOS 15, *) {
            return connected ? "powerplug.portrait.fill" : "powerplug.portrait"
        }
        return connected ? "point.3.filled.connected.trianglepath.dotted" : "point.3.connected.trianglepath.dotted"
    }

    /// Opens or closes the socket to match the switch.
    func apply() {
        if isEnabled { start() } else { stop() }
    }

    private func start() {
        guard listener == nil else { return }
        let listener = UnixSocketListener(path: socketPath)
        do {
            try listener.start { [weak self] socket in
                Task { @MainActor in self?.adopt(socket) }
            }
            self.listener = listener
            failure = nil
        } catch {
            failure = "\(error)"
        }
        changed()
    }

    /// Closes the socket and every connection on it. A client finds the relay
    /// gone and starts it again when it next needs it.
    func stop() {
        listener?.stop()
        listener = nil
        for socket in connections.values { socket.close() }
        connections.removeAll()
        served.removeAll()
        clients.removeAll()
        activityEnd?.cancel()
        activityEnd = nil
        isActive = false
        // Nobody is left to ask about them, and each holds a parsed image.
        desk.background.closeAll()
        failure = nil
        changed()
    }

    // MARK: - Connections

    private func adopt(_ socket: UnixSocketConnection) {
        guard isRunning else {
            socket.close()
            return
        }
        let key = ObjectIdentifier(socket)
        connections[key] = socket
        let number = nextConnectionNumber
        nextConnectionNumber += 1
        let label = AgentConnectionTag(number: number,
                                       about: Self.connectionAbout(socket.peerPID.map(AgentPeer.of(relayPID:))))
        let connection = connect(connection: label, send: { socket.write($0) }, onFirstMessage: { [weak self] in
            Task { @MainActor in
                guard let self, self.connections[key] != nil else { return }
                self.clients.insert(key)
                self.changed()
            }
        })
        served[key] = connection
        // One consumer, in order: the chunks of a stream must reach the
        // framer in the order they were read.
        let (chunks, feed) = AsyncStream<Data>.makeStream()
        Task {
            for await chunk in chunks { await connection.receive(chunk) }
            await connection.close()
        }
        socket.startReading(onData: { feed.yield($0) }, onClose: { [weak self] in
            feed.finish()
            Task { @MainActor in
                self?.connections[key] = nil
                self?.served[key] = nil
                self?.clients.remove(key)
                self?.changed()
            }
        })
        changed()
    }

    /// A connection to the service over whatever carries the bytes — the
    /// socket, or a test's own pipe.
    /// What is behind a connection, for the log's hover and details: the
    /// client process behind the relay with its process id — for a Claude
    /// Code session, the number its own address carries.
    static func connectionAbout(_ peer: AgentPeer?) -> String? {
        guard let peer else { return nil }
        guard let pid = peer.clientPID else { return "PID \(peer.relayPID)" }
        return "\(peer.clientName ?? "?"), PID \(pid)"
    }

    func connect(connection: AgentConnectionTag? = nil, send: @escaping @Sendable (Data) -> Void,
                 onFirstMessage: @escaping @Sendable () -> Void = {}) -> AgentConnection {
        AgentConnection(server: server, connection: connection, send: send, observer: { [weak self] record in
            Task { @MainActor in self?.record(record) }
        }, onFirstMessage: onFirstMessage, onCallStarted: { [weak self] record in
            Task { @MainActor in self?.record(record) }
        })
    }

    /// A call into the log: a running one at the bottom, and a finished one
    /// in the place of its running record, so a request the tool is still
    /// working on is in the log from the moment it arrives and its row does
    /// not move when it ends. A running record that arrives after its call
    /// has finished — the two hop to this actor separately — is dropped.
    private func record(_ record: AgentCallRecord) {
        if let index = log.firstIndex(where: { $0.id == record.id }) {
            guard !record.isRunning else { return }
            log[index] = record
        } else {
            log.append(record)
        }
        if !record.isRunning {
            toolStats[record.tool, default: AgentToolStats()].add(record)
            // The tool's name and the client's kind, for the usage statistics'
            // summary; nothing the call read or answered.
            Analytics.shared.countAgentCall(tool: record.tool, client: .init(clientName: record.client))
        }
        if log.count > Self.logLimit { log.removeFirst(log.count - Self.logLimit) }
        noteActivity()
        changed()
    }

    /// Active from now, and until `activityHold` after the last running call
    /// has ended.
    private func noteActivity() {
        activityEnd?.cancel()
        activityEnd = nil
        isActive = true
        guard !log.contains(where: \.isRunning) else { return }
        activityEnd = Task { [weak self] in
            try? await Task.sleep(for: Self.activityHold)
            guard !Task.isCancelled, let self else { return }
            self.isActive = false
            self.changed()
        }
    }

    /// A record handed straight to the log, for tests that need a call in a
    /// state a real one passes through too quickly to catch.
    func recordForTesting(_ call: AgentCallRecord) { record(call) }

    func clearLog() {
        log.removeAll()
        changed()
    }

    func resetToolStats() {
        toolStats.removeAll()
        changed()
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    // MARK: - What the server says about itself

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Read by the model once, before it uses any tool.
    static let instructions = """
        ByteRipper is a hex editor for firmware dumps, open on the person's Mac. These tools read the files \
        open in it and show places in them to the person. `documents` lists what is open, `focus` what the \
        person is looking at — what they mean by "this" or "here". Addresses and sizes are hex strings \
        ("0x7F3000") both ways; ranges are half-open. A list comes in pages: pass `next` back as `after` \
        until it is null. `reveal` points at what you are talking about; `annotate` notes a place — what \
        bytes are, or what you found — drawn over them and kept with the file. `open_dump` reads a file by \
        path without showing it, `survey` asks one tool's question of a folder of dumps. `find_bytes` \
        searches the bytes; the `uefi_` tools read a firmware image's structure. To the person, name a file \
        or a node by its `link` or `label`, never by an id (d1, 0.2.5). `open_part` opens a stretch or a \
        node as a part of its own, in a panel over the same window — decompressed, or a Lenovo LENV block \
        decoded with `part: "decoded"`; asking again raises the open one (`reused: true`). A part is a \
        document to every tool, takes the focus, and has a tree with ids of its own: name the `document` a \
        node id was listed on. A node says how the file holds it (`encoded`, `compressed`) and names the \
        same node in an open part or in its parent (`counterpart`, `decoded_in`); `focus_note` says a call \
        went to the parent or a part of the focused document; `tool_panel` says whether a part has a panel, \
        which `open_panel` with the part's `document` opens. `diff`, `compare` and `reveal_diff` set two \
        documents side by side. Nothing here saves a file; `write`, `update_in_parent`, the `_fix_checksum` \
        and the microcode tools change an open file, one undo step each, and only if the person allows \
        edits. `uefi_select` and `uefi_selection` act on the open UEFI Structure panel. A tool refuses an \
        argument it does not take; to test a client, use `documents`, never `open_part`.
        """
}
