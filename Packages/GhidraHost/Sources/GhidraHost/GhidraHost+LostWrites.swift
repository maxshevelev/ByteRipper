import CodeAnalysis
import Foundation

/// Writes an owner ended without saving (`Design/TOOL_CONTRACTS.md` §2.2, W2
/// and W3). The owner puts a loss down as it starts, in `writes-losses`
/// beside the project; the host tells it to the module's holder and keeps in
/// `writes-told` which it told. Until then the holder's writes, publishes, dry
/// runs and dones are refused.
extension GhidraHost {
    struct LostWrites: Codable, Equatable, Sendable {
        struct Write: Codable, Equatable, Sendable {
            var number: Int
            var kind: String
            var holder: String?
            var places: [String]
            var types: [String]?
            var outside: Bool?
        }

        var id: String
        var at: String
        var count: Int
        /// Those the record knew: fewer than `count` for a project of an earlier build.
        var writes: [Write]
    }

    /// What became of a loss, by its id.
    struct LossTold: Codable, Equatable, Sendable {
        /// The module's last revision as the loss was told: it is shown until the next.
        var revision: Int?
        /// A write was done or a publish ended since: a take repeats it no more.
        var answered = false
    }

    private struct LossesFile: Codable { var losses: [LostWrites] }
    private struct RecordFile: Decodable {
        struct Write: Decodable { var number: Int }
        var number: Int
        var writes: [Write]
    }

    private static let lossesName = "writes-losses", toldName = "writes-told", recordName = "write-record"

    private func file<T: Decodable>(_ name: String, of module: SHA256Digest, as type: T.Type) throws -> T? {
        let url = project(module).folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: url)) } catch {
            throw GhidraHostError(.project, "the record of the module's writes cannot be read (\(url.path): \(error)): "
                                  + "nothing was done", status: 500, code: "failed")
        }
    }

    private func losses(_ module: SHA256Digest) throws -> [(loss: LostWrites, told: LossTold?)] {
        guard let all = try file(Self.lossesName, of: module, as: LossesFile.self)?.losses, !all.isEmpty else { return [] }
        let told = try file(Self.toldName, of: module, as: [String: LossTold].self) ?? [:]
        return all.map { ($0, told[$0.id]) }
    }

    private func keepTold(_ told: [String: LossTold], of module: SHA256Digest) throws {
        try JSONEncoder().encode(told).write(to: project(module).folder.appendingPathComponent(Self.toldName), options: .atomic)
    }

    /// The writes the record holds and no owner has settled: no owner lives, and
    /// the last one left them without a save. How many of them are lost only the
    /// next owner can say.
    func unsettledWrites(_ module: SHA256Digest) throws -> Int? {
        livingOwner(project(module)) == nil ? try unsavedWrites(module) : nil
    }

    /// The module's count of writes as its record has it, whether an owner lives
    /// or not; nil when the last save holds them all.
    func unsavedWrites(_ module: SHA256Digest) throws -> Int? {
        guard let record = try file(Self.recordName, of: module, as: RecordFile.self), !record.writes.isEmpty else { return nil }
        return record.number
    }

    /// `settleWrites` before a write of `holder`: a call may ask for a loss once, before its owner starts.
    func settleWritesOf(_ holder: String?, _ module: SHA256Digest) async throws {
        // Before the right to write is asked, and for nobody who has none.
        if workLease(module)?.holder == holderName(holder) { try await settleWrites(module) }
    }

    /// Starts the module's owner when only it can say whether writes were lost.
    func settleWrites(_ module: SHA256Digest) async throws {
        if try unsettledWrites(module) != nil { _ = try await owner(of: module) }
    }

    func untoldLosses(_ module: SHA256Digest) throws -> [LostWrites] {
        try losses(module).filter { $0.told == nil }.map(\.loss)
    }

    /// Whether the server's own job has to pass the module over, and an answer
    /// planned before now may speak of writes that are gone.
    func mayHaveLost(_ module: SHA256Digest) -> Bool {
        do { return try unsettledWrites(module) != nil || !untoldLosses(module).isEmpty } catch { return true }
    }

    /// W3: nothing is built on a loss unseen.
    /// `stored` is the revision the same call has just stored.
    func refuseOnLoss(_ module: SHA256Digest, stored: Int? = nil) throws {
        let untold = try untoldLosses(module)
        guard !untold.isEmpty else { return }
        let count = untold.reduce(0) { $0 + $1.count }
        let done = stored.map { "revision \($0) is stored, and the module was not given back" } ?? "nothing was done"
        var refusal = GhidraHostError(.refused, "\(count) write(s) of this module were lost: the Ghidra that held it ended "
            + "before it had saved them (\(untold.map(\.at).joined(separator: ", "))). \(Self.places(of: untold)) What you have "
            + "read of them is newer than the program, so \(done). Take the module again (`ghidra_take`): it "
            + "answers every lost write. The session that holds the lease does this, not its subagent; then read those "
            + "places and write them again", status: 409, code: "writes_lost")
        refusal.storedRevision = stored
        refusal.names = Array(Set(untold.flatMap(\.writes).flatMap(\.places))).sorted()
        throw refusal
    }

    private static func places(of losses: [LostWrites]) -> String {
        var kinds: [String: Set<String>] = [:]
        for write in losses.flatMap(\.writes) {
            for place in write.places { kinds[place, default: []].insert(write.kind) }
        }
        guard !kinds.isEmpty else { return "Where they were is not known." }
        let rows = kinds.keys.sorted().prefix(40).map { "\($0) (\(kinds[$0]!.sorted().joined(separator: ", ")))" }
        return "Places: " + rows.joined(separator: "; ") + (kinds.count > 40 ? "; and \(kinds.count - 40) more." : ".")
    }

    /// `ghidra_take`: the lease, with `writes_lost` when writes were. Telling
    /// ends the refusal for everyone who shares the holder's name.
    public func takeForClient(_ module: SHA256Digest, holder: String? = nil) async throws -> Data {
        let lease = try await take(module, holder: holder)
        try await settleWrites(module)
        try requireSameLease(module, lease, lossAllowed: true)
        let waiting = await proposalsWaiting(module)
        var data = try JSONEncoder().encode(lease)
        if !waiting.isEmpty { data = Self.merging(data, ["proposals_waiting": try Self.plain(waiting)]) }
        let open = try losses(module).filter { $0.told?.answered != true }
        guard !open.isEmpty, var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return data }
        object["writes_lost"] = try Self.shown(open.map(\.loss))
        let answer = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        var told = try file(Self.toldName, of: module, as: [String: LossTold].self) ?? [:]
        let revision = try project(module).state().published?.rev
        for each in open where told[each.loss.id] == nil { told[each.loss.id] = LossTold(revision: revision) }
        try keepTold(told, of: module)
        return answer
    }

    /// A write was done, or a publish or a done ended without a refusal.
    func lossAnswered(_ module: SHA256Digest) {
        guard let all = try? losses(module), all.contains(where: { $0.told?.answered == false }),
              var told = try? file(Self.toldName, of: module, as: [String: LossTold].self) else { return }
        for id in told.keys { told[id]?.answered = true }
        try? keepTold(told, of: module)
    }

    /// The losses shown with the module: until its next revision.
    private func shownLosses(_ module: SHA256Digest) -> [LostWrites] {
        guard let all = try? losses(module), !all.isEmpty else { return [] }
        let revision = (try? project(module).state())?.published?.rev
        return all.filter { $0.told == nil || $0.told?.revision == revision }.map(\.loss)
    }

    /// The row of `ghidra_modules`.
    func lossSummary(_ module: SHA256Digest) -> String? {
        let shown = shownLosses(module)
        return shown.isEmpty ? nil : shown.map { "\($0.at): \($0.count) writes were not saved when the owner ended" }
            .joined(separator: "\n")
    }

    /// A read's answer while a loss is untold carries how many and when;
    /// `ghidra_unpublished` every lost write, until the next revision.
    func withLosses(_ data: Data, _ module: SHA256Digest, full: Bool) -> Data {
        let losses = full ? shownLosses(module) : (try? untoldLosses(module)) ?? []
        guard !losses.isEmpty, var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return data }
        if full, let shown = try? Self.shown(losses) {
            object["writes_lost"] = shown
        } else {
            object["writes_lost"] = ["count": losses.reduce(0) { $0 + $1.count }, "at": losses.map(\.at), "next": "ghidra_take"]
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? data
    }

    private static func shown(_ losses: [LostWrites]) throws -> [String: Any] {
        ["count": losses.reduce(0) { $0 + $1.count },
         "losses": try JSONSerialization.jsonObject(with: JSONEncoder().encode(losses)),
         "note": "these writes are not in the program: read each place and write it again. `outside` marks one whose effect "
             + "on the shared types, the registries or a proposal stands"]
    }
}
