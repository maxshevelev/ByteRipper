import CodeAnalysis
import Foundation

/// TOOL_CONTRACTS M10: the line for the Ghidra processes, how one gives up its
/// place, and how one is started. All of it is the host's alone to change:
/// what is decided and what is done of it are one step.

/// How long one call has waited, for a module being made, for a place and for
/// its owner's start, added up: the work between is not counted. The server
/// gives each call one; waits of a call that run together count once.
public final class CallPatience: @unchecked Sendable {
    private let lock = NSLock()
    private var before: TimeInterval = 0
    private var depth = 0
    private var began = Date()

    public init() {}

    var spent: TimeInterval { lock.withLock { before + (depth > 0 ? Date().timeIntervalSince(began) : 0) } }

    func begin() {
        lock.withLock {
            if depth == 0 { began = Date() }
            depth += 1
        }
    }

    func end() {
        lock.withLock {
            depth -= 1
            if depth == 0 { before += Date().timeIntervalSince(began) }
        }
    }
}

extension GhidraHost {
    /// A module's place in the line, or its owner's start once it has one.
    final class Place: @unchecked Sendable {
        let module: SHA256Digest
        let order: Int
        let analysis: Bool
        /// The calls that wait for it, and the work that waits with no limit.
        var calls = 0
        var lasting = 0
        /// Out of the line: given a place, or in no more need of one.
        var given = false
        var result: Result<OwnerRecord, Error>?

        init(_ module: SHA256Digest, order: Int, analysis: Bool = false) {
            self.module = module
            self.order = order
            self.analysis = analysis
        }
    }

    enum OwnerEnd: Sendable {
        case ended
        /// It goes on running: its program could not be saved, or it does not answer.
        case stays
    }

    /// The most calls that stand in the line.
    static let lineLimit = 64
    /// How long one that could not be ended keeps its place before it is asked again.
    static let endAgain: TimeInterval = 60
    /// How long a stop that was asked for is waited for.
    static let stopPatience: TimeInterval = 60

    // MARK: - Waiting

    /// The module's owner, running; started in its turn when none is. `second`
    /// is a call that holds another module's owner: it does not stand in the line.
    func ownerInItsTurn(_ module: SHA256Digest, second: Bool) async throws -> OwnerRecord {
        let project = self.project(module)
        let lasting = Self.waitsForOwner
        let patience = Self.patience ?? CallPatience()
        patience.begin()
        defer { patience.end() }
        let asked = Date()
        var waited = false
        var place: Place?
        defer { if let place { leave(place, lasting: lasting) } }
        while true {
            // While its owner lives the project may yet stay: then the work goes on.
            if livingOwner(project) == nil { try refuseWhenPuttingAway(module) }
            // Only one that waits leaves: a write that has begun is done whole (M15).
            if waited, !lasting, Task.isCancelled || Self.callerGone?() == true || Self.leaving?.hasLeft == true { throw CancellationError() }
            switch place?.result {
            case .success(let record)?: return record
            case .failure(let error)?: throw error
            case nil: break
            }
            if let over = place, over.given, starting[module] !== over {
                leave(over, lasting: lasting)
                place = nil
            }
            if place == nil, ends[module] == nil {
                if let pending = starting[module] {
                    place = enter(pending, lasting: lasting)
                } else if let running = await runningOwner(project, replacingStale: true) {
                    ownerUsed[module] = Date()
                    return running
                } else if ends[module] != nil || starting[module] != nil {
                    continue
                } else if endsItself[module] != nil, livingOwner(project) != nil,
                          Date().timeIntervalSince(asked) < Self.exportPatience {
                    // Idle for its time, it has saved and goes: a start follows.
                } else if livingOwner(project) != nil {
                    // A live owner that does not answer is busy — a publish exporting a
                    // large module — not gone: a second one would only fail on Ghidra's
                    // project lock. Work that outlives its call has the time to wait for it.
                    if let failed = notEnded[module], failed.until > Date(), !lasting {
                        throw GhidraHostError(.owner, "busy: the module's Ghidra is another build's and has to end first, "
                                              + "and it is \(failed.why). Nothing was done", status: 503)
                    }
                    guard lasting, Date().timeIntervalSince(asked) < Self.exportPatience else {
                        throw GhidraHostError(.owner, "the module's owner is busy — a publish of a large module can take a "
                                              + "while; try again shortly", status: 503)
                    }
                } else if !second {
                    place = try standInLine(module, lasting: lasting)
                }
            }
            if second, place == nil, ends[module] == nil, starting[module] == nil, livingOwner(project) == nil,
               let given = placeForSecond(module) {
                place = enter(given, lasting: lasting)
            }
            guard lasting || patience.spent < placePatience else {
                if starting[module] != nil {
                    throw GhidraHostError(.owner, "busy: the module's Ghidra is starting. Nothing was done: send the same "
                                          + "call again; this is not a defect to report", status: 503)
                }
                throw GhidraHostError(.owner, busyText(for: module), status: 503)
            }
            waited = true
            try await pauseInLine(lasting)
        }
    }

    /// A publish goes on whoever has gone (§8.6).
    private func pauseInLine(_ lasting: Bool) async throws {
        if lasting { await Self.pause(nanoseconds: 50_000_000) } else { try await Task.sleep(nanoseconds: 50_000_000) }
    }

    private func enter(_ place: Place, lasting: Bool) -> Place {
        if lasting { place.lasting += 1 } else { place.calls += 1 }
        return place
    }

    /// The last that leaves takes the module out of the line; a start that has
    /// begun is finished.
    private func leave(_ place: Place, lasting: Bool) {
        if lasting { place.lasting -= 1 } else { place.calls -= 1 }
        if place.calls + place.lasting == 0 { line.removeAll { $0 === place } }
    }

    private func standInLine(_ module: SHA256Digest, lasting: Bool) throws -> Place {
        if !lasting, line.reduce(0, { $0 + $1.calls }) >= Self.lineLimit {
            throw GhidraHostError(.owner, busyText(for: module), status: 503)
        }
        if let there = line.first(where: { $0.module == module && !$0.analysis }) { return enter(there, lasting: lasting) }
        let place = Place(module, order: nextInOrder())
        defer { serveLine() }
        line.append(place)
        return enter(place, lasting: lasting)
    }

    func nextInOrder() -> Int {
        lastInOrder += 1
        return lastInOrder
    }

    /// An analysis whose turn has come, at the place of the call that began it.
    /// It waits with no limit, and has its place until `roomTaken` lets it go.
    func placeForAnalysis(_ module: SHA256Digest, order: Int) async throws {
        let place = enter(Place(module, order: order, analysis: true), lasting: true)
        line.insert(place, at: line.firstIndex { $0.order > order } ?? line.endIndex)
        serveLine()
        defer { leave(place, lasting: true) }
        while !place.given { try await Task.sleep(nanoseconds: 50_000_000) }
    }

    /// What the analysis whose turn it is waits for; nil when none waits.
    var analysisWaitsFor: OwnerShortage? { line.contains(where: \.analysis) ? lineShortage : nil }

    // MARK: - Giving the places

    private func serveLine() {
        guard !lineServed else { return }
        lineServed = true
        // Detached: nothing of the call that came first is the next one's.
        Task.detached { [self] in
            while await serveFirst() { await Self.pause(nanoseconds: 50_000_000) }
        }
    }

    /// One look at the line, serving all there is room for; false when it is empty.
    private func serveFirst() -> Bool {
        while let first = line.first {
            if !first.analysis, starting[first.module] != nil || ends[first.module] != nil || livingOwner(project(first.module)) != nil {
                // Its callers look again.
                line.removeFirst()
                first.given = true
                continue
            }
            guard makeRoom(for: first.module) else {
                noteWaiting()
                return true
            }
            line.removeFirst()
            first.given = true
            if first.analysis { roomTaken.insert(first.module) } else { begin(first) }
        }
        lineShortage = nil
        lineServed = false
        return false
    }

    /// Whether `module` may start now; if not, an idle owner is asked to end.
    private func makeRoom(for module: SHA256Digest) -> Bool {
        switch room(for: module) {
        case .room: return true
        case .busy:
            lineShortage = shortage(for: module)
            return false
        case .close(let idle):
            lineShortage = shortage(for: module)
            // One that saves gives its place in a moment; one silent for longer
            // is passed over.
            guard !placeComing else { return false }
            guard let record = livingOwner(project(idle)) else { return false }
            configuration.log("owners: stopping \(idle.hex.prefix(8)), idle\(leaseBook.leases[idle.hex] == nil ? "" : " and in work"), for \(module.hex.prefix(8))")
            _ = beginEnd(idle, record)
            return false
        }
    }

    /// Whether an owner asked a moment ago is saving before it ends.
    private var placeComing: Bool { endsSince.values.contains { -$0.timeIntervalSinceNow < ownerSilence } }

    private func shortage(for module: SHA256Digest) -> OwnerShortage {
        placesTaken().subtracting([module]).count >= resources.maxOwners ? .number(resources.maxOwners) : .memory
    }

    /// The place of a second program: an ordinary one, or else the one above
    /// the most, when nobody has it.
    private func placeForSecond(_ module: SHA256Digest) -> Place? {
        if !makeRoom(for: module) {
            guard !placeComing, room(for: module) == .busy, extraOwner == nil, !memoryShort(besides: module) else { return nil }
            extraOwner = module
        }
        let place = Place(module, order: nextInOrder())
        place.given = true
        begin(place)
        return place
    }

    // MARK: - Starting and ending

    private func begin(_ place: Place) {
        let module = place.module
        starting[module] = place
        roomTaken.insert(module)
        Task.detached { [self] in await start(place, project(module)) }
    }

    private func start(_ place: Place, _ project: GhidraProject) async {
        let module = place.module
        do {
            // Before the restore too: what is being put away is not unpacked again.
            try refuseWhenPuttingAway(module)
            if !project.exists { try await restoreProject(module) }
            try refuseWhenPuttingAway(module)
            let record = try await start(project)
            ownerUsed[module] = Date()
            ownerStarted = ownerStarted.filter { $0.value.timeIntervalSinceNow > -Self.startingTime }
            ownerStarted[module] = Date()
            notEnded[module] = nil
            if mayHaveLost(module) { dropAnswersOfTheLost(module) }
            newlyStarted.insert(module)
            // Here, so that a call that waited for the start finds it told.
            await tellBoards(module, record)
            place.result = .success(record)
        } catch {
            place.result = .failure(error)
        }
        starting[module] = nil
        roomTaken.remove(module)
        // Started for a call that has left.
        endIdleExtra()
    }

    /// The owner saves its program and ends; it goes on running when it cannot
    /// save (§2.2, W1). Its calls wait meanwhile. One at a time for a module.
    func beginEnd(_ module: SHA256Digest, _ record: OwnerRecord) -> Task<OwnerEnd, Never> {
        if let task = ends[module] { return task }
        let task = Task.detached { [self] in await end(module, record) }
        ends[module] = task
        endsSince[module] = Date()
        return task
    }

    private func end(_ module: SHA256Digest, _ record: OwnerRecord) async -> OwnerEnd {
        defer {
            ends[module] = nil
            endsSince[module] = nil
        }
        var why = "not answering", ending = true
        do {
            // As long as an export may hold it: it ends when it has saved.
            _ = try await Self.ask(record.port, OwnerCalls.stop, .init(force: false), timeout: Self.exportPatience)
            why = "saved and not ending"
        } catch let error as GhidraHostError where error.code == "save_failed" {
            ending = false
            why = "unable to save its program, which an administrator has to look at"
            configuration.log("owners: \(module.hex.prefix(8)) goes on running: \(error.message)")
        } catch {}
        for _ in 0..<100 where ending && Subprocess.isAlive(record.pid) {
            await Self.pause(nanoseconds: 100_000_000)
        }
        // One still alive keeps its record: a second owner in its folder would
        // find the project locked, or write beside it.
        guard !Self.ownerLives(record, of: project(module)) else {
            notEnded[module] = (Date().addingTimeInterval(Self.endAgain), why)
            return .stays
        }
        forgetOwner(module, record)
        return .ended
    }

    /// Its process is gone: so are its record and the lease it gave the host.
    func forgetOwner(_ module: SHA256Digest, _ record: OwnerRecord) {
        let file = project(module).ownerURL
        if let data = try? Data(contentsOf: file), let named = try? JSONDecoder().decode(OwnerRecord.self, from: data),
           named.pid != record.pid { return }
        try? FileManager.default.removeItem(at: file)
        leases[module] = nil
        ownerUsed[module] = nil
        notEnded[module] = nil
        endsItself[module] = nil
        newlyStarted.remove(module)
    }

    /// After a job that started it: left to whoever has called it meanwhile.
    func stopUnlessAtWork(_ module: SHA256Digest) async {
        guard !atWork(module) else { return }
        await stop(module)
    }

    /// Save and stop the module's owner; false when none ran, or when it goes
    /// on running because it could not save.
    @discardableResult
    public func stop(_ module: SHA256Digest) async -> Bool {
        if let place = starting[module] { await untilStarted(place) }
        guard let record = livingOwner(project(module)) else { return false }
        _ = beginEnd(module, record)
        // One that exports is asked all the same, and ends when it hears it.
        let end = Date().addingTimeInterval(Self.stopPatience)
        while ends[module] != nil, Date() < end { await Self.pause(nanoseconds: 50_000_000) }
        return !Self.ownerLives(record, of: project(module))
    }

    func untilStarted(_ place: Place) async {
        while place.result == nil { await Self.pause(nanoseconds: 50_000_000) }
    }

    /// Ends the owner whether its program is saved or not: what is put away is
    /// given up.
    func stopByForce(_ module: SHA256Digest) async {
        // One that hears no call is not asked: its process is ended.
        guard let record = await runningOwner(project(module)) else { return }
        guard (try? await Self.ask(record.port, OwnerCalls.stop, .init(force: true), timeout: 30)) != nil else { return }
        for _ in 0..<100 where Subprocess.isAlive(record.pid) { await Self.pause(nanoseconds: 100_000_000) }
        if !Subprocess.isAlive(record.pid) { forgetOwner(module, record) }
    }

    /// Nothing of the module's owner is ending any more.
    func untilEnded(_ module: SHA256Digest) async {
        while let task = ends[module] { _ = await task.value }
    }
}

/// Whether the client of a call that is done to its end has left: heard by a
/// wait before its first write, and by none after it (M15).
final class Leaving: @unchecked Sendable {
    private let lock = NSLock()
    private var left = false, writes = false
    private let gone: (@Sendable () -> Bool)?
    private let outer: Leaving?

    init(gone: (@Sendable () -> Bool)?, outer: Leaving?) {
        self.gone = gone
        self.outer = outer
    }

    var hasLeft: Bool {
        let (left, writes) = lock.withLock { (self.left, self.writes) }
        return !writes && (left || gone?() == true || outer?.hasLeft == true)
    }
    func leave() { lock.withLock { left = true } }
    /// A write is being sent to an owner.
    func write() {
        lock.withLock { writes = true }
        outer?.write()
    }
}
