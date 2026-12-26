import CodeAnalysis
import Foundation

/// A client's publish, dry run or done, which answers within `publishPatience`
/// while the work goes on (`Design/TOOL_CONTRACTS.md` §8.6, P16). The work is a
/// task of its own: a client that hangs up or is told `publish_running` does
/// not stop it, the same call joins it, and an answer nobody was there to
/// receive is kept for the holder's next same call.
///
/// Only a client's calls come through here. The server's own jobs publish with
/// `publish` itself and wait to the end.
extension GhidraHost {
    /// What a client asked: the same call is the same tool with the same
    /// arguments by the same holder.
    enum ClientPublish: Equatable, Sendable {
        case publish(by: String?, reasons: [String: String])
        case dryRun(reasons: [String: String])
        case done(by: String?)
        /// A done that publishes nothing: no work of its own, only its answer
        /// is kept.
        case discard

        var isDryRun: Bool { if case .dryRun = self { true } else { false } }

        /// As a sentence names it.
        var words: String {
            switch self {
            case .publish: "publish"
            case .dryRun: "dry run"
            case .done: "done"
            case .discard: "done with `discard`"
            }
        }
    }

    /// What the work answers, and what `ghidra_unpublished` says of it later.
    struct WorkAnswer: Sendable {
        var data: Data
        var revision: Int?
        var warnings: [PublishWarning] = []
    }

    /// One client's work, read and changed on the host alone.
    final class PublishWork {
        let id = UUID()
        let call: ClientPublish
        let holder: String
        let since = Date()
        /// The calls waiting for it now.
        var waiting = 0
        var ended: (result: Result<Data, Error>, at: Date)?
        /// Whether a call received the answer.
        var heard = false
        var isStored = false

        init(_ call: ClientPublish, holder: String) {
            self.call = call
            self.holder = holder
        }
    }

    /// Whose work or kept answer it is: a dry run stands beside a publish.
    struct WorkKey: Hashable, Sendable {
        var module: SHA256Digest
        var holder: String
        var dryRun: Bool
    }

    /// An answer nobody was there to receive.
    struct KeptAnswer {
        var call: ClientPublish
        var result: Result<Data, Error>
        var planned: Date
        var ended: Date
        /// The answer of a stored revision, which no loss makes untrue.
        var isStored = false

        /// The answer, saying that it is a kept one: what it says was true when
        /// it was planned, and the call after it plans anew.
        func told() throws -> Data {
            let planned = GhidraHost.stamp(planned), ended = GhidraHost.stamp(ended)
            switch result {
            case .success(let data):
                guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return data }
                object["kept"] = ["planned": planned, "ended": ended,
                                  "note": "the answer of your earlier \(call.words), which nobody was there to receive; "
                                      + "the same call again plans anew"]
                return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            case .failure(let error):
                let note = " (Kept from your earlier \(call.words), planned at \(planned) and ended at \(ended), which "
                    + "nobody was there to receive. It may have been resolved since: the same call again plans anew.)"
                if let error = error as? GhidraHostError {
                    var kept = GhidraHostError(error.kind, error.message + note, status: error.status, rights: error.rights,
                                               code: error.code)
                    kept.names = error.names
                    kept.writersWay = error.writersWay
                    kept.storedRevision = error.storedRevision
                    throw kept
                }
                if case .storeUnreadable? = error as? CodeAnalysisError {
                    throw GhidraHostError(.refused, "\(error)" + note, status: 500, code: "store_unreadable")
                }
                throw GhidraHostError(.refused, "\(error)" + note, status: 409)
            }
        }
    }

    /// Where a publish of a module stands, a client's or the server's own.
    struct PublishProgress: Sendable {
        enum Phase: String, Sendable {
            case reading = "reading the program and deciding"
            case storing = "storing the revision"
            case following = "the revision is stored; the project follows it"
        }

        var phase = Phase.reading
        var since = Date()
        /// From the journal on a publish is waited for, never ended.
        var isStored: Bool { phase != .reading }
    }

    /// A module's project is being put away: its publishes end before their
    /// commit, and no owner is started for it.
    enum PuttingAway {
        case closed(LeaseEnd)
        case discarded
    }

    static func stamp(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    /// Whether the client that made this call has gone: set by the server from
    /// the request's connection. Its answer is then kept, not used up.
    @TaskLocal public static var callerGone: (@Sendable () -> Bool)?

    // MARK: - The clients' calls

    /// `ghidra_publish`. `stored` runs once the revision is there, also when
    /// nobody waits for the answer any more.
    public func publishForClient(_ module: SHA256Digest, by: String?, options: PublishOptions = PublishOptions(),
                                 holder: String? = nil,
                                 stored: @escaping @Sendable () async -> Void = {}) async throws -> Data {
        let holder = holderName(holder)
        return try await clientWork(module, .publish(by: by, reasons: options.entryReasons), holder: holder) {
            let publication = try await self.publish(module, by: by, options: options, holder: holder)
            await stored()
            return try Self.workAnswer(publication)
        }
    }

    /// The dry run of `ghidra_publish`.
    public func previewForClient(_ module: SHA256Digest, entryReasons: [String: String] = [:],
                                 holder: String? = nil) async throws -> Data {
        let holder = holderName(holder)
        return try await clientWork(module, .dryRun(reasons: entryReasons), holder: holder) {
            WorkAnswer(data: try await self.preview(module, entryReasons: entryReasons, holder: holder))
        }
    }

    /// `ghidra_done`; with `discard` nothing is published, so nothing is long.
    public func releaseForClient(_ module: SHA256Digest, by: String?, holder: String? = nil, discard: Bool = false,
                                 stored: @escaping @Sendable () async -> Void = {}) async throws -> Data {
        let holder = holderName(holder)
        if discard {
            let key = WorkKey(module: module, holder: holder, dryRun: false), begun = Date()
            if let kept = keptAnswers[key], kept.call == .discard {
                keptAnswers[key] = nil
                return try kept.told()
            }
            _ = try await release(module, by: by, holder: holder, discard: true)
            var told = PublishAnswer(nil)
            told.proposalsWaiting = await waitingOrNil(module)
            let answer = try Self.encode(told)
            // The lease is gone with it: a repeat would hear only that. Not when the
            // holder has taken the module again meanwhile: its next discard is another.
            if Self.callerGone?() == true || Task.isCancelled, leaseBook.leases[module.hex]?.holder != holder {
                keptAnswers[key] = KeptAnswer(call: .discard, result: .success(answer), planned: begun, ended: Date())
            }
            return answer
        }
        return try await clientWork(module, .done(by: by), holder: holder) {
            let given = try await self.giveBack(module, by: by, holder: holder)
            if given.publication != nil { await stored() }
            return try Self.workAnswer(given.publication, unpublished: given.unpublished, keptInWork: given.unpublished > 0,
                                       waiting: await self.waitingOrNil(module))
        }
    }

    private func waitingOrNil(_ module: SHA256Digest) async -> [WaitingProposal]? {
        let waiting = await proposalsWaiting(module)
        return waiting.isEmpty ? nil : waiting
    }

    private static func workAnswer(_ publication: Publication?, unpublished: Int? = nil,
                                   keptInWork: Bool = false, waiting: [WaitingProposal]? = nil) throws -> WorkAnswer {
        var answer = PublishAnswer(publication)
        answer.proposalsWaiting = waiting
        let left = unpublished ?? publication?.unpublishedWrites ?? 0
        if keptInWork, let open = publication?.unfinished, open.holdsWrites {
            answer.keptInWork = "the revision is stored, and the module's project has not followed it yet "
                + "(\(open.step): \(open.reason)): the module stays in work. Call `ghidra_done` again to finish it and give it back"
            return WorkAnswer(data: try encode(answer), revision: publication?.manifest.reading?.rev,
                              warnings: publication?.warnings ?? [])
        }
        if left > 0 { answer.unpublishedWrites = left }
        if keptInWork {
            answer.keptInWork = "\(left) write(s) came after this done read the program and are not published: "
                + "the module stays in work. Call `ghidra_done` again to publish them and give it back"
        }
        return WorkAnswer(data: try encode(answer), revision: publication?.manifest.reading?.rev,
                          warnings: publication?.warnings ?? [])
    }

    // MARK: - The work

    /// Joins the client's own work, gives it the answer kept for it, or starts
    /// `body` — in this order, and the first two before the right to the module
    /// is asked: a done may have given it back by then (§3, step 3).
    func clientWork(_ module: SHA256Digest, _ call: ClientPublish, holder: String,
                    _ body: @escaping @Sendable () async throws -> WorkAnswer) async throws -> Data {
        let deadline = Date().addingTimeInterval(publishPatience)
        let key = WorkKey(module: module, holder: holder, dryRun: call.isDryRun)
        while true {
            if let mine = call.isDryRun ? dryRuns[key] : publishes[module], mine.call == call, mine.holder == holder {
                return try await wait(for: mine, of: module, until: deadline)
            }
            if keptAnswers[key] != nil, mayHaveLost(module) { dropAnswersOfTheLost(module) }
            if let kept = keptAnswers[key], kept.call == call {
                keptAnswers[key] = nil
                return try kept.told()
            }
            if !call.isDryRun { try requireLease(module, holder: holder) }
            try refuseWhilePublishing(module)
            if call.isDryRun, let mine = dryRuns[key] { throw running(mine, of: module) }
            // A module being made holds the call within the same 40 s, and
            // everything above is asked again after it.
            guard creating[module] != nil else { break }
            try await untilMade(module, patience: max(0, deadline.timeIntervalSinceNow))
        }
        let work = PublishWork(call, holder: holder)
        if call.isDryRun {
            dryRuns[key] = work
        } else {
            publishes[module] = work
            dropKept(module, holder: holder)
        }
        // Not detached: the work keeps who asked for it, whose publication it
        // is (P17), whoever joins it later.
        Task {
            var answer: WorkAnswer?
            let result: Result<Data, Error>
            // The work is a call that runs, to its end (M10): its owner is not
            // stopped for room between two of its steps.
            self.beginCall(module)
            defer { self.endCall(module) }
            do {
                let made = try await Self.$waitsForOwner.withValue(true) {
                    try await self.settleWrites(module)
                    if call.isDryRun, self.workLease(module)?.holder == holder { try self.refuseOnLoss(module) }
                    return try await body()
                }
                answer = made
                if !call.isDryRun { self.lossAnswered(module) }
                result = .success(made.data)
            } catch {
                result = .failure(self.whenPutAway(module, holder: holder, error))
            }
            self.finish(work, key: key, result, answer)
        }
        return try await wait(for: work, of: module, until: deadline)
    }

    private func finish(_ work: PublishWork, key: WorkKey, _ result: Result<Data, Error>, _ answer: WorkAnswer?) {
        let ended = Date()
        work.ended = (result, ended)
        if key.dryRun { dryRuns[key] = nil } else {
            publishes[key.module] = nil
            report(key.module, work.call.words, since: work.since, ended: ended, answer, result)
        }
        if case .failure(let error) = result { work.isStored = (error as? GhidraHostError)?.storedRevision != nil }
        if answer?.revision != nil { work.isStored = true }
        keepUnheard(work, key: key)
    }

    private func report<T>(_ module: SHA256Digest, _ call: String, since: Date, ended: Date, _ answer: WorkAnswer?,
                           _ result: Result<T, Error>) {
        var report = PublishReport(call: call, state: answer?.revision == nil ? "nothing_published" : "stored")
        report.since = Self.stamp(since)
        report.ended = Self.stamp(ended)
        report.revision = answer?.revision
        report.warnings = answer.flatMap { $0.warnings.isEmpty ? nil : $0.warnings }
        if case .failure(let error) = result {
            let stored = (error as? GhidraHostError)?.storedRevision
            report.state = stored == nil ? "refused" : "stored"
            report.revision = stored
            report.reason = "\(error)"
        }
        lastPublishes[module] = report
    }

    /// How a publish of the server's own ended: a client's is reported by its work.
    func reportOwnPublish(_ module: SHA256Digest, since: Date, _ result: Result<Publication, Error>) {
        guard publishes[module] == nil else { return }
        let publication = try? result.get()
        report(module, "publish", since: since, ended: Date(),
               publication.map { WorkAnswer(data: Data(), revision: $0.manifest.reading?.rev, warnings: $0.warnings) }, result)
    }

    /// Kept only when no call is there: one still waiting takes the answer.
    private func keepUnheard(_ work: PublishWork, key: WorkKey) {
        guard work.waiting == 0, !work.heard, let ended = work.ended else { return }
        keptAnswers[key] = KeptAnswer(call: work.call, result: ended.result, planned: work.since, ended: ended.at,
                                      isStored: work.isStored)
    }

    private func wait(for work: PublishWork, of module: SHA256Digest, until deadline: Date) async throws -> Data {
        work.waiting += 1
        defer {
            work.waiting -= 1
            keepUnheard(work, key: WorkKey(module: module, holder: work.holder, dryRun: work.call.isDryRun))
        }
        while true {
            if Self.callerGone?() == true { throw CancellationError() }
            if let ended = work.ended {
                work.heard = true
                return try ended.result.get()
            }
            guard Date() < deadline else { throw running(work, of: module) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// The holder's kept answers of the module go: what it does now is new.
    /// With no holder, everybody's.
    func dropKept(_ module: SHA256Digest, holder: String? = nil) {
        keptAnswers = keptAnswers.filter { $0.key.module != module || (holder != nil && $0.key.holder != holder) }
    }

    /// For the tests.
    func setKept(_ answer: KeptAnswer, module: SHA256Digest, holder: String) {
        keptAnswers[WorkKey(module: module, holder: holder, dryRun: answer.call.isDryRun)] = answer
    }

    /// After a loss a kept dry run or refusal speaks of writes that are gone.
    func dropAnswersOfTheLost(_ module: SHA256Digest) {
        keptAnswers = keptAnswers.filter { $0.key.module != module || $0.value.isStored || $0.value.call == .discard }
    }

    // MARK: - Beside a publish that runs

    /// Refuses a call that may not go beside a publish or a done of the module.
    func refuseWhilePublishing(_ module: SHA256Digest) throws {
        if let work = publishes[module] { throw running(work, of: module) }
        if let progress = publishing[module] {
            throw Self.publishRunning("a publish of the module", since: progress.since, phase: progress.phase.rawValue,
                                      stored: progress.isStored)
        }
    }

    private func running(_ work: PublishWork, of module: SHA256Digest) -> GhidraHostError {
        let progress = work.call.isDryRun ? nil : publishing[module]
        return Self.publishRunning("the \(work.call.words) by \(work.holder)", since: work.since,
                                   phase: progress?.phase.rawValue ?? (work.call.isDryRun ? PublishProgress.Phase.reading.rawValue
                                                                                          : "starting"),
                                   stored: progress?.isStored == true)
    }

    static func publishRunning(_ what: String, since: Date, phase: String, stored: Bool) -> GhidraHostError {
        GhidraHostError(.refused, "busy: \(what) still runs, \(Int(Date().timeIntervalSince(since))) s so far (\(phase)). "
            + (stored ? "Its revision may be stored already. " : "")
            + "It goes on, and nothing was refused. Whoever asked for it repeats the same call at once: the repeat waits "
            + "for it and starts no second one. Any other call of this kind waits until it has ended. "
            + "This is not a defect to report", status: 503, code: "publish_running")
    }

    /// What `ghidra_unpublished` says of the module's publishes.
    struct PublishReport: Codable, Equatable, Sendable {
        var call: String
        /// `running`, `stored`, `nothing_published` or `refused`.
        var state: String
        var phase: String?
        var since: String?
        var ended: String?
        var revision: Int?
        var warnings: [PublishWarning]?
        var reason: String?
    }

    func publishReport(_ module: SHA256Digest) -> PublishReport? {
        let progress = publishing[module]
        if let work = publishes[module] {
            var report = PublishReport(call: work.call.words, state: "running")
            report.phase = progress?.phase.rawValue ?? "starting"
            report.since = Self.stamp(work.since)
            return report
        }
        if let progress {
            var report = PublishReport(call: "publish", state: "running")
            report.phase = progress.phase.rawValue
            report.since = Self.stamp(progress.since)
            return report
        }
        return lastPublishes[module]
    }

    /// The owner's list of unpublished writes with `publish` beside it. While
    /// a publish exports, the owner answers nothing: how it runs is said all
    /// the same, and no owner is waited for or started to say it.
    func unpublishedAnswer(_ module: SHA256Digest, _ path: String) async throws -> Data {
        var object: [String: Any]
        if publishes[module] != nil || publishing[module] != nil {
            object = ["module": module.hex, "note": "the writes cannot be read while the publish has the program"]
            if let record = livingOwner(project(module)),
               let data = try? await Self.call(record.port, "GET", path, timeout: ownerSilence).data,
               let read = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                object = read
            }
        } else {
            let data = try await Self.call(try await owner(of: module).port, "GET", path).data
            guard let read = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return data }
            object = read
        }
        if let report = publishReport(module) {
            object["publish"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(report))
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    // MARK: - Putting the project away

    /// Waits for a publish that has its journal, and finishes one whose project
    /// has not followed: the store's copy of the project, which the next open
    /// unpacks, is then the last revision's. `busy` while a step stays open.
    /// Returns with nothing awaited after the last look.
    func untilFollowed(_ module: SHA256Digest) async throws {
        var tried = false
        while true {
            if publishing[module]?.isStored == true {
                try await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            guard let left = unfinished[module] else { return }
            if tried {
                throw GhidraHostError(.refused, "busy: the module's last publish is stored"
                    + (left.rev.map { " as revision \($0)" } ?? "") + ", and its project has not followed it yet "
                    + "(\(left.step): \(left.reason)). Put away now, the next open would not have that revision's program. "
                    + "Nothing was changed: send the same call again", status: 503)
            }
            tried = true
            unfinished[module]?.at = .distantPast
            _ = try? await owner(of: module)
        }
    }

    /// The works of the module that still run have ended, their owner gone.
    func untilWorkEnded(_ module: SHA256Digest) async {
        while publishing[module] != nil || publishes[module] != nil || dryRuns.keys.contains(where: { $0.module == module }) {
            await Self.pause(nanoseconds: 50_000_000)
        }
    }

    /// The same words to everybody: a work's holder is told of its closed
    /// lease by `whenPutAway`.
    func refuseWhenPuttingAway(_ module: SHA256Digest) throws {
        guard puttingAway[module] != nil else { return }
        throw GhidraHostError(.refused, "busy: the module's working project is being put away. "
                              + "Send the same call again", status: 503)
    }

    /// The error of a work whose module was taken away under it, by what took
    /// it: its owner was stopped, and the failed call says nothing of why.
    private func whenPutAway(_ module: SHA256Digest, holder: String, _ error: Error) -> Error {
        switch puttingAway[module] {
        case .closed(let end)? where end.holder == holder: return closedRefusal(end, module)
        case .closed?, .discarded?:
            return GhidraHostError(.refused, "busy: the module's working project was put away meanwhile, and nothing was "
                                   + "worked out. Send the same call again", status: 503)
        case nil: return error
        }
    }
}
