import CodeAnalysis
import Foundation
import PlatformKit

/// A module in work (`Design/SERVER_PLAN.md`, stage 2.4): one holder at a
/// time has the right to review it. The holder takes the module into work
/// before its first write, and keeps it — with no term — through any number
/// of publishes, until it gives it back or an administrator closes the lease.
/// Reading needs no lease.
///
/// The holder is who the call comes from: a server's HTTP client by its
/// token's name, the server's own MCP socket and the app's host by the
/// configuration's `holder`. The leases are kept in a file beside the store's
/// private part, so a restarted server knows who holds what.
///
/// A lease the administrator closes takes the holder's unpublished changes
/// with it: the working project goes to the Trash, and the next open unpacks
/// the last published revision's project from the store. The holder hears of
/// it at its next call on the module, a read included, and an HTTP client
/// waiting on `waitForLeaseEnd` at once.
extension GhidraHost {
    /// A module's holder and since when, and what the holder has done under
    /// the lease: the console's Activity page shows it.
    public struct WorkLease: Codable, Equatable, Sendable {
        public var holder: String
        public var since: String
        /// The holder's last call on the module — a read, a write, a publish —
        /// and when. A read is kept in memory only; a write or a publish is
        /// written down with the counts.
        public var lastCall: String?
        public var lastAt: String?
        /// Writes and publishes since the take.
        public var writes: Int?
        public var publishes: Int?
        /// The revision the holder's last publish made.
        public var revision: Int?

        public init(holder: String, since: String) {
            self.holder = holder
            self.since = since
        }

        enum CodingKeys: String, CodingKey {
            case holder, since, writes, publishes, revision
            case lastCall = "last_call"
            case lastAt = "last_at"
        }
    }

    /// A lease an administrator closed, kept until its holder takes the module
    /// again: what the holder is told.
    public struct LeaseEnd: Codable, Equatable, Sendable {
        public var holder: String
        public var since: String
        public var closedBy: String
        public var at: String
        /// Whether the holder has been told at a read; a write is refused
        /// with it until the holder takes the module again.
        public var told: Bool

        enum CodingKeys: String, CodingKey {
            case holder, since, at, told
            case closedBy = "closed_by"
        }
    }

    /// What the file holds, by module.
    struct LeaseBook: Codable, Equatable {
        var leases: [String: WorkLease] = [:]
        var closed: [String: LeaseEnd] = [:]
    }

    /// One module's row of the list an administrator reads: the lease and
    /// what its holder has done under it, or the close not yet taken back.
    public struct LeaseRow: Codable, Equatable, Sendable {
        public var module: String
        public var name: String?
        public var holder: String?
        public var since: String?
        public var lastCall: String?
        public var lastAt: String?
        public var writes: Int?
        public var publishes: Int?
        public var revision: Int?
        public var closed: LeaseEnd?

        enum CodingKeys: String, CodingKey {
            case module, name, holder, since, writes, publishes, revision, closed
            case lastCall = "last_call"
            case lastAt = "last_at"
        }
    }

    static func loadLeaseBook(_ file: URL?) -> LeaseBook {
        guard let file, let data = try? Data(contentsOf: file),
              let book = try? JSONDecoder().decode(LeaseBook.self, from: data) else { return LeaseBook() }
        return book
    }

    func saveLeaseBook() throws {
        guard let file = configuration.leasesFile else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(leaseBook).write(to: file, options: .atomic)
    }

    func holderName(_ holder: String?) -> String { holder ?? callerHolder }

    /// Who a call without a holder of its own is made by: the token a
    /// remote MCP request came on (`caller`), else this host's own holder —
    /// the server's local MCP socket, which does not say who is on it.
    var callerHolder: String { Self.caller ?? configuration.holder }

    /// The holder of the calls made inside `withValue`: the server's MCP over
    /// HTTP sets it to the name of the request's token, so a module taken
    /// through it is held by that name, as the app's HTTP calls are.
    @TaskLocal public static var caller: String?

    /// Who a publish made inside `withValue` is published by, as its revision
    /// says it (`Design/TOOL_CONTRACTS.md` P17): set by the server from the
    /// request's token, and by its own jobs. Nil on the local MCP socket.
    @TaskLocal public static var publisher: RevisionPublisher?

    /// The module's lease now, if any.
    public func workLease(_ module: SHA256Digest) -> WorkLease? { leaseBook.leases[module.hex] }

    /// The module taken into work by `holder`. The same holder again is the
    /// same lease; another holder's is a refusal naming it.
    @discardableResult
    public func take(_ module: SHA256Digest, holder: String? = nil) async throws -> WorkLease {
        let holder = holderName(holder)
        if let held = leaseBook.leases[module.hex] {
            if held.holder == holder { return held }
            throw heldByAnother(held, module)
        }
        try await untilMade(module)
        let project = self.project(module)
        if !project.exists { try await restoreProject(module) }
        guard project.exists else {
            throw GhidraHostError(.project, "no project for \(module.hex): open the module first", status: 404)
        }
        // Asked again: another may have taken it while this call waited. From
        // here to the lease nothing suspends.
        if let held = leaseBook.leases[module.hex] {
            if held.holder == holder { return held }
            throw heldByAnother(held, module)
        }
        var lease = WorkLease(holder: holder, since: Self.now())
        lease.lastCall = "take"
        lease.lastAt = lease.since
        leaseBook.leases[module.hex] = lease
        dropKept(module, holder: holder)
        if leaseBook.closed[module.hex]?.holder == holder { leaseBook.closed[module.hex] = nil }
        try saveLeaseBook()
        note(ActivityLog.Kind.leaseTake, module, holder: holder)
        return lease
    }

    /// A write, a publish or a give-back of `holder`: refused unless it holds
    /// the module, and while writes were lost that it has not been told of,
    /// unless `lossAllowed` (§2.2, W3).
    func requireLease(_ module: SHA256Digest, holder: String?, lossAllowed: Bool = false) throws {
        let holder = holderName(holder)
        if let held = leaseBook.leases[module.hex] {
            if held.holder == holder {
                if !lossAllowed { try refuseOnLoss(module) }
                return
            }
            throw heldByAnother(held, module)
        }
        if let closed = leaseBook.closed[module.hex], closed.holder == holder {
            if !closed.told {
                leaseBook.closed[module.hex]?.told = true
                try? saveLeaseBook()
            }
            throw closedRefusal(closed, module)
        }
        throw GhidraHostError(.refused, "the module is not in work: take it first (`ghidra_take`, "
            + "POST /ghidra/v1/modules/<module>/lease). Reading needs no lease.", status: 409)
    }

    /// A write a holder's call makes later: the lease it was allowed by still
    /// stands. The module may be nobody's by then, or somebody else's; taken
    /// again by the same holder, it may have changed since the call read it.
    func requireSameLease(_ module: SHA256Digest, _ allowed: WorkLease, lossAllowed: Bool = false) throws {
        try requireLease(module, holder: allowed.holder, lossAllowed: lossAllowed)
        if leaseBook.leases[module.hex]?.since == allowed.since { return }
        throw GhidraHostError(.refused, "the module was given back meanwhile, and nothing was written. "
                              + "Take it again to go on", status: 409)
    }

    /// A read of `holder`: refused once when an administrator closed its
    /// lease and it has not been told yet, so it hears of it at once.
    func tellClosed(_ module: SHA256Digest, holder: String?) throws {
        let holder = holderName(holder)
        guard let closed = leaseBook.closed[module.hex], closed.holder == holder, !closed.told else { return }
        leaseBook.closed[module.hex]?.told = true
        try? saveLeaseBook()
        throw closedRefusal(closed, module)
    }

    /// What the holder did under its lease, for the Activity page. A read is
    /// not written down: it would write the file at every call.
    func noteActivity(_ module: SHA256Digest, holder: String?, call: String, kind: ActivityKind,
                      revision: Int? = nil) {
        guard var lease = leaseBook.leases[module.hex], lease.holder == holderName(holder) else { return }
        lease.lastCall = call
        lease.lastAt = Self.now()
        switch kind {
        case .read: break
        case .write: lease.writes = (lease.writes ?? 0) + 1
        case .publish:
            lease.publishes = (lease.publishes ?? 0) + 1
            if let revision { lease.revision = revision }
        }
        leaseBook.leases[module.hex] = lease
        if kind != .read { try? saveLeaseBook() }
        // What it did changed what a kept answer was about.
        if kind == .write { dropKept(module, holder: lease.holder) }
    }

    enum ActivityKind { case read, write, publish }

    /// The lease given back by its holder: with the revision its last
    /// publish made, or why nothing was published (`discarded`, `forgotten`).
    func dropLease(_ module: SHA256Digest, name known: String? = nil, reason: String? = nil,
                   revision: Int? = nil) throws {
        guard let held = leaseBook.leases.removeValue(forKey: module.hex) else { return }
        let name = known ?? (try? project(module).state().module.name)
        try saveLeaseBook()
        wakeLeaseWaiters(module)
        note(ActivityLog.Kind.leaseRelease, module, name: name, holder: held.holder,
             revision: reason == nil ? revision ?? held.revision : nil, reason: reason)
    }

    /// An event of the module for the Activity page, with its name.
    func note(_ kind: String, _ module: SHA256Digest, name known: String? = nil, holder: String? = nil,
              by: String? = nil, revision: Int? = nil, reason: String? = nil,
              publisher: RevisionPublisher? = nil) {
        guard let events = configuration.events else { return }
        let name = known ?? (try? project(module).state().module.name)
        events.append(.init(kind: kind, module: module.hex, name: name, holder: holder, by: by,
                            revision: revision, reason: reason, publisher: publisher))
    }

    /// An administrator's close: the owner stopped, the working project to
    /// the Trash — the holder's unpublished changes with it — and the store's
    /// copy of the last published revision left for the next open.
    public func closeLease(_ module: SHA256Digest, by administrator: String) async throws -> LeaseEnd {
        guard let held = leaseBook.leases[module.hex] else {
            throw GhidraHostError(.refused, "the module is not in work: no lease to close", status: 404)
        }
        // A publish that has its journal is waited for, one before it ends.
        try await untilFollowed(module)
        guard leaseBook.leases[module.hex]?.holder == held.holder, leaseBook.leases[module.hex]?.since == held.since else {
            throw GhidraHostError(.refused, "the module was given back meanwhile: no lease to close", status: 404)
        }
        try refuseWhenPuttingAway(module)
        // Its name before the project goes to the Trash.
        let name = try? project(module).state().module.name
        let closed = LeaseEnd(holder: held.holder, since: held.since, closedBy: administrator, at: Self.now(), told: false)
        puttingAway[module] = .closed(closed)
        defer { puttingAway[module] = nil }
        try await discardWorkingProject(module)
        dropKept(module)
        guard leaseBook.leases[module.hex]?.holder == held.holder, leaseBook.leases[module.hex]?.since == held.since else {
            throw GhidraHostError(.refused, "the module was given back meanwhile: no lease to close", status: 404)
        }
        leaseBook.leases[module.hex] = nil
        leaseBook.closed[module.hex] = closed
        try saveLeaseBook()
        wakeLeaseWaiters(module)
        note(ActivityLog.Kind.leaseClose, module, name: name, holder: held.holder, by: administrator)
        return closed
    }

    /// The working project let go, its owner stopped first: to the Trash,
    /// recoverable. The store's copy stays, and the next open unpacks it.
    /// Once begun it is finished, whatever becomes of the call (M15).
    func discardWorkingProject(_ module: SHA256Digest) async throws {
        try await Self.toItsEnd { try await self.putAwayWorkingProject(module) }
    }

    private func putAwayWorkingProject(_ module: SHA256Digest) async throws {
        let project = self.project(module)
        try await endOwner(module)
        guard project.exists else { return }
        _ = try Platform.trash(project.folder)
    }

    /// A module with a project here and the document it was made from, named
    /// as it was called then.
    public struct ModuleSource: Sendable {
        public let module: String
        public let name: String
        public let document: String
        public let holder: String?
    }

    /// The modules made from a document, for the console, which asks every
    /// two seconds: only a module in work has its state read again, for its
    /// name.
    public func moduleSources() -> [ModuleSource] {
        let projects = GhidraProject.all(in: configuration.projectsRoot)
        let here = Set(projects.map(\.module.hex))
        sourceDocuments = sourceDocuments.filter { here.contains($0.key) }
        return projects.compactMap { project in
            let hex = project.module.hex
            if sourceDocuments[hex] == nil, let state = try? project.state() {
                sourceDocuments[hex] = .some(state.source?.document)
            }
            guard let document = sourceDocuments[hex] ?? nil else { return nil }
            let holder = leaseBook.leases[hex]?.holder
            let name = holder == nil ? nil : try? project.state().module.name
            return ModuleSource(module: hex, name: name ?? String(hex.prefix(8)), document: document, holder: holder)
        }
    }

    /// Every module in work and every lease closed and not yet taken again.
    public func leaseRows() -> [LeaseRow] {
        let modules = Set(leaseBook.leases.keys).union(leaseBook.closed.keys).sorted()
        return modules.map { hex in
            let name = SHA256Digest(hex: hex).flatMap { try? project($0).state().module.name }
            let held = leaseBook.leases[hex]
            return LeaseRow(module: hex, name: name, holder: held?.holder, since: held?.since,
                            lastCall: held?.lastCall, lastAt: held?.lastAt, writes: held?.writes,
                            publishes: held?.publishes, revision: held?.revision, closed: leaseBook.closed[hex])
        }
    }

    /// Answers when `holder`'s lease of the module ends — given back or
    /// closed — or after `seconds`: the lease's state then. An HTTP client
    /// keeps one of these open while it holds a module, and hears at once.
    public func waitForLeaseEnd(_ module: SHA256Digest, holder: String?, seconds: Int) async -> [String: String] {
        let holder = holderName(holder)
        func state() -> [String: String]? {
            if let held = leaseBook.leases[module.hex], held.holder == holder { return nil }
            if let closed = leaseBook.closed[module.hex], closed.holder == holder {
                return ["state": "closed", "closed_by": closed.closedBy, "at": closed.at]
            }
            return ["state": "not_held"]
        }
        if let now = state() { return now }
        let id = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            leaseWaiters[module, default: [:]][id] = continuation
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(1, seconds)) * 1_000_000_000)
                await self?.wakeLeaseWaiter(module, id)
            }
        }
        return state() ?? ["state": "held"]
    }

    func wakeLeaseWaiters(_ module: SHA256Digest) {
        let waiting = leaseWaiters.removeValue(forKey: module) ?? [:]
        for continuation in waiting.values { continuation.resume() }
    }

    func wakeLeaseWaiter(_ module: SHA256Digest, _ id: UUID) {
        leaseWaiters[module]?.removeValue(forKey: id)?.resume()
    }

    func heldByAnother(_ held: WorkLease, _ module: SHA256Digest) -> GhidraHostError {
        GhidraHostError(.refused, "the module is in work by \(held.holder) since \(held.since): only its holder "
            + "writes and publishes. Reading needs no lease; an administrator can close the lease."
            + lastRevision(module), status: 409)
    }

    /// The module's last revision with its time, as a refusal's last sentence;
    /// empty for a module that has none.
    private func lastRevision(_ module: SHA256Digest) -> String {
        guard let published = try? project(module).state().published, let rev = published.rev else { return "" }
        return " Its last revision is \(rev), of \(published.at)."
    }

    func closedRefusal(_ closed: LeaseEnd, _ module: SHA256Digest) -> GhidraHostError {
        GhidraHostError(.refused, "your lease of this module was closed by \(closed.closedBy) at \(closed.at): "
            + "its unpublished changes are gone, and the project is the last published revision again. "
            + "Take the module into work again to go on." + lastRevision(module), status: 409)
    }
}
