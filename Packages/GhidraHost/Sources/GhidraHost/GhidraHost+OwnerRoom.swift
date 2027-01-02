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
    public func runningOwnerCount() -> Int { placesTaken().count }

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
        /// The modules that wait for a place.
        public var waiting: Int
        /// The most processes at work at one moment, and the most modules that
        /// waited, since the look before: a call is over long before the next one.
        public var mostWorking: Int
        public var mostWaiting: Int
    }

    /// The pool now and the most since the last look, which this one begins anew.
    public func lookAtPool() -> Pool {
        let pool = pool()
        mostWorking = workingNow
        mostWaiting = pool.waiting
        return pool
    }

    /// The processes at work, and those being started.
    private var workingNow: Int { ownerUsed.keys.reduce(into: roomTaken) { if atWork($1) { $0.insert($1) } }.count }

    /// Called whenever a process may have begun to work.
    func noteWork() { mostWorking = max(mostWorking, workingNow) }

    /// Called when the first in the line finds no room: one that is given its
    /// place at once has not waited.
    func noteWaiting() { mostWaiting = max(mostWaiting, line.count) }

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
        let working = processes.filter { $0.doing != .idle }.count
        return Pool(most: resources.maxOwners, processes: processes, waiting: line.count,
                    mostWorking: max(mostWorking, working), mostWaiting: max(mostWaiting, line.count))
    }

    /// Whether the module's owner keeps its place (M10): it starts or ends, serves
    /// a call, or lately could not be ended. Neither a lease nor unpublished
    /// writes are work: the writes are in the saved program.
    func atWork(_ module: SHA256Digest) -> Bool {
        starting[module] != nil || roomTaken.contains(module) || publishingOwners[module] != nil || ends[module] != nil
            || inFlight[module, default: 0] > 0 || notEnded[module].map { $0.until > Date() } == true
    }

    /// Why no owner has room.
    enum OwnerShortage: Equatable {
        /// All that may run do.
        case number(Int)
        case memory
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
        var atWork: Bool
        /// Somebody has the module in work (a lease).
        var inWork = false
        /// Started, and no call has come to it yet.
        var unserved = false

        /// Idle owners give up their places from the lowest on (M10).
        func keeping(at now: Date) -> Int {
            guard inWork || unserved else { return 0 }
            return now.timeIntervalSince(lastUsed) < GhidraHost.reviewPause ? 2 : (inWork ? 1 : 0)
        }
    }

    /// How long a pause between two calls of a review, or before the repeat a
    /// started owner waits for, may be for the owner to be the last to go.
    static let reviewPause: TimeInterval = 300

    enum OwnerRoom: Equatable {
        /// Fewer than the most run, and there is memory: start one.
        case room
        /// End this one first.
        case close(SHA256Digest)
        /// All are at work: the caller waits.
        case busy
    }

    /// With none running one is started however little memory there is. `extra`
    /// is how many of them run above the most.
    static func ownerRoom(_ running: [RunningOwner], max: Int, extra: Int = 0, memoryShort: Bool = false,
                          now: Date = Date()) -> OwnerRoom {
        guard running.count - extra >= max || (memoryShort && !running.isEmpty) else { return .room }
        guard let first = running.filter({ !$0.atWork }).min(by: {
            ($0.keeping(at: now), $0.lastUsed) < ($1.keeping(at: now), $1.lastUsed)
        }) else { return .busy }
        return .close(first.module)
    }

    /// The modules whose Ghidra runs or is being started, analyses among them. An
    /// owner whose process is gone is forgotten.
    func placesTaken() -> Set<SHA256Digest> {
        for each in ownerUsed.keys {
            let project = self.project(each)
            guard let data = try? Data(contentsOf: project.ownerURL),
                  let record = try? JSONDecoder().decode(OwnerRecord.self, from: data),
                  Self.ownerLives(record, of: project) || publishingOwners[each] == record.pid else {
                ownerUsed[each] = nil
                notEnded[each] = nil
                newlyStarted.remove(each)
                continue
            }
        }
        return roomTaken.union(ownerUsed.keys)
    }

    /// Whether `module` may have a place now. Nothing suspends here or between
    /// this and what the caller does with it, so what it says is so.
    func room(for module: SHA256Digest) -> OwnerRoom {
        let taken = placesTaken()
        settleExtra(taken)
        let running = taken.subtracting([module]).map {
            RunningOwner(module: $0, lastUsed: ownerUsed[$0] ?? Date(), atWork: atWork($0),
                         inWork: leaseBook.leases[$0.hex] != nil, unserved: newlyStarted.contains($0))
        }
        let extra = extraOwner.map { $0 != module && taken.contains($0) } == true ? 1 : 0
        return Self.ownerRoom(running, max: resources.maxOwners, extra: extra, memoryShort: memoryShort(besides: module))
    }

    /// The owner above the most takes an ordinary place as soon as one is free.
    private func settleExtra(_ taken: Set<SHA256Digest>) {
        guard let extra = extraOwner, !taken.contains(extra) || taken.count <= resources.maxOwners else { return }
        extraOwner = nil
    }

    /// Idle, it gives up its place at once.
    func endIdleExtra() {
        guard let extra = extraOwner, !atWork(extra) else { return }
        settleExtra(placesTaken())
        if extraOwner == extra, let record = livingOwner(project(extra)) { _ = beginEnd(extra, record) }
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

    /// Without `used`, a look from outside: the owner stays as idle as it was.
    func endCall(_ module: SHA256Digest, used: Bool = true) {
        let left = inFlight[module, default: 1] - 1
        inFlight[module] = left > 0 ? left : nil
        if used, ownerUsed[module] != nil { ownerUsed[module] = Date() }
        if left <= 0, extraOwner == module { endIdleExtra() }
    }

    /// Forgets the host's own lease token, as a lease that ended does (tests).
    func forgetHostLease(_ module: SHA256Digest) { leases[module] = nil }

    /// The 503's sentence: that the call is to be repeated, not reported, and
    /// which modules are at work, by name and holder.
    static func busyText(_ working: [String], _ shortage: OwnerShortage) -> String {
        let why: String
        switch shortage {
        case .number(let most): why = "the server runs at most \(most) Ghidra processes at once, and every one"
        case .memory: why = "the server has too little memory free for one more Ghidra process, and every one that runs"
        }
        return "busy: \(why) is at work (\(working.sorted().joined(separator: "; "))). The call waited for a place, and "
            + "nothing was written. Send the same call again; this is not a defect to report."
    }

    func busyText(for module: SHA256Digest) -> String {
        let most = resources.maxOwners, taken = placesTaken().subtracting([module])
        return Self.busyText(taken.map(ownerWork), taken.count >= most ? .number(most) : .memory)
    }

    /// A module at work as the busy answer names it: what its Ghidra does.
    func ownerWork(_ module: SHA256Digest) -> String {
        if let making = creating[module] { return "\(making.name), being analysed" }
        let name = (try? project(module).state().module.name) ?? String(module.hex.prefix(8))
        let holder = leaseBook.leases[module.hex].map { " by \($0.holder)" } ?? ""
        if publishingOwners[module] != nil { return "\(name)\(holder), publishing" }
        if starting[module] != nil { return "\(name)\(holder), starting" }
        if let failed = notEnded[module], failed.until > Date() { return "\(name)\(holder), \(failed.why)" }
        if ends[module] != nil { return "\(name)\(holder), saving before it ends" }
        return "\(name)\(holder), answering a call"
    }
}
