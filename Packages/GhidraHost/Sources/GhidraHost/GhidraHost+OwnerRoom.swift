import CodeAnalysis
import Foundation

/// TOOL_CONTRACTS M10: at most `maxOwners` owners run at once. Each is a
/// Ghidra process with a heap of up to 4 GiB that lives until it has been idle
/// for half an hour, so a loop of reads over every module — one owner each —
/// once got the server killed for memory (2026-12-20).
extension GhidraHost {
    public func setMaxOwners(_ most: Int) { maxOwners = max(1, most) }

    /// A running owner as the room for a new one is decided on.
    struct RunningOwner: Equatable {
        var module: SHA256Digest
        var lastUsed: Date
        /// In a holder's work, publishing, starting, being stopped, serving a
        /// call, not answering, or with writes not yet published.
        var held: Bool
    }

    enum OwnerRoom: Equatable {
        /// Fewer than the most run: start one.
        case room
        /// Stop this one first: idle longest, held by nobody.
        case close(SHA256Digest)
        /// All are held: the caller repeats later.
        case busy
    }

    static func ownerRoom(_ running: [RunningOwner], max: Int) -> OwnerRoom {
        guard running.count >= max else { return .room }
        guard let idlest = running.filter({ !$0.held }).min(by: { $0.lastUsed < $1.lastUsed }) else { return .busy }
        return .close(idlest.module)
    }

    /// Held by what the host knows without asking anyone: read with no
    /// suspension, so it is true at the moment the room is decided.
    func heldNow(_ module: SHA256Digest) -> Bool {
        leases[module] != nil || leaseBook.leases[module.hex] != nil || unfinished[module] != nil
            || starting[module] != nil || publishingOwners[module] != nil || stopping.contains(module)
            || inFlight[module, default: 0] > 0
    }

    /// The owners that run, besides `module`'s. An owner whose process is gone
    /// is forgotten; one that lives but does not answer — exporting a large
    /// module — counts and is held. The unheld ones are asked at once whether
    /// they hold unpublished writes.
    func runningOwners(besides module: SHA256Digest) async -> [RunningOwner] {
        var running: [RunningOwner] = []
        var ask: [(module: SHA256Digest, pid: pid_t, used: Date)] = []
        for (each, used) in ownerUsed where each != module {
            let project = self.project(each)
            guard let data = try? Data(contentsOf: project.ownerURL),
                  let record = try? JSONDecoder().decode(OwnerRecord.self, from: data),
                  Self.ownerLives(record, of: project) || publishingOwners[each] == record.pid else {
                ownerUsed[each] = nil
                ownersWithWrites[each] = nil
                continue
            }
            let known = ownersWithWrites[each]
            let holdsWrites = known?.pid == record.pid && known?.used == used
            running.append(RunningOwner(module: each, lastUsed: used, held: heldNow(each) || holdsWrites))
            if !heldNow(each), !holdsWrites { ask.append((each, record.pid, used)) }
        }
        for each in ask { ownersAsked[each.module, default: 0] += 1 }
        let free = await withTaskGroup(of: (SHA256Digest, OwnerAnswer).self) { group -> Set<SHA256Digest> in
            for each in ask.map(\.module) { group.addTask { (each, await self.whetherFree(each)) } }
            var free: Set<SHA256Digest> = []
            for await (each, answer) in group {
                switch answer {
                case .free: free.insert(each)
                case .holdsWrites:
                    if let asked = ask.first(where: { $0.module == each }) {
                        ownersWithWrites[each] = (asked.pid, asked.used)
                    }
                case .silent: break
                }
            }
            return free
        }
        for index in running.indices where !free.contains(running[index].module) { running[index].held = true }
        return running
    }

    /// Room for `module`'s owner, made by stopping the idlest unheld one, or
    /// `busy` when every running owner is held. Runs inside the start task
    /// `starting[module]` holds, so a second call for the module waits for it.
    func makeRoomForOwner(_ module: SHA256Digest) async throws {
        // Owners that lived on after their stop: each is stopped once, and
        // counts as held.
        var staying: Set<SHA256Digest> = []
        while true {
            var running = await runningOwners(besides: module)
            // From here to the decision nothing suspends: what another call
            // took meanwhile — a lease, a read, a start given room — counts.
            for index in running.indices where heldNow(running[index].module) || staying.contains(running[index].module) {
                running[index].held = true
            }
            for each in roomTaken where each != module && !running.contains(where: { $0.module == each }) {
                running.append(RunningOwner(module: each, lastUsed: Date(), held: true))
            }
            switch Self.ownerRoom(running, max: maxOwners) {
            case .room:
                roomTaken.insert(module)
                return
            case .close(let idle):
                configuration.log("owners: \(maxOwners) run, stopping \(idle.hex.prefix(8)), idle longest")
                // A call for it meanwhile waits for the stop and starts anew.
                stopping.insert(idle)
                _ = await stop(idle)
                if livingOwner(project(idle)) == nil { ownerUsed[idle] = nil } else { staying.insert(idle) }
                stopping.remove(idle)
            case .busy:
                throw GhidraHostError(.owner, Self.busyText(running.map { ownerHolder($0.module) }, max: maxOwners),
                                      status: 503)
            }
        }
    }

    enum OwnerAnswer: Sendable { case free, holdsWrites, silent }

    /// A lease that ended without a publish leaves its writes in the project:
    /// an owner is never stopped over them (BdsDxe once lost writes when its
    /// owner ended).
    private func whetherFree(_ module: SHA256Digest) async -> OwnerAnswer {
        if let ownerAnswers { return ownerAnswers(module) }
        // One question: an owner that answered and falls silent before a second
        // would be counted by its last save.
        switch await unpublishedWrites(module, patience: ownerSilence) {
        case nil: return .silent
        case 0?: return .free
        default: return .holdsWrites
        }
    }

    /// What the host sees of the owners without asking them: the places given
    /// to ones still starting, and of each running one when it was last used,
    /// whether something holds it, whether its process lives.
    struct OwnersSeen: Equatable {
        var starting: Set<SHA256Digest>
        var running: [SHA256Digest: OwnerSeen]
    }

    struct OwnerSeen: Equatable {
        var used: Date
        var held: Bool
        var lives: Bool
    }

    func ownersSeen() -> OwnersSeen {
        var seen: [SHA256Digest: OwnerSeen] = [:]
        for (each, used) in ownerUsed {
            let project = self.project(each)
            let record = (try? Data(contentsOf: project.ownerURL))
                .flatMap { try? JSONDecoder().decode(OwnerRecord.self, from: $0) }
            seen[each] = OwnerSeen(used: used, held: heldNow(each),
                                   lives: record.map { Self.ownerLives($0, of: project) } ?? false)
        }
        return OwnersSeen(starting: roomTaken, running: seen)
    }

    /// Waits until a refusal of room may have changed: until the owners are
    /// seen otherwise than in `seen`, taken before the room was asked for.
    /// They are only looked at: a question is a request, and an owner that
    /// holds unpublished writes leaves by itself only after half an hour
    /// without one. One that did not answer is asked again after that time.
    func untilOwnersChange(from seen: OwnersSeen) async throws {
        let again = Date().addingTimeInterval(TimeInterval(configuration.idle) + 300)
        repeat {
            try await Task.sleep(nanoseconds: 1_000_000_000)
        } while ownersSeen() == seen && Date() < again
    }

    /// The owners that outlived a restart, counted from their records: they
    /// run until they are idle, and the cap counts them meanwhile.
    public func countRunningOwners() {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: configuration.projectsRoot, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            guard let module = SHA256Digest(hex: folder.lastPathComponent), ownerUsed[module] == nil else { continue }
            let project = self.project(module)
            guard let data = try? Data(contentsOf: project.ownerURL),
                  let record = try? JSONDecoder().decode(OwnerRecord.self, from: data),
                  Self.ownerLives(record, of: project) else { continue }
            ownerUsed[module] = ISO8601DateFormatter().date(from: record.startedAt) ?? Date()
        }
    }

    /// A call that goes through `module`'s owner: while it runs, the owner is
    /// not stopped to make room, and when it ends the owner was last used now.
    func beginCall(_ module: SHA256Digest) { inFlight[module, default: 0] += 1 }

    func endCall(_ module: SHA256Digest) {
        let left = inFlight[module, default: 1] - 1
        inFlight[module] = left > 0 ? left : nil
        if ownerUsed[module] != nil { ownerUsed[module] = Date() }
    }

    /// Forgets the host's own lease token, as a lease that ended does (tests).
    func forgetHostLease(_ module: SHA256Digest) { leases[module] = nil }

    /// The 503's sentence: that the call is to be repeated, not reported, and
    /// which modules hold the owners, by name and holder.
    static func busyText(_ holders: [String], max: Int) -> String {
        "busy: the server runs at most \(max) modules' owners at once and every one is in work or holds "
            + "unpublished writes (\(holders.sorted().joined(separator: "; "))). Wait a few minutes and repeat "
            + "the same call; this is not a defect to report."
    }

    /// A running module as the busy answer names it: its name and who holds it.
    func ownerHolder(_ module: SHA256Digest) -> String {
        if let making = creating[module] { return "\(making.name), being analysed" }
        let name = (try? project(module).state().module.name) ?? String(module.hex.prefix(8))
        if let holder = leaseBook.leases[module.hex]?.holder { return "\(name) by \(holder)" }
        if leases[module] != nil || unfinished[module] != nil || publishingOwners[module] != nil {
            return "\(name) publishing"
        }
        if starting[module] != nil { return "\(name) starting" }
        if inFlight[module, default: 0] > 0 { return "\(name) answering a call" }
        return "\(name) with unpublished writes or not answering"
    }
}
