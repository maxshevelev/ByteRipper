import AgentDocuments
import CodeAnalysis
import Foundation
import Localization
import Network
import UEFIToolUI

/// Where the app reads its code analyses: a `byteripper-server`, through a
/// mirror on this Mac (`Design/SERVER_PLAN.md` §5). There is no mode to choose:
/// with the server's address and a token the app is connected; without a token
/// it shows the copy this Mac has. Both are the Code analysis tab's.
///
/// Everything that reads the store reads `UEFIToolModule.codeAnalysisRoot`;
/// this points it at the mirror — or, on a Mac that never had one, at the
/// local store an earlier build kept — and keeps the
/// mirror current by following the server's change feed. The mirror is
/// readable while the server is out of reach — what it fetched stays — so a
/// lost connection costs the new analyses, never the ones already seen.
@MainActor
final class CodeAnalysisLocation {
    static let shared = CodeAnalysisLocation()

    /// The store on this Mac, the folder of the mirrors and the token file:
    /// the app's own, or a test's.
    let localRoot: URL
    let mirrorsRoot: URL
    /// The token of the person's own server.
    let tokenFile: URL
    /// The token of the ByteRipper server, beside the other: each choice keeps
    /// its own, so going from one to the other and back asks for none again.
    var byteRipperTokenFile: URL {
        tokenFile.deletingLastPathComponent().appendingPathComponent(tokenFile.lastPathComponent + "-byteripper", isDirectory: false)
    }

    /// The server ByteRipper comes with; nil in a build that has none, and only
    /// an address of the person's own is offered then. The address is shown
    /// nowhere: the server goes by its name (`serverName`).
    let byteRipperServer: URL?

    /// The public entrance (`Design/SERVER_ACCOUNTS.md` §9). A token is bound to the address it was
    /// entered for, so another address here asks everybody for a token anew.
    nonisolated static let builtInServer = URL(string: "https://bserver.taila1bfc9.ts.net")

    /// Which server this Mac reads.
    enum Choice: String { case byteRipper = "byteripper", own }

    /// The person's choice. Before one is made, an address in the settings, one
    /// an earlier build kept above all, stays the server; without one it is the
    /// ByteRipper server.
    var choice: Choice {
        guard byteRipperServer != nil else { return .own }
        return AppDefaults.store.string(forKey: Self.choiceKey).flatMap(Choice.init) ?? (serverAddress.isEmpty ? .byteRipper : .own)
    }

    /// The token there, with the server's address it is for.
    private func kept(_ choice: Choice) -> KeptServerToken {
        KeptServerToken(file: choice == .byteRipper ? byteRipperTokenFile : tokenFile)
    }
    private var kept: KeptServerToken { kept(choice) }
    private var chosenURL: URL? { choice == .byteRipper ? byteRipperServer : Self.serverURL(serverAddress) }

    /// What the app calls the server: a person's own by its address.
    var serverName: String { choice == .byteRipper ? L("ByteRipper server") : serverAddress }

    init(localRoot: URL = CodeAnalysisPaths.defaultRoot,
         mirrorsRoot: URL = CodeAnalysisPaths.mirrorsRoot,
         tokenFile: URL = CodeAnalysisLocation.defaultTokenFile,
         byteRipperServer: URL? = CodeAnalysisLocation.builtInServer) {
        self.localRoot = localRoot
        self.mirrorsRoot = mirrorsRoot
        self.tokenFile = tokenFile
        self.byteRipperServer = byteRipperServer
    }

    /// Posted when `state` changes, for the Settings tab.
    static let didChange = Notification.Name("CodeAnalysisLocationDidChange")
    /// Posted when the server's feed said its catalogue may have changed —
    /// a link, a device, a module published — for the Analysis Server tab,
    /// which reads the catalogue again at once.
    static let catalogueMayHaveChanged = Notification.Name("CodeAnalysisLocationCatalogueMayHaveChanged")
    /// The feed told of the descriptions' translations, or all was copied
    /// again. Their folder is not among those `CodeStoreWatcher` follows.
    static let translationsMayHaveChanged = Notification.Name("CodeAnalysisLocationTranslationsMayHaveChanged")

    /// Posted when `agentAccess` changes: the tools an agent is given follow it.
    static let agentAccessDidChange = Notification.Name("CodeAnalysisLocationAgentAccessDidChange")

    /// Which of the tools of the code an agent is given through the app, by the
    /// account on the server (`Design/SERVER_ACCOUNTS.md` §8).
    private(set) var agentAccess: AgentAccess = .local {
        didSet {
            guard agentAccess != oldValue else { return }
            NotificationCenter.default.post(name: Self.agentAccessDidChange, object: self)
        }
    }

    enum State: Equatable {
        /// No token: the copy on this Mac, and no server asked.
        case local
        /// Reaching the server; the mirror it last copied, if any, is read.
        case connecting
        /// The server has taken the token, and the mirror follows it; while
        /// `isCopyingList`, the mirror is still being brought up to it.
        case connected(store: String)
        /// The server answered and will not serve this Mac's token: it does
        /// not know it, or the token lacks a right. The reason names which
        /// (`Design/SERVER_HEADLESS_PLAN.md` decision 4).
        case refused(reason: String)
        /// The server is out of reach; the mirror is read as it is.
        case unreachable(reason: String)
    }

    private static let serverKey = "CodeAnalysisServer"
    private static let choiceKey = "CodeAnalysisServerChoice"
    /// The store last read, of each choice: another server's copy is not shown
    /// as this one's.
    private var storeKey: String { choice == .byteRipper ? "CodeAnalysisByteRipperStore" : "CodeAnalysisServerStore" }
    /// The server's last word on `agentAccess`, for when it is away: whose it
    /// is, and the word, absent where the server is one that does not say.
    private static let accessKey = "CodeAnalysisAgentTools"

    /// Whose the kept word is: the server and the token, as a hash alone.
    private static func accessOwner(_ server: (url: URL, token: String)) -> String {
        SHA256Digest(data: Data("\(server.url.absoluteString)\n\(server.token)".utf8)).hex
    }

    /// Counts `apply`: which server and token an answer belongs to.
    private var timesApplied = 0

    /// The access before the server has answered: its last word to this token,
    /// or none, and another server's or token's word goes.
    private func restoreAccess(for server: (url: URL, token: String)?) {
        let kept = AppDefaults.store.dictionary(forKey: Self.accessKey) as? [String: String]
        guard let server, let kept, kept["owner"] == Self.accessOwner(server) else {
            AppDefaults.store.removeObject(forKey: Self.accessKey)
            agentAccess = server == nil ? .local : .unknown
            return
        }
        agentAccess = AgentAccess(word: kept["word"])
    }

    /// The server's word, from the mirror that follows it.
    private func told(_ word: String?, asked: Int, of server: (url: URL, token: String)) {
        // An answer to the server or the token before this one says nothing.
        guard asked == timesApplied else { return }
        var kept = ["owner": Self.accessOwner(server)]
        kept["word"] = word
        AppDefaults.store.set(kept, forKey: Self.accessKey)
        agentAccess = AgentAccess(word: word)
    }

    /// Whether the server gives out modules' own bytes, by its word in `hello`
    /// (`Design/SERVER_ACCOUNTS.md` §9): where it does not, a module's code opens
    /// only from a dump that holds it, and nothing offers to open it without
    /// one. True until a server says otherwise.
    private(set) var givesModules = true {
        didSet {
            guard givesModules != oldValue else { return }
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    private func told(givesModules word: Bool?, asked: Int) {
        guard asked == timesApplied else { return }
        givesModules = word ?? true
    }

    private(set) var state: State = .local {
        didSet {
            guard state != oldValue else { return }
            if case .connected = state {} else { isCopyingList = false }
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    /// The server is connected, and its list of analyses is being copied: what
    /// is read from the mirror may be older than what the server has, or not
    /// there yet. Its end is told of by `didChange`.
    private(set) var isCopyingList = false {
        didSet {
            guard isCopyingList != oldValue else { return }
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    /// Returns when no list is being copied, or the task is cancelled.
    func listCopied() async {
        while isCopyingList, !Task.isCancelled { try? await Task.sleep(nanoseconds: 50_000_000) }
    }

    /// This build, for the mirror's tags: another build of the same version is
    /// another writer. A debug build's code is in a library beside the executable.
    static let buildMark: String = {
        let executable = Bundle.main.executableURL?.path ?? ""
        let files = [executable, executable + ".debug.dylib"].map { path -> String in
            let file = try? FileManager.default.attributesOfItem(atPath: path)
            return "\(file?[.size] ?? 0) \((file?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0)"
        }
        return files.joined(separator: " ")
    }()

    /// The server this Mac connects to and its token; nil without either,
    /// where the token was given for another server, and where it would travel
    /// in the clear (`TokenTransport`).
    var server: (url: URL, token: String)? {
        guard let url = chosenURL, TokenTransport.allows(url), kept.isFor(url), let token = try? readToken(), !token.isEmpty else { return nil }
        return (url, token)
    }

    /// The person's own server, `http://host:port`, as they typed it.
    var serverAddress: String {
        AppDefaults.store.string(forKey: Self.serverKey) ?? ""
    }

    /// The token is a file, the one `byteripper-cas` and the skill's scripts
    /// read on this Mac too, not a keychain item: one token per Mac for every
    /// client, and a keychain item would ask again after every update of an
    /// app signed ad hoc.
    nonisolated static var defaultTokenFile: URL {
        CodeAnalysisPaths.defaultRoot.deletingLastPathComponent()
            .appendingPathComponent("Server/token", isDirectory: false)
    }

    /// The client of the server, while the analyses are kept there: what a
    /// write — a project's bundle, a project's reference — goes to.
    private(set) var remote: RemoteStore?
    private(set) var mirror: StoreMirror?
    private var following: Task<Void, Never>?

    /// The server is connected, and a heartbeat is late or never comes: nothing
    /// is known to have failed.
    private(set) var isServerDoubtful = false {
        didSet {
            guard isServerDoubtful != oldValue else { return }
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }
    private var heartbeatWatch = HeartbeatWatch()
    /// Which heartbeat streams are open, and the task on each, by its number.
    private var heartbeats = HeartbeatStreams()
    private var listening: [Int: Task<Void, Never>] = [:]
    private var heartbeatTimer: Timer?
    private var pathMonitor: NWPathMonitor?
    private var hasNetwork = true

    /// The server refuses to send a heartbeat, being older than it.
    var serverHasNoHeartbeat: Bool { heartbeatWatch.serverHasNone }

    /// Connects, or reads the copy; at launch, and after the tab changes the
    /// address or the token.
    func apply() {
        following?.cancel()
        following = nil
        stopWatchingTheConnection()
        remote = nil
        mirror = nil
        let lastStore = AppDefaults.store.string(forKey: storeKey)
        // A token an earlier build kept has no address yet: it has been used
        // with this one. The ByteRipper server's always has one, and without it
        // is entered anew.
        if choice == .own, let url = chosenURL { try? kept.adopt(url) }
        let server = self.server
        timesApplied += 1
        // After the state of this server is set: its change is told of, and
        // under the last one's it would pass for a connection.
        defer { givesModules = true }
        restoreAccess(for: server)
        guard let server else {
            UEFIToolModule.codeAnalysisRoot = lastStore.flatMap { StoreMirror.copy(of: $0, in: mirrorsRoot) } ?? localRoot
            if hasToken, let url = chosenURL {
                state = .refused(reason: TokenTransport.allows(url) ? Self.tokenIsForAnother : Self.tokenInTheClear)
            } else {
                state = .local
            }
            return
        }
        let remote = RemoteStore(base: server.url, token: server.token, name: serverName)
        let asked = timesApplied
        let mirror = StoreMirror(remote: remote, mirrorsRoot: mirrorsRoot, writer: Self.buildMark, agentTools: { [weak self] word in
            await self?.told(word, asked: asked, of: server)
        }, givesModules: { [weak self] word in
            await self?.told(givesModules: word, asked: asked)
        })
        self.remote = remote
        self.mirror = mirror
        state = .connecting
        // The mirror of the store this Mac last copied is read at once, so
        // the badges do not wait on the network — or on a server that is off.
        // It is registered first: a panel restored at launch reads it before
        // the connection, and must find a mirror, not a store of this Mac's.
        // With none copied yet, this Mac's own store is read, not the copy of
        // the server used before: that one would go on asking that server.
        UEFIToolModule.codeAnalysisRoot = lastStore.flatMap { try? mirror.register(storeID: $0) } ?? localRoot
        following = Task { [weak self] in await self?.follow(mirror) }
        watchTheConnection(remote)
    }

    // MARK: - The connection

    private func watchTheConnection(_ remote: RemoteStore) {
        heartbeatWatch = HeartbeatWatch()
        hasNetwork = true
        openHeartbeat(to: remote)
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tendHeartbeats(to: remote)
                self?.checkHeartbeat(at: Date())
            }
        }
        // The Mac's own side: known at once, where a heartbeat takes seconds.
        // A tunnel keeps its path satisfied when what is behind it goes, so
        // this does not replace the heartbeat.
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(satisfied: satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "CodeAnalysisLocation.path"))
        pathMonitor = monitor
    }

    private func stopWatchingTheConnection() {
        listening.values.forEach { $0.cancel() }
        listening = [:]
        // Numbers go on: a beat still on its way is no later stream's.
        heartbeats.closeAll()
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        isServerDoubtful = false
    }

    /// Listens on a stream of heartbeats, and on another in its place whenever
    /// none is left. A server from before the heartbeat answers 404 and is
    /// asked again only now and then: it may be updated. So is one that refuses
    /// the token; a busy one, or a relay that got no answer, sooner.
    private func openHeartbeat(to remote: RemoteStore) {
        listen(on: heartbeats.open(at: Date()), to: remote)
    }

    private func listen(on stream: Int, to remote: RemoteStore) {
        listening[stream] = Task { [weak self] in
            var pause: UInt64 = 2
            do {
                try await remote.listenToHeartbeat { await self?.heartbeatHeard(on: stream) }
            } catch let failure as RemoteStore.Failure {
                if case .refused(let status, _, _) = failure {
                    pause = failure.isPassing ? 5 : 60
                    if status == 404, !Task.isCancelled { self?.serverSendsNoHeartbeat() }
                }
            } catch {}
            guard !Task.isCancelled, let self else { return }
            guard self.heartbeats.ended(stream, at: Date()) else {
                self.listening[stream] = nil
                return
            }
            try? await Task.sleep(nanoseconds: pause * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self.listening[stream] = nil
            self.openHeartbeat(to: remote)
        }
    }

    private func cancelHeartbeat(_ stream: Int?) {
        guard let stream else { return }
        listening.removeValue(forKey: stream)?.cancel()
    }

    /// Each second: a second stream beside one gone quiet, or one in vain let go.
    private func tendHeartbeats(to remote: RemoteStore) {
        let step = heartbeats.tick(at: Date())
        cancelHeartbeat(step.cancel)
        if let stream = step.open { listen(on: stream, to: remote) }
    }

    private func serverSendsNoHeartbeat() {
        heartbeatWatch.serverHasNoHeartbeat()
        checkHeartbeat(at: Date())
    }

    private func heartbeatHeard(on stream: Int) {
        // One of a connection given up is no word of this one.
        guard listening[stream] != nil else { return }
        let beat = heartbeats.beat(on: stream, at: Date())
        cancelHeartbeat(beat.cancel)
        guard beat.counts else { return }
        heartbeatWatch.beat(at: Date())
        isServerDoubtful = false
    }

    /// What the time since the last beat says about a server taken to be
    /// connected. Each second, and a test's own `now`.
    func checkHeartbeat(at now: Date) {
        guard case .connected = state else { return }
        switch heartbeatWatch.verdict(at: now) {
        case .alive: isServerDoubtful = false
        case .doubtful: isServerDoubtful = true
        case .lost: connectionLost(reason: L("The server's heartbeat has stopped."))
        }
    }

    /// The Mac gained or lost its network. Regained, the feed connects now
    /// rather than at the end of its pause.
    func networkChanged(satisfied: Bool) {
        guard satisfied != hasNetwork else { return }
        hasNetwork = satisfied
        if !satisfied {
            connectionLost(reason: L("This Mac has no network connection."))
        } else if let mirror {
            following?.cancel()
            following = Task { [weak self] in await self?.follow(mirror) }
        }
    }

    /// The feed's long poll would go on waiting on the dead connection, so it
    /// starts over; connecting again is what says the server is back.
    private func connectionLost(reason: String) {
        guard let mirror else { return }
        following?.cancel()
        isServerDoubtful = false
        state = .unreachable(reason: reason)
        following = Task { [weak self] in await self?.follow(mirror) }
    }

    /// Reads the other server, with the token kept for it. With none, only what
    /// this Mac has copied from it is shown, and it is not asked.
    func choose(_ choice: Choice) {
        guard byteRipperServer != nil, choice != self.choice else { return }
        AppDefaults.store.set(choice.rawValue, forKey: Self.choiceKey)
        apply()
    }

    /// Connects to the ByteRipper server with `token`, or with the one kept.
    func connectToByteRipper(token: String?) throws {
        guard let url = byteRipperServer else { return }
        try connect(.byteRipper, to: url, token: token)
    }

    /// Connects to the person's own `server` with `token`, or with the one
    /// already kept for it.
    func connect(server: String, token: String?) throws {
        guard let url = Self.serverURL(server) else {
            throw RemoteStore.Failure.unexpected(L("The server's address is not of the form http://host:port."))
        }
        try connect(.own, to: url, token: token) {
            AppDefaults.store.set(server.trimmingCharacters(in: .whitespaces), forKey: Self.serverKey)
        }
    }

    private func connect(_ choice: Choice, to url: URL, token: String?, remember: () -> Void = {}) throws {
        guard TokenTransport.allows(url) else { throw RemoteStore.Failure.unexpected(Self.tokenInTheClear) }
        if let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do { try kept(choice).write(token, for: url) } catch {
                // The earlier token may be gone by now.
                apply()
                throw error
            }
        }
        guard hasToken(choice) else { throw RemoteStore.Failure.unexpected(L("Enter the server's token.")) }
        guard kept(choice).isFor(url) else { throw RemoteStore.Failure.unexpected(Self.tokenIsForAnother) }
        remember()
        if byteRipperServer != nil { AppDefaults.store.set(choice.rawValue, forKey: Self.choiceKey) }
        apply()
    }

    /// Connect, then follow the feed; on a failure wait, longer each time up
    /// to a minute, and connect again.
    private func follow(_ mirror: StoreMirror) async {
        var pause: UInt64 = 2
        while !Task.isCancelled {
            do {
                let store = try await mirror.connect { [weak self] storeID in await self?.answered(storeID) }
                guard !Task.isCancelled else { return }
                let storeID = store.root.lastPathComponent
                AppDefaults.store.set(storeID, forKey: storeKey)
                UEFIToolModule.codeAnalysisRoot = store.root
                isCopyingList = false
                NotificationCenter.default.post(name: Self.translationsMayHaveChanged, object: self)
                try? await mirror.collectGarbage()
                pause = 2
                var failed = 0
                while !Task.isCancelled {
                    do {
                        try await mirror.follow(wait: 25)
                        failed = 0
                    } catch let failure as RemoteStore.Failure where failure.isPassing && failed < 3 {
                        // One poll cut short is no server lost while its
                        // heartbeat is heard: the same question again.
                        guard heartbeats.isHeard(at: Date()), await mirror.servedStoreID == storeID else { throw failure }
                        failed += 1
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        continue
                    }
                    if await mirror.translationsMayHaveChanged {
                        NotificationCenter.default.post(name: Self.translationsMayHaveChanged, object: self)
                    }
                    if await mirror.catalogueMayHaveChanged {
                        NotificationCenter.default.post(name: Self.catalogueMayHaveChanged, object: self)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                state = Self.state(for: error, of: choice)
                // Not away: the token is revoked, or its account disabled. A
                // 403 is a right the token lacks, and says nothing of the level.
                if case .refused(status: 401, _, _)? = error as? RemoteStore.Failure {
                    AppDefaults.store.removeObject(forKey: Self.accessKey)
                    agentAccess = .told(.none)
                }
                try? await Task.sleep(nanoseconds: pause * 1_000_000_000)
                pause = min(pause * 2, 60)
            }
        }
    }

    /// The server has taken the token: connected, from here on, whatever the
    /// copying of its list still takes. Called by the task that connects.
    private func answered(_ storeID: String) {
        guard !Task.isCancelled else { return }
        heartbeatWatch.connected(at: Date())
        heartbeats.connected()
        isCopyingList = true
        state = .connected(store: storeID)
    }

    /// What the tab says about a failed connection: a token the server
    /// refuses is not a server out of reach, and a 403 names the right the
    /// token lacks (`Design/SERVER_HEADLESS_PLAN.md` decision 4).
    nonisolated static func state(for error: Error, of choice: Choice = .own) -> State {
        if case .refused(let status, _, _)? = error as? RemoteStore.Failure, [401, 403].contains(status) || (300..<400).contains(status) {
            // The person can enter the right address only for a server of their own.
            if choice == .byteRipper, (300..<400).contains(status) {
                return .refused(reason: L("The server redirects to another address, and the token is not sent there."))
            }
            return .refused(reason: describe(error))
        }
        return .unreachable(reason: describe(error))
    }

    /// What the dump bar says about a revision that was asked for and did not
    /// come. Nil for a connection that failed: the cloud shows that, and no
    /// answer came to report.
    nonisolated static func revisionProblem(_ revision: Int, _ error: Error, onServer: Bool) -> String? {
        let name = String(revision)
        switch (error, onServer) {
        case (RemoteStore.Failure.unreachable, _):
            return nil
        case (RemoteStore.Failure.refused(status: 404, _, _), _), (CodeAnalysisError.objectMissing, true):
            return L("The server does not hold the code of revision r%1$@.", name)
        case (RemoteStore.Failure.refused(_, let message, _), _):
            return L("The server refused the code of revision r%1$@: %2$@", name, message)
        case (CodeAnalysisError.objectMissing, false):
            return L("The analysis store on this Mac does not hold the code of revision r%1$@.", name)
        case (_, true):
            return L("The code of revision r%1$@ on the server is damaged.", name)
        case (_, false):
            return L("The code of revision r%1$@ in the analysis store on this Mac is damaged.", name)
        }
    }

    /// The same about an analysis chosen in the panel's header.
    nonisolated static func analysisProblem(_ error: Error, onServer: Bool) -> String? {
        switch (error, onServer) {
        case (RemoteStore.Failure.unreachable, _):
            return nil
        case (RemoteStore.Failure.refused(status: 404, _, _), _), (CodeAnalysisError.objectMissing, true):
            return L("The server does not hold the code of this analysis.")
        case (RemoteStore.Failure.refused(_, let message, _), _):
            return L("The server refused the code of this analysis: %1$@", message)
        case (CodeAnalysisError.objectMissing, false):
            return L("The analysis store on this Mac does not hold the code of this analysis.")
        case (_, true):
            return L("The code of this analysis on the server is damaged.")
        case (_, false):
            return L("The code of this analysis in the analysis store on this Mac is damaged.")
        }
    }

    /// Why the server did not serve this Mac, in the words of the tab.
    nonisolated static func describe(_ error: Error) -> String {
        switch error as? RemoteStore.Failure {
        case .refused(status: 401, _, _):
            return L("The server does not accept the token.")
        case .refused(status: 403, _, let rights) where rights.count == 1:
            return L("The token lacks the %1$@ right.", rights[0])
        case .refused(status: 403, _, let rights) where rights.count > 1:
            return L("The token lacks the rights %1$@.", rights.joined(separator: ", "))
        case .refused(status: 300..<400, _, _):
            return L("The server redirects to another address, and the token is not sent there. Enter the server's own address.")
        case .refused(_, let message, _):
            return message
        case .unreachable(let reason):
            // The system's own words say which: the name did not resolve,
            // nothing listens there, the connection timed out, or the app's
            // transport security refused plain HTTP to that host.
            return L("The server does not answer: %1$@", reason)
        case .unexpected:
            return L("The server is not an analysis server of this version.")
        case nil:
            return error.localizedDescription
        }
    }

    // MARK: - The address and the token

    nonisolated static func serverURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    private static var tokenInTheClear: String {
        L("Over http:// the token is sent only to a local network's address, to a Tailscale address (100.x.y.z) or to a short name such as bserver, not to a name with a dot. Enter the address with https://, the short name or the IP address, and the token again.")
    }

    private static var tokenIsForAnother: String {
        L("The token on this Mac was given for another address. Enter the token for this server.")
    }

    /// Whether the token this Mac keeps is for the person's own server of this
    /// address; for text that is no address yet, whether there is a token.
    func hasToken(for address: String) -> Bool {
        hasToken(.own) && (Self.serverURL(address).map(kept(.own).isFor) ?? true)
    }

    /// Whether this Mac keeps a token for the ByteRipper server.
    var hasByteRipperToken: Bool { hasToken(.byteRipper) && byteRipperServer.map(kept(.byteRipper).isFor) == true }

    private func hasToken(_ choice: Choice) -> Bool { (try? kept(choice).read())?.isEmpty == false }

    /// Whether this Mac keeps a token for the server chosen.
    var hasToken: Bool { hasToken(choice) }

    /// Deletes the token and leaves the server: what was read from it stays,
    /// and so does its address.
    func removeToken() throws {
        // Also when a file stays: the app keeps no token its folder has lost.
        defer { apply() }
        try kept.remove()
    }

    func readToken() throws -> String? { try kept.read() }
}
