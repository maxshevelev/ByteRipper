import AgentKit
import CodeAnalysis
import Foundation
import PlatformKit

/// A module's kept project let go (`Design/TOOL_CONTRACTS.md` §2.1): more is
/// lost than the unpublished changes, so a published module's is an
/// administrator's alone.
extension GhidraHost {
    /// Who asks for a project to be let go. `administers` is the caller's own
    /// right, never its account's role, and has no default: a caller that does
    /// not say does not compile.
    public struct ForgetCaller: Sendable {
        /// Who holds the module's lease when it is this caller's; nil for the
        /// host's own holder.
        public let holder: String?
        /// The login and the token, for the server's log.
        public let name: String
        public let administers: Bool

        public init(holder: String?, name: String, administers: Bool) {
            self.holder = holder
            self.name = name
            self.administers = administers
        }
    }

    /// Whether the token of the calls made inside `withValue` has the right
    /// `admin`. The local MCP socket names nobody, so there it stays false.
    @TaskLocal public static var callerAdministers = false

    /// What `forget` moved to the Trash: the working folder, and the store's
    /// copy of the project, where there was one.
    public struct Forgotten: Sendable {
        public var folder: URL?
        public var storeCopy: URL?
        /// The changes no revision holds that went with it; nil when not known.
        public var unpublished: Int?

        /// The answer of the tool, the route and the console: no path of the server.
        public var answer: JSONValue {
            .object(["trashed": .bool(folder != nil), "store_copy_trashed": .bool(storeCopy != nil),
                     "unpublished_changes": unpublished.map { JSONValue.int(Int64($0)) } ?? JSONValue.null])
        }
    }

    /// The module's kept project let go: its owner stopped, then its folder and
    /// the store's copy moved to the Trash. The revisions, their artifacts and
    /// the shared types stay, and the next open analyses the module afresh.
    @discardableResult
    public func forget(_ module: SHA256Digest, by caller: ForgetCaller) async throws -> Forgotten {
        try await untilMade(module)
        let project = self.project(module)
        if !project.exists, try await storeCopy(of: module) == nil {
            throw GhidraHostError(.project, "no project for \(module.hex): nothing to forget", status: 404)
        }
        try await refuseForget(module, by: caller)
        try refuseWhilePublishing(module)
        try refuseWhenPuttingAway(module)
        puttingAway[module] = .discarded
        defer { puttingAway[module] = nil }
        // Once begun it is finished, whatever becomes of the call (M15).
        return try await Self.toItsEnd { try await self.endAndForget(project, by: caller) }
    }

    private func endAndForget(_ project: GhidraProject, by caller: ForgetCaller) async throws -> Forgotten {
        try await endOwner(project.module)
        // In the module's turn: an earlier publish that is being finished may
        // still write the store's copy.
        return try await takingTurn(project.module) { try await forgetProject(project, by: caller) }
    }

    private func forgetProject(_ project: GhidraProject, by caller: ForgetCaller) async throws -> Forgotten {
        let module = project.module
        let stored = try await storedPublishes(of: module)
        let unpublished = await unpublishedWrites(module, patience: 1)
        let copy = try await storeCopy(of: module)
        await whileForgetReads?()
        // Asked again, last: a revision may have been stored, or a lease
        // taken, since. Its question about the lease is its own last step, and
        // from there to the move nothing may suspend: `take` asks neither the
        // turn nor `puttingAway`, and a holder who came in between would lose
        // its lease and its project.
        do { try await refuseForget(module, by: caller) } catch let refusal as GhidraHostError {
            guard let unsaved = try unsettledWrites(module) else { throw refusal }
            throw refusal.adding(["writes_lost: the module's Ghidra did not end by itself, and of its last writes "
                                  + "(\(unsaved) in all) some may not be saved. The next `ghidra_take` names them"])
        }
        let name = try? project.state().module.name
        let changes = unpublished.map { "\($0) unpublished changes" } ?? "an unknown number of unpublished changes"
        var gone = Forgotten(folder: nil, storeCopy: nil, unpublished: unpublished)
        // Written down with the first move: a later step that fails does not
        // leave a project gone and nobody named.
        func tell(_ what: String, at place: URL) {
            configuration.log("\(what) of \(name ?? "a module") \(module.hex) let go by \(caller.name), with \(changes): now at \(place.path)")
        }
        if project.exists {
            let place = try Platform.trash(project.folder) ?? project.folder
            gone.folder = place
            tell("project", at: place)
            note(ActivityLog.Kind.projectForget, module, name: name, by: caller.name, reason: changes)
        }
        dropKept(module)
        leases[module] = nil
        try dropLease(module, name: name, reason: "forgotten")
        // The store's copy goes with it, or the next open would bring the same
        // program back: to the Trash too, as recoverable as the folder.
        if let copy {
            let place = try Platform.trash(copy) ?? copy
            gone.storeCopy = place
            tell("the store's copy of the project", at: place)
            if gone.folder == nil { note(ActivityLog.Kind.projectForget, module, name: name, by: caller.name, reason: changes) }
        }
        // Last: a module made anew must not be packed as the project of a
        // revision this one published.
        try await dropPublishes(stored, of: module)
        return gone
    }

    /// The right first, then who holds the module: someone without the right
    /// learns nothing of its holder.
    private func refuseForget(_ module: SHA256Digest, by caller: ForgetCaller) async throws {
        if !caller.administers, try await hasRevision(module) {
            throw GhidraHostError(.refused, "administrator_only: the module has a published revision, and with its project "
                + "the names, types and comments of the program would go: the next open analyses it anew. Ask an "
                + "administrator, who does it in the server's console. To drop unpublished changes only, call "
                + "`ghidra_done` with `discard`: the module goes back to its last published revision",
                status: 409, code: "administrator_only")
        }
        guard let held = leaseBook.leases[module.hex], held.holder != holderName(caller.holder) else { return }
        guard caller.administers else { throw heldByAnother(held, module) }
        throw GhidraHostError(.refused, "the module is in work by \(held.holder) since \(held.since): close its lease first, "
            + "on the console's Activity page, which tells the holder. Then let the project go", status: 409, code: "held_by_another")
    }

    /// Whether the module has a published revision: in the store, in a stored
    /// publish whose steps are still to follow, or by the project's own word.
    /// What cannot be read is no answer.
    private func hasRevision(_ module: SHA256Digest) async throws -> Bool {
        if (try? project(module).state())?.published?.rev != nil { return true }
        do {
            if try await writer.latestRevision(module: module) != nil { return true }
            if try await writer.readProject(module: module) != nil { return true }
        } catch { throw unreadable(module, "\(error)") }
        do {
            struct Named: Decodable { let id: String?, module: SHA256Digest }
            for data in try await store.readJournals() {
                // One that cannot be read may be this module's.
                guard let journal = try? JSONDecoder().decode(Named.self, from: data) else {
                    throw unreadable(module, "a publish's journal: \(String(decoding: data.prefix(200), as: UTF8.self))")
                }
                if journal.module == module { return true }
            }
        } catch let error as GhidraHostError { throw error } catch { throw unreadable(module, "the journals: \(error)") }
        let newest = await writer.newestAnalysesAndUnreadable()
        if let lost = newest.unreadable.first(where: { $0.module == module }) { throw unreadable(module, "\(lost.file): \(lost.why)") }
        return newest.analyses.contains { $0.module.sha256 == module && $0.reading?.rev != nil }
    }

    /// The caller hears that it is so; which file it is goes into the log.
    private func unreadable(_ module: SHA256Digest, _ why: String) -> GhidraHostError {
        configuration.log("the project of \(module.hex) was not let go: the store cannot be read: \(why)")
        return GhidraHostError(.refused, "store_unreadable: whether the module has a published revision cannot be read, so its "
                               + "project stays where it is. The server's log says what to mend", status: 500, code: "store_unreadable")
    }

    private func storeCopy(of module: SHA256Digest) async throws -> URL? {
        do { return try await writer.readProject(module: module)?.file.deletingLastPathComponent() } catch {
            throw unreadable(module, "\(error)")
        }
    }
}
