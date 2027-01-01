import CodeAnalysis
import Foundation

/// TOOL_CONTRACTS M10: at most `maxOwners` owners run at once, and none is
/// started into the reserve of memory. Each is a Ghidra process that lives until it has been idle
/// for half an hour, so a loop of reads over every module — one owner each —
/// once got the server killed for memory (2026-12-20).
extension GhidraHost {
    /// What the Ghidra processes may take, set while the host runs
    /// (`Design/SERVER_PLAN.md`, "Resources from the console").
    public struct Resources: Equatable, Sendable {
        /// The most owners that run at once.
        public var maxOwners: Int
        /// The heap of an owner, at most, in bytes; from its next start.
        public var ownerMemory: Int
        /// The heap of an analysis, at most; nil leaves Ghidra's own.
        public var analysisMemory: Int?
        /// Seconds without a call before an owner saves and exits, 0 never;
        /// from its next start.
        public var idle: Int
        /// Memory no owner is started into, in bytes; 0 asks nothing.
        public var reserve: Int

        public init(maxOwners: Int = 4, ownerMemory: Int = 4 << 30, analysisMemory: Int? = nil, idle: Int = 1800,
                    reserve: Int = 0) {
            self.maxOwners = max(1, maxOwners)
            self.ownerMemory = ownerMemory
            self.analysisMemory = analysisMemory
            self.idle = idle
            self.reserve = reserve
        }
    }

    /// Takes what `read` answers here and now: of two changes at once the later
    /// one is read by both.
    public func setResources(_ read: @Sendable () -> Resources) { resources = read() }

    public func setMaxOwners(_ most: Int) { resources.maxOwners = max(1, most) }

    /// The Ghidra processes that run or are being started.
    public func runningOwnerCount() -> Int {
        let seen = ownersSeen()
        return Set(seen.running.filter(\.value.lives).keys).union(seen.starting).count
    }

    /// The pool of Ghidra processes as it is now.
    public struct Pool: Equatable, Sendable {
        public enum Doing: String, Sendable { case working, idle, starting, analysing }

        public struct Process: Equatable, Sendable {
            public var module: SHA256Digest
            public var name: String
            public var doing: Doing
            /// Nil for one that only starts, and for an analysis.
            public var pid: pid_t?
            /// When it was last used; nil for one not yet in use.
            public var used: Date?
        }

        public var most: Int
        public var processes: [Process]
        /// What waits for a place.
        public var waiting: Int
    }

    /// Looked at, nobody asked: it changes nothing and keeps no owner running.
    public func pool() -> Pool {
        func name(_ module: SHA256Digest) -> String {
            creating[module]?.name ?? (try? project(module).state().module.name) ?? String(module.hex.prefix(8))
        }
        var processes: [Pool.Process] = []
        for (module, used) in ownerUsed {
            guard let record = livingOwner(project(module)) else { continue }
            processes.append(.init(module: module, name: name(module), doing: atWork(module) ? .working : .idle,
                                   pid: record.pid, used: used))
        }
        for module in roomTaken where !processes.contains(where: { $0.module == module }) {
            processes.append(.init(module: module, name: name(module), doing: creating[module] == nil ? .starting : .analysing,
                                   pid: nil, used: nil))
        }
        processes.sort { ($0.name, $0.module.hex) < ($1.name, $1.module.hex) }
        return Pool(most: resources.maxOwners, processes: processes, waiting: analysisWaitsFor == nil ? 0 : 1)
    }

    /// Whether something is being done with the module's owner now (M10). A
    /// lease alone is no work.
    func atWork(_ module: SHA256Digest) -> Bool {
        starting[module] != nil || publishingOwners[module] != nil || stopping.contains(module)
            || inFlight[module, default: 0] > 0
    }

    /// Why no owner has room.
    enum OwnerShortage: Equatable {
        /// All that may run do.
        case number(Int)
        case memory
    }

    struct RoomRefusal {
        let shortage: OwnerShortage
        let text: String
    }

    /// What an owner being started is counted as: it takes its memory only in
    /// the minute after its start.
    static let startingMemory = 1 << 30
    static let startingTime: TimeInterval = 60

    /// Whether one more owner would be started into the reserve. `starting` is
    /// how many are being started besides it.
    static func memoryShort(available: UInt64?, reserve: Int, starting: Int) -> Bool {
        guard reserve > 0, let available else { return false }
        return available <= UInt64(reserve + (starting + 1) * startingMemory)
    }

    func memoryShort(besides module: SHA256Digest? = nil) -> Bool {
        guard resources.reserve > 0 else { return false }
        // One that answers already is still taking its memory; one that has
        // ended since takes none.
        let young = ownerStarted.filter { ownerUsed[$0.key] != nil && $0.value.timeIntervalSinceNow > -Self.startingTime }
        return Self.memoryShort(available: availableMemory(), reserve: resources.reserve,
                                starting: roomTaken.union(young.keys).filter { $0 != module }.count)
    }

    /// A running owner as the room for a new one is decided on.
    struct RunningOwner: Equatable {
        var module: SHA256Digest
        var lastUsed: Date
        /// In a holder's work, publishing, starting, being stopped, serving a
        /// call, not answering, or with writes not yet published.
        var held: Bool
    }

    enum OwnerRoom: Equatable {
        /// Fewer than the most run, and there is memory: start one.
        case room
        /// Stop this one first: idle longest, held by nobody.
        case close(SHA256Digest)
        /// All are held: the caller repeats later.
        case busy
    }

    /// With none running one is started however little memory there is.
    static func ownerRoom(_ running: [RunningOwner], max: Int, memoryShort: Bool = false) -> OwnerRoom {
        guard running.count >= max || (memoryShort && !running.isEmpty) else { return .room }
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
        if let refusal = await roomForOwner(module) { throw GhidraHostError(.owner, refusal.text, status: 503) }
    }

    /// The same; nil when there is room, and it is then `module`'s.
    func roomForOwner(_ module: SHA256Digest) async -> RoomRefusal? {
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
            let most = resources.maxOwners, short = memoryShort(besides: module)
            switch Self.ownerRoom(running, max: most, memoryShort: short) {
            case .room:
                roomTaken.insert(module)
                return nil
            case .close(let idle):
                configuration.log("owners: \(running.count) run" + (running.count < most ? ", little memory is free" : "")
                                  + ", stopping \(idle.hex.prefix(8)), idle longest")
                // A call for it meanwhile waits for the stop and starts anew.
                stopping.insert(idle)
                _ = await stop(idle)
                if livingOwner(project(idle)) == nil { ownerUsed[idle] = nil } else { staying.insert(idle) }
                stopping.remove(idle)
            case .busy:
                let shortage: OwnerShortage = running.count >= most ? .number(most) : .memory
                return RoomRefusal(shortage: shortage,
                                   text: Self.busyText(running.map { ownerHolder($0.module) }, shortage))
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
    /// whether something holds it, whether its process lives. With them what
    /// else decides on room: how many may run, and whether memory is short.
    struct OwnersSeen: Equatable {
        var most: Int
        var memoryShort: Bool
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
        return OwnersSeen(most: resources.maxOwners, memoryShort: memoryShort(), starting: roomTaken, running: seen)
    }

    /// Waits until a refusal of room may have changed: until the owners are
    /// seen otherwise than in `seen`, taken before the room was asked for.
    /// They are only looked at: a question is a request, and an owner that
    /// holds unpublished writes leaves by itself only after half an hour
    /// without one. One that did not answer is asked again after that time.
    /// Refused for memory, it returns as soon as there is enough: `seen` was
    /// taken before the refusal, and memory may have come and gone in between.
    func untilOwnersChange(from seen: OwnersSeen, after shortage: OwnerShortage) async throws {
        let again = Date().addingTimeInterval(TimeInterval(resources.idle) + 300)
        repeat {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            if shortage == .memory, !memoryShort() { return }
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
    static func busyText(_ holders: [String], _ shortage: OwnerShortage) -> String {
        let why: String
        switch shortage {
        case .number(let most): why = "the server runs at most \(most) modules' owners at once and every one"
        case .memory: why = "the server has too little memory free for one more module's owner and every one that runs"
        }
        return "busy: \(why) is in work or holds "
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
