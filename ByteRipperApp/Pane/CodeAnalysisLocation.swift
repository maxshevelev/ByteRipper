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
    let tokenFile: URL
    /// The token there, with the server's address it is for.
    private var kept: KeptServerToken { KeptServerToken(file: tokenFile) }

    init(localRoot: URL = CodeAnalysisPaths.defaultRoot,
         mirrorsRoot: URL = CodeAnalysisPaths.mirrorsRoot,
         tokenFile: URL = CodeAnalysisLocation.defaultTokenFile) {
        self.localRoot = localRoot
        self.mirrorsRoot = mirrorsRoot
        self.tokenFile = tokenFile
    }

    /// Posted when `state` changes, for the Settings tab.
    static let didChange = Notification.Name("CodeAnalysisLocationDidChange")
    /// Posted when the server's feed said its catalogue may have changed —
    /// a link, a device, a module published — for the Analysis Server tab,
    /// which reads the catalogue again at once.
    static let catalogueMayHaveChanged = Notification.Name("CodeAnalysisLocationCatalogueMayHaveChanged")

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
        /// The mirror follows the server.
        case connected(store: String)
        /// The server answered and will not serve this Mac's token: it does
        /// not know it, or the token lacks a right. The reason names which
        /// (`Design/SERVER_HEADLESS_PLAN.md` decision 4).
        case refused(reason: String)
        /// The server is out of reach; the mirror is read as it is.
        case unreachable(reason: String)
    }

    private static let serverKey = "CodeAnalysisServer"
    private static let storeKey = "CodeAnalysisServerStore"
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

    private(set) var state: State = .local {
        didSet {
            guard state != oldValue else { return }
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    /// The server this Mac connects to and its token; nil without either,
    /// where the token was given for another server, and where it would travel
    /// in the clear (`TokenTransport`).
    var server: (url: URL, token: String)? {
        guard let url = Self.serverURL(serverAddress), TokenTransport.allows(url), kept.isFor(url), let token = try? readToken(), !token.isEmpty else { return nil }
        return (url, token)
    }

    /// The server, `http://host:port`, as the person typed it.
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
    private var listening: Task<Void, Never>?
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
        let lastStore = AppDefaults.store.string(forKey: Self.storeKey)
        // A token an earlier build kept has no address yet: it has been used
        // with this one.
        if let url = Self.serverURL(serverAddress) { try? kept.adopt(url) }
        let server = self.server
        timesApplied += 1
        restoreAccess(for: server)
        guard let server else {
            UEFIToolModule.codeAnalysisRoot = lastStore.flatMap { StoreMirror.copy(of: $0, in: mirrorsRoot) } ?? localRoot
            if hasToken, let url = Self.serverURL(serverAddress) {
                state = .refused(reason: TokenTransport.allows(url) ? Self.tokenIsForAnother : Self.tokenInTheClear)
            } else {
                state = .local
            }
            return
        }
        let remote = RemoteStore(base: server.url, token: server.token)
        let asked = timesApplied
        let mirror = StoreMirror(remote: remote, mirrorsRoot: mirrorsRoot) { [weak self] word in
            await self?.told(word, asked: asked, of: server)
        }
        self.remote = remote
        self.mirror = mirror
        state = .connecting
        // The mirror of the store this Mac last copied is read at once, so
        // the badges do not wait on the network — or on a server that is off.
        // It is registered first: a panel restored at launch reads it before
        // the connection, and must find a mirror, not a store of this Mac's.
        if let storeID = lastStore, let root = try? mirror.register(storeID: storeID) {
            UEFIToolModule.codeAnalysisRoot = root
        }
        following = Task { [weak self] in await self?.follow(mirror) }
        watchTheConnection(remote)
    }

    // MARK: - The connection

    private func watchTheConnection(_ remote: RemoteStore) {
        heartbeatWatch = HeartbeatWatch()
        hasNetwork = true
        listening = Task { [weak self] in await self?.listen(to: remote) }
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHeartbeat(at: Date()) }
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
        listening?.cancel()
        listening = nil
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        isServerDoubtful = false
    }

    /// Stays on the heartbeat, connecting again whenever it ends. A server from
    /// before the heartbeat answers 404 and is asked again only now and then: it
    /// may be updated. So is one that refuses the token; a busy one sooner.
    private func listen(to remote: RemoteStore) async {
        while !Task.isCancelled {
            do {
                try await remote.listenToHeartbeat { [weak self] in
                    await self?.heartbeatHeard()
                }
            } catch RemoteStore.Failure.refused(status: 404, _, _) {
                heartbeatWatch.serverHasNoHeartbeat()
                checkHeartbeat(at: Date())
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                continue
            } catch RemoteStore.Failure.refused(let status, _, _) {
                try? await Task.sleep(nanoseconds: (status == 429 || status == 503 ? 5 : 60) * 1_000_000_000)
                continue
            } catch {}
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    private func heartbeatHeard() {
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

    /// Connects to `server` with `token`, or with the one already kept for it.
    func connect(server: String, token: String?) throws {
        guard let url = Self.serverURL(server) else {
            throw RemoteStore.Failure.unexpected(L("The server's address is not of the form http://host:port."))
        }
        guard TokenTransport.allows(url) else { throw RemoteStore.Failure.unexpected(Self.tokenInTheClear) }
        if let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do { try kept.write(token, for: url) } catch {
                // The earlier token may be gone by now.
                apply()
                throw error
            }
        }
        guard hasToken else { throw RemoteStore.Failure.unexpected(L("Enter the server's token.")) }
        guard kept.isFor(url) else { throw RemoteStore.Failure.unexpected(Self.tokenIsForAnother) }
        AppDefaults.store.set(server.trimmingCharacters(in: .whitespaces), forKey: Self.serverKey)
        apply()
    }

    /// Connect, then follow the feed; on a failure wait, longer each time up
    /// to a minute, and connect again.
    private func follow(_ mirror: StoreMirror) async {
        var pause: UInt64 = 2
        while !Task.isCancelled {
            do {
                let store = try await mirror.connect()
                guard !Task.isCancelled else { return }
                let storeID = store.root.lastPathComponent
                AppDefaults.store.set(storeID, forKey: Self.storeKey)
                UEFIToolModule.codeAnalysisRoot = store.root
                heartbeatWatch.connected(at: Date())
                state = .connected(store: storeID)
                try? await mirror.collectGarbage()
                pause = 2
                while !Task.isCancelled {
                    try await mirror.follow(wait: 25)
                    if await mirror.catalogueMayHaveChanged {
                        NotificationCenter.default.post(name: Self.catalogueMayHaveChanged, object: self)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                state = Self.state(for: error)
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

    /// What the tab says about a failed connection: a token the server
    /// refuses is not a server out of reach, and a 403 names the right the
    /// token lacks (`Design/SERVER_HEADLESS_PLAN.md` decision 4).
    nonisolated static func state(for error: Error) -> State {
        if case .refused(let status, _, _)? = error as? RemoteStore.Failure, [401, 403].contains(status) || (300..<400).contains(status) {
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

    /// Whether the token this Mac keeps is for the server of this address;
    /// for text that is no address yet, whether there is a token.
    func hasToken(for address: String) -> Bool {
        hasToken && (Self.serverURL(address).map(kept.isFor) ?? true)
    }

    /// Whether this Mac keeps a token.
    var hasToken: Bool { (try? readToken())?.isEmpty == false }

    /// Deletes the token and leaves the server: what was read from it stays,
    /// and so does its address.
    func removeToken() throws {
        // Also when a file stays: the app keeps no token its folder has lost.
        defer { apply() }
        try kept.remove()
    }

    func readToken() throws -> String? { try kept.read() }
}
