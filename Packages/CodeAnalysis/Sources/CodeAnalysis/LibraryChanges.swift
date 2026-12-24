import Foundation

// Putting the registry in order (`Design/LIBRARY_REGISTRY_PLAN.md`, "What a
// library function is"): the writes a review makes on the registry itself, not
// through a module's publish. A library function depends on no module: it
// refers to no data but a constant of its library's own source, and calls only
// other library functions. A body that does not qualify goes back to its
// modules, and is not offered again.

/// A body the registry gave back to its modules: what it was and why, so a
/// publish does not offer it again, a module takes its text at its next open,
/// and a wrong decision can be taken back.
public struct LibraryTakenOut: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var kind: String
    public var role: String?
    /// The entry's language: a restore gives it back with the rest.
    public var language: String?
    /// The entry's version that records the taking out, and its last review.
    public var version: Int
    public var entry: SHA256Digest
    public var variant: LibraryVariant
    public var source: LibrarySource
    public var reason: String
    public var by: String?
    public var at: String
}

/// Where a body's constant is defined in its library's own source, as an agent
/// who compared the bytes with the source cites it. The store cannot check
/// this: it only requires that somebody said so, and keeps who.
public struct LibraryCitation: Codable, Equatable, Sendable {
    public var file: String
    public var line: Int
    public var note: String?
    public var by: String?
    public var at: String
    /// The body's other citations: a body with two constants has two. Kept
    /// inside the first so that a build that knows one citation reads the index.
    public var also: [LibraryCitation]?

    /// This citation and the others it holds, each alone.
    public var all: [LibraryCitation] {
        var head = self
        head.also = nil
        return [head] + (also ?? []).flatMap(\.all)
    }

    /// One citation holding the rest; nil when there are none.
    static func holding(_ citations: [LibraryCitation]) -> LibraryCitation? {
        guard var head = citations.first else { return nil }
        head.also = citations.count > 1 ? Array(citations.dropFirst()) : nil
        return head
    }

    func sameLine(as other: LibraryCitation) -> Bool { file == other.file && line == other.line }
}

/// A citation a later call replaced or removed: what it said, and who changed
/// it. The index keeps these, since a citation is no version of an entry.
public struct LibraryCitationChange: Codable, Equatable, Sendable {
    public var action: String
    public var old: LibraryCitation
    public var by: String?
    public var at: String
}

/// What a citation call did to one body. `old` is what it replaced or removed.
public struct LibraryCitationResult: Codable, Equatable, Sendable {
    public var body: String
    public var action: String
    public var old: LibraryCitation?
}

/// What a body refers to outside itself, as the owner reads it from the
/// instructions; the registry decides on it, and it is not part of the review.
public struct LibraryCallee: Codable, Equatable, Sendable {
    public var name: String
    /// The callee's body key; nil for one Function ID cannot hash, or an external.
    public var body: String?
    /// The registry entry the callee is linked to, by its mark; nil for one
    /// that is not, and from an owner that does not say.
    public var entry: String?
    /// Where the callee is in the module; nil for an external, and from an
    /// owner that does not say.
    public var address: String?

    public init(name: String, body: String?, entry: String? = nil, address: String? = nil) {
        self.address = address
        self.name = name
        self.body = body
        self.entry = entry
    }
}

extension LibraryIndex {
    /// What a callee that no publish offers is called: its standing mark, else
    /// the entry of its bytes, else its body key.
    func name(of callee: LibraryCallee) -> String {
        if let id = callee.entry, entries[id] != nil { return id }
        guard let key = callee.body else { return "name:" + callee.name }
        if entries[key] != nil { return key }
        let holders = holders(of: key)
        return holders.count == 1 ? holders[0] : key
    }
}

/// One write on the registry itself.
public struct LibraryChange: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case takeOut = "take_out"
        case restore
        case split
        case cite
    }

    public var action: Action
    public var id: String?
    public var body: String?
    public var name: String?
    public var reason: String?
    public var file: String?
    public var line: Int?
    /// With `cite`: take this file and line away rather than add it.
    public var remove: Bool?

    public init(action: Action, id: String? = nil, body: String? = nil, name: String? = nil, reason: String? = nil,
                file: String? = nil, line: Int? = nil, remove: Bool? = nil) {
        self.action = action
        self.id = id
        self.body = body
        self.name = name
        self.reason = reason
        self.file = file
        self.line = line
        self.remove = remove
    }
}

extension LibraryProposal {
    /// What the body calls, as registry numbers where the registry holds the
    /// callee — the entry its mark names, or the one entry holding its body —
    /// and as its body key where it does not yet: sorted, each once. Nil from
    /// an owner that does not list callees.
    /// `entering` says which entry each function offered in the same publish
    /// is after the write.
    public func calls(in index: LibraryIndex, entering: LibraryEntering = .init()) -> [String]? {
        guard callees != nil else { return nil }
        return Array(Set(calledOutside.map { callee -> String in
            entering.id(of: callee, in: index) ?? index.name(of: callee)
        })).sorted()
    }

    /// The callees without the function itself: the code keeps a call to
    /// itself inside the body (`LibraryCode.build`), so it never names it
    /// (issue e4c7b60d); another copy linked to the same entry is itself too.
    /// An owner that gives no address says itself by the body.
    var calledOutside: [LibraryCallee] {
        let own = Set([body.key, basedOn].compactMap { $0 })
        return (callees ?? []).filter { callee in
            if let there = callee.address { return there != address && (basedOn == nil || callee.entry != basedOn) }
            return !own.contains(callee.entry ?? "") && !own.contains(callee.body ?? "")
        }
    }

    /// The new bodies of one publish that can enter together: each one's
    /// callees are held or are among them. So a function and its callee enter in
    /// one publish, and a pair that call each other enter as a pair: neither
    /// depends on anything but the other. A body with a refusal of its own, or a
    /// name another entry holds, does not enter, and neither does what calls it.
    static func admitted(_ proposals: [LibraryProposal], in index: LibraryIndex) -> Set<String> {
        let kinds = Dictionary(proposals.map { ($0.body.key, $0.kind) }, uniquingKeysWith: { first, _ in first })
        var admitted = Set(proposals.filter { proposal in
            index.holders(of: proposal.body.key).isEmpty
                && !index.entries.values.contains { $0.name == proposal.name }
                && proposal.refusal(in: index, admitted: Set(proposals.map(\.body.key)), admittedKinds: kinds) == nil
        }.map(\.body.key))
        var changed = true
        while changed {
            changed = false
            for proposal in proposals where admitted.contains(proposal.body.key) {
                if proposal.refusal(in: index, admitted: admitted, admittedKinds: kinds) != nil {
                    admitted.remove(proposal.body.key)
                    changed = true
                }
            }
        }
        return admitted
    }

    /// Why this body cannot be a library function, nil when it can. A proposal
    /// that does not say what it refers to is not judged on it. `admitted` are
    /// the bodies entering with it, which count as held.
    func refusal(in index: LibraryIndex, admitted: Set<String> = [],
                 admittedKinds: [String: String] = [:]) -> LibraryWriteResult.NotLibrary? {
        if let out = index.takenOut?[body.key] {
            return .init(address: address, name: name, body: body.key, why: "taken_out", reason: out.reason,
                         reasonOf: out.source)
        }
        if index.declaredLibraries[kind] == nil {
            return .init(address: address, name: name, body: body.key, why: "library")
        }
        func held(_ callee: LibraryCallee) -> String? {
            if let id = callee.entry, let entry = index.entries[id] { return entry.kind }
            guard let key = callee.body else { return nil }
            if key == body.key { return kind }
            let entering = admitted.contains(key) ? admittedKinds[key] ?? kind : nil
            return entering ?? index.bodies[key].flatMap { index.entries[$0]?.kind }
        }
        let foreign = (callees ?? []).filter { held($0) == nil }
        if !foreign.isEmpty {
            return .init(address: address, name: name, body: body.key, why: "callee", callees: foreign.map(\.name))
        }
        let forbidden = (callees ?? []).filter { callee in held(callee).map { !index.mayCall(kind, $0) } ?? false }
        if !forbidden.isEmpty {
            return .init(address: address, name: name, body: body.key, why: "dependency", callees: forbidden.map(\.name))
        }
        if let data = dataReferences, !data.isEmpty, index.sources?[body.key] == nil {
            let described = (globals ?? []).filter { data.contains($0.offset) }
            return .init(address: address, name: name, body: body.key, why: "data", data: data,
                         globals: described.isEmpty ? nil : described)
        }
        return nil
    }
}

extension ContentStore {
    /// Apply one change. `dryRun` answers the same and writes nothing.
    @discardableResult
    public func changeLibrary(_ change: LibraryChange, by: String?, changedFrom: SHA256Digest? = nil,
                              dryRun: Bool = false) throws -> LibraryWriteResult {
        try changing("a change of the registry") { store in
            switch change.action {
            case .takeOut: return try store.takeOutOfLibrary(change, by: by, changedFrom: changedFrom, dryRun: dryRun)
            case .restore: return try store.restoreToLibrary(change, by: by, changedFrom: changedFrom, dryRun: dryRun)
            case .split: return try store.splitLibraryEntry(change, by: by, changedFrom: changedFrom, dryRun: dryRun)
            case .cite: return try store.citeLibrarySource(change, by: by, dryRun: dryRun)
            }
        }
    }

    private func required(_ reason: String?, _ what: String) throws -> String {
        let why = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !why.isEmpty else { throw CodeAnalysisError.analysisMismatch("\(what) needs a reason") }
        return why
    }

    /// The bodies named leave the registry; with none named, the whole entry
    /// does, and its name is free. The history stays under the entry's id.
    private func takeOutOfLibrary(_ change: LibraryChange, by: String?, changedFrom: SHA256Digest?, dryRun: Bool) throws -> LibraryWriteResult {
        let why = try required(change.reason, "taking a body out of the registry")
        guard let id = change.id else { throw CodeAnalysisError.analysisMismatch("name the entry by `id`") }
        return try withLock {
            var index = try libraryIndex()
            // Already out: this corrects what its reason says.
            let already = (index.takenOut ?? [:]).filter { $0.value.id == id && (change.body == nil || change.body == $0.key) }
            if !already.isEmpty, change.body != nil || index.entries[id] == nil {
                return try correctTakeOutReason(already, why: why, by: by, changedFrom: changedFrom, in: &index, dryRun: dryRun)
            }
            guard var entry = index.entries[id] else {
                throw CodeAnalysisError.analysisMismatch("the registry holds no entry \(id)")
            }
            if let body = change.body, !entry.variants.contains(where: { $0.body.key == body }) {
                throw CodeAnalysisError.analysisMismatch("the entry \(id) has no body \(body)")
            }
            let leaving = entry.variants.filter { change.body == nil || $0.body.key == change.body }
            // What was taken out is kept by its body key, and would take every
            // function of that key out: so not a body other entries hold too,
            // calling other functions.
            if let shared = leaving.first(where: { index.holders(of: $0.body.key).count > 1 }) {
                throw CodeAnalysisError.analysisMismatch(
                    "the body \(shared.body.key) is held by \(index.holders(of: shared.body.key).joined(separator: ", ")), "
                    + "entries told apart by what they call; taking one of them out is not supported yet: "
                    + "report it with ghidra_report_issue")
            }
            let now = Timestamps.now()
            entry.version += 1
            var history = try libraryHistory(id: id) ?? LibraryHistory(id: id, versions: [])
            let what = change.body.map { "body \($0) taken out" } ?? "taken out"
            history.versions.append(LibraryVersion(version: entry.version, entry: entry.entry, source: entry.source,
                                                   reason: "\(what): \(why)", recordedAt: now, changedFrom: changedFrom))
            var out = index.takenOut ?? [:]
            for variant in leaving {
                let key = variant.body.key
                out[key] = LibraryTakenOut(id: id, name: entry.name, kind: entry.kind, role: entry.role, language: entry.language,
                                           version: entry.version, entry: entry.entry, variant: variant,
                                           source: entry.source, reason: why, by: by, at: now)
                index.release(key, from: id)
            }
            index.takenOut = out
            entry.variants.removeAll { variant in leaving.contains { $0.body == variant.body } }
            index.entries[id] = entry.variants.isEmpty ? nil : entry
            var result = LibraryWriteResult()
            result.takenOut = [.init(id: id, name: entry.name, version: entry.version)]
            if dryRun { return result }
            try atomicWrite(try encoder.encode(history), to: libraryHistoryURL(id))
            result.noteRelinked(try putLibraryIndex(index))
            return result
        }
    }

    /// A take-out's reason that turned out wrong is corrected, and history keeps
    /// what it said. Nothing else moves: the body stays out, at its version.
    private func correctTakeOutReason(_ bodies: [String: LibraryTakenOut], why: String, by: String?,
                                      changedFrom: SHA256Digest?, in index: inout LibraryIndex,
                                      dryRun: Bool) throws -> LibraryWriteResult {
        var result = LibraryWriteResult()
        var taken: [LibraryWriteResult.Change] = []
        for (key, out) in bodies.sorted(by: { $0.key < $1.key }) {
            taken.append(.init(id: out.id, name: out.name, version: out.version))
            guard !dryRun else { continue }
            var history = try libraryHistory(id: out.id) ?? LibraryHistory(id: out.id, versions: [])
            history.versions.append(LibraryVersion(version: out.version, entry: out.entry, source: out.source,
                                                   reason: "reason corrected: \(why) (it said: \(out.reason))",
                                                   recordedAt: Timestamps.now(), changedFrom: changedFrom))
            try atomicWrite(try encoder.encode(history), to: libraryHistoryURL(out.id))
            var corrected = out
            corrected.reason = why
            corrected.by = by
            index.takenOut?[key] = corrected
        }
        result.takenOut = taken
        if !dryRun { try putLibraryIndex(index) }
        return result
    }

    /// A body taken out by a wrong decision comes back to its entry.
    private func restoreToLibrary(_ change: LibraryChange, by: String?, changedFrom: SHA256Digest?, dryRun: Bool) throws -> LibraryWriteResult {
        let why = try required(change.reason, "restoring a body to the registry")
        guard let body = change.body else { throw CodeAnalysisError.analysisMismatch("name the `body` to restore") }
        return try withLock {
            var index = try libraryIndex()
            guard let out = index.takenOut?[body] else {
                throw CodeAnalysisError.analysisMismatch("the body \(body) was not taken out of the registry")
            }
            // The body comes back from the module the restore is asked from, when
            // that module holds it: that module's function is the one shown to be
            // this entry's, not the one it was taken out with (issue 55382e47).
            var variant = out.variant
            var source = out.source
            if let module = changedFrom, let manifest = try analysis(module: module),
               let function = try? artifact(for: manifest).functions.first(where: { $0.body == body }) {
                variant.module = module
                source = LibrarySource(module: module, address: function.entry.description,
                                       rev: manifest.reading?.rev, by: by)
            }
            var entry: LibraryIndexEntry
            // `name`: the entry comes back under the name the function has now,
            // when another entry took its old one since (issue cd692d8f).
            let wanted = change.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            var renamed: Data?
            if var held = index.entries[out.id] {
                if let wanted, !wanted.isEmpty, wanted != held.name {
                    throw CodeAnalysisError.analysisMismatch(
                        "the body \(body) rejoins the entry \(out.id), \(held.name), which is still there: a `name` "
                        + "is for an entry that comes back on its own; rename the entry with a review instead")
                }
                held.variants.append(variant)
                entry = held
            } else {
                let name = wanted.flatMap { $0.isEmpty ? nil : $0 } ?? out.name
                guard !LibraryEntryReview.isPlaceholder(name) else {
                    throw CodeAnalysisError.analysisMismatch("\(name) is not a name a review gives")
                }
                if let other = index.entries.first(where: { $0.value.name == name }) {
                    throw CodeAnalysisError.analysisMismatch(
                        "the entry \(other.key) holds the name \(name) now: restore with `name`, the name the "
                        + "function has now, or rename one of them first")
                }
                var stored = out.entry
                let text = try restoredText(of: out)
                if name != out.name || text != nil {
                    guard var review = try JSONSerialization.jsonObject(with: try object(out.entry)) as? [String: Any] else {
                        throw CodeAnalysisError.analysisMismatch("the taken-out review of \(body) is not an object")
                    }
                    if let text { review.merge(text) { _, new in new } }
                    if name != out.name { Self.rename(&review, from: out.name, to: name) }
                    let data = try JSONSerialization.data(withJSONObject: review, options: [.sortedKeys, .withoutEscapingSlashes])
                    stored = SHA256Digest(data: data)
                    renamed = data
                }
                entry = LibraryIndexEntry(version: out.version, entry: stored, name: name, kind: out.kind,
                                          source: source, variants: [variant], role: out.role, language: out.language)
            }
            entry.version += 1
            index.entries[out.id] = entry
            index.hold(body, by: out.id)
            index.takenOut?[body] = nil
            var history = try libraryHistory(id: out.id) ?? LibraryHistory(id: out.id, versions: [])
            history.versions.append(LibraryVersion(version: entry.version, entry: entry.entry, source: entry.source,
                                                   reason: "body \(body) restored: \(why)", recordedAt: Timestamps.now(), changedFrom: changedFrom))
            try learnRestoredCode(of: body, entry: out.id, from: changedFrom, in: &index, dryRun: dryRun)
            var result = LibraryWriteResult()
            result.updated = [.init(id: out.id, name: entry.name, version: entry.version)]
            if dryRun { return result }
            if let renamed { _ = try putObject(renamed) }
            try atomicWrite(try encoder.encode(history), to: libraryHistoryURL(out.id))
            result.noteRelinked(try putLibraryIndex(index))
            return result
        }
    }

    /// A body restored has its code (S4): the record's, or, for one taken out
    /// before records kept it, the code of the function the restore is asked for.
    private func learnRestoredCode(of body: String, entry id: String, from module: SHA256Digest?,
                                   in index: inout LibraryIndex, dryRun: Bool) throws {
        guard let position = index.entries[id]?.variants.firstIndex(where: { $0.body.key == body }),
              index.entries[id]?.variants[position].code == nil else { return }
        if let module, let manifest = try analysis(module: module) {
            let export = ModuleFormat.Export(try object(manifest.artifact.sha256))
            let found = ModuleFormat.teachings(export, index: index, code: try libraryCode(for: export, index: index), from: module)
            if let teaching = found.first(where: { $0.id == id && $0.variant.body.key == body }) {
                index.entries[id]?.variants[position].code = dryRun ? SHA256Digest(data: teaching.code) : try putObject(teaching.code)
                return
            }
        }
        throw CodeAnalysisError.analysisMismatch(
            "the registry has no code of the body \(body), and an entry has its code: ask for the restore from a module "
            + "whose published analysis has this function as its own")
    }

    /// The C a taken-out review with none had in an earlier version of its
    /// entry, under the same name and head: what a restore puts back with it,
    /// so the entry does not come back with no text (issue 6feea19a). Nil when
    /// the review holds its C, or no version under its head held any.
    private func restoredText(of out: LibraryTakenOut) throws -> [String: Any]? {
        guard let review = try JSONSerialization.jsonObject(with: try object(out.entry)) as? [String: Any],
              review["function"] == nil, let history = try libraryHistory(id: out.id) else { return nil }
        for version in history.versions.reversed() where version.entry != out.entry {
            guard let data = try? object(version.entry),
                  let earlier = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let function = earlier["function"] as? [String: Any], function["c"] is String,
                  earlier["name"] as? String == review["name"] as? String,
                  earlier["signature"] as? String == review["signature"] as? String else { continue }
            var text: [String: Any] = ["function": function]
            if review["equates"] == nil, let equates = earlier["equates"] { text["equates"] = equates }
            return text
        }
        return nil
    }

    /// A different body is a different function: one of an entry's bodies
    /// becomes an entry of its own, under the name its code earns, starting
    /// from the review they shared. The body the entry is keyed by stays: give
    /// it its narrower name with a rename, and split the others off.
    private func splitLibraryEntry(_ change: LibraryChange, by: String?, changedFrom: SHA256Digest?, dryRun: Bool) throws -> LibraryWriteResult {
        let why = try required(change.reason, "splitting a library entry")
        guard let id = change.id, let key = change.body, let wanted = change.name else {
            throw CodeAnalysisError.analysisMismatch("splitting takes `id`, `body` and `name`")
        }
        let name = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !LibraryEntryReview.isPlaceholder(name) else {
            throw CodeAnalysisError.analysisMismatch("\(name) is not a name a review gives")
        }
        return try withLock {
            var index = try libraryIndex()
            guard var entry = index.entries[id] else {
                throw CodeAnalysisError.analysisMismatch("the registry holds no entry \(id)")
            }
            guard let variant = entry.variants.first(where: { $0.body.key == key }) else {
                throw CodeAnalysisError.analysisMismatch("the entry \(id) has no body \(key)")
            }
            guard entry.variants.count > 1 else {
                throw CodeAnalysisError.analysisMismatch("\(key) is the entry's only body: propose the entry under another name instead")
            }
            guard key != id, index.entries[key] == nil else {
                throw CodeAnalysisError.analysisMismatch(
                    "\(key) is the body the entry is keyed by: propose the entry under another name, and split its other bodies off")
            }
            if let other = index.entries.first(where: { $0.value.name == name }) {
                throw CodeAnalysisError.analysisMismatch(
                    "the entry \(other.key) holds the name \(name): propose that one under another name first, if the review finds it should")
            }
            guard var review = try JSONSerialization.jsonObject(with: try object(entry.entry)) as? [String: Any] else {
                throw CodeAnalysisError.analysisMismatch("the entry \(id)'s review is not an object")
            }
            Self.rename(&review, from: entry.name, to: name)
            review["body"] = ["size": variant.body.size, "full": variant.body.full, "specific": variant.body.specific]
            review["constants"] = nil
            let data = try JSONSerialization.data(withJSONObject: review, options: [.sortedKeys, .withoutEscapingSlashes])
            let now = Timestamps.now()
            let digest = SHA256Digest(data: data)
            // All that is known of the body goes with it: what tells it from the
            // same bytes elsewhere does too. Its codes told it from the entry's first.
            var alone = variant
            alone.codes = nil
            let new = LibraryIndexEntry(version: 1, entry: digest, name: name, kind: entry.kind, source: entry.source,
                                        variants: [alone], role: entry.role, language: entry.language)
            let newHistory = LibraryHistory(id: key, versions: [
                LibraryVersion(version: 1, entry: digest, source: entry.source,
                               reason: "split from \(id) (\(entry.name)): \(why)", recordedAt: now, changedFrom: changedFrom)
            ])
            entry.version += 1
            entry.variants.removeAll { $0.body.key == key }
            var history = try libraryHistory(id: id) ?? LibraryHistory(id: id, versions: [])
            history.versions.append(LibraryVersion(version: entry.version, entry: entry.entry, source: entry.source,
                                                   reason: "body \(key) split off as \(name): \(why)", recordedAt: now, changedFrom: changedFrom))
            var result = LibraryWriteResult()
            result.added = [.init(id: key, name: name, version: 1)]
            result.updated = [.init(id: id, name: entry.name, version: entry.version)]
            if dryRun { return result }
            _ = try putObject(data)
            index.entries[id] = entry
            index.entries[key] = new
            index.release(key, from: id)
            index.hold(key, by: key)
            // The new history first: a stop between the writes leaves a history nothing names, never a loss.
            try atomicWrite(try encoder.encode(newHistory), to: libraryHistoryURL(key))
            try atomicWrite(try encoder.encode(history), to: libraryHistoryURL(id))
            result.noteRelinked(try putLibraryIndex(index))
            return result
        }
    }

    /// Where a body's constant is defined, for a body the registry holds or
    /// one about to be offered: it is what lets a body with a data reference in.
    private func citeLibrarySource(_ change: LibraryChange, by: String?, dryRun: Bool) throws -> LibraryWriteResult {
        let file = change.file?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !file.isEmpty, let line = change.line, line > 0 else {
            throw CodeAnalysisError.analysisMismatch("a citation takes the source `file` and its `line`")
        }
        return try withLock {
            var index = try libraryIndex()
            var keys: [String] = []
            if let id = change.id {
                guard let entry = index.entries[id] else {
                    throw CodeAnalysisError.analysisMismatch("the registry holds no entry \(id)")
                }
                keys = entry.variants.map(\.body.key)
            }
            if let body = change.body {
                guard body.split(separator: "-").count == 3 else {
                    throw CodeAnalysisError.analysisMismatch("\(body) is not a body key")
                }
                if change.id != nil, !keys.contains(body) {
                    throw CodeAnalysisError.analysisMismatch("the entry \(change.id ?? "") has no body \(body)")
                }
                keys = [body]
            }
            guard !keys.isEmpty else { throw CodeAnalysisError.analysisMismatch("name an `id` or a `body`") }
            var sources = index.sources ?? [:]
            var changes = index.sourceChanges ?? [:]
            var results: [LibraryCitationResult] = []
            let now = Timestamps.now()
            let cited = LibraryCitation(file: file, line: line, note: change.reason, by: by, at: now)
            for key in keys {
                var held = sources[key]?.all ?? []
                let at = held.firstIndex { $0.sameLine(as: cited) }
                if change.remove == true {
                    guard let at else {
                        throw CodeAnalysisError.analysisMismatch("\(key) has no citation of \(file):\(line)")
                    }
                    changes[key, default: []].append(.init(action: "removed", old: held[at], by: by, at: now))
                    results.append(.init(body: key, action: "removed", old: held[at]))
                    held.remove(at: at)
                } else if let at {
                    changes[key, default: []].append(.init(action: "replaced", old: held[at], by: by, at: now))
                    results.append(.init(body: key, action: "replaced", old: held[at]))
                    held[at] = cited
                } else {
                    results.append(.init(body: key, action: "added", old: nil))
                    held.append(cited)
                }
                sources[key] = LibraryCitation.holding(held)
            }
            index.sources = sources
            index.sourceChanges = changes.isEmpty ? nil : changes
            var result = LibraryWriteResult()
            result.cited = keys
            result.citations = results
            if !dryRun { try putLibraryIndex(index) }
            return result
        }
    }
}
