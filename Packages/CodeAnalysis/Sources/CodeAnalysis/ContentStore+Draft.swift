import Foundation

/// What would be written to a store, kept in memory: every file written and
/// removed, and what was read to decide it. A store with a draft reads its own
/// writes first and the folder under them, so whatever runs on it — the
/// registry's decision, a revision's number, the links in other modules —
/// answers exactly as it would after writing, and the folder stays as it is.
public final class StoreDraft: @unchecked Sendable {
    /// A file's state: its SHA-256, or nil for none.
    typealias State = String?

    private let lock = NSLock()
    private var files: [String: Data?] = [:]
    private var order: [String] = []
    /// The folder's own state of each file and listing read, as first read. A
    /// file that was not there and a listing count: a writer that adds what
    /// the plan did not see has changed its ground.
    private var read: [String: State] = [:]

    init() {}

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// The draft's own state of a file: nil when it says nothing of it.
    func file(_ path: String) -> Data?? {
        locked { files[path] }
    }

    func write(_ data: Data?, to path: String) {
        locked {
            if files.updateValue(data, forKey: path) == nil { order.append(path) }
        }
    }

    func saw(_ path: String, _ state: @autoclosure () -> State) {
        if locked({ read[path] != nil }) { return }
        let state = state()
        locked { if read[path] == nil { read[path] = .some(state) } }
    }

    /// The files written or removed, in the order each first was.
    var written: [(path: String, data: Data?)] {
        locked { order.map { ($0, files[$0] ?? nil) } }
    }

    var seen: [String: State] { locked { read } }
}

/// One file a publish replaces: what stood there when it was decided, and what
/// is to stand there, both as a SHA-256, nil for no file.
public struct StagedFile: Codable, Equatable, Sendable {
    /// From the store's root.
    public var path: String
    public var before: String?
    public var after: String?
}

extension ContentStore {
    /// This store with every write kept in a draft of its own.
    public func drafting() -> ContentStore {
        var store = self
        store.draft = StoreDraft()
        return store
    }

    // MARK: - Files

    func readFile(_ url: URL) throws -> Data {
        guard let draft else { return try Data(contentsOf: url) }
        if let drafted = draft.file(url.path) {
            guard let drafted else { throw CocoaError(.fileReadNoSuchFile) }
            return drafted
        }
        let data = try? Data(contentsOf: url)
        note(url, data)
        guard let data else { return try Data(contentsOf: url) }
        return data
    }

    func hasFile(_ url: URL) -> Bool {
        guard let draft else { return FileManager.default.fileExists(atPath: url.path) }
        if let drafted = draft.file(url.path) { return drafted != nil }
        let found = FileManager.default.fileExists(atPath: url.path)
        note(url, found ? try? Data(contentsOf: url) : nil)
        return found
    }

    func removeFile(_ url: URL) throws {
        guard let draft else { return try FileManager.default.removeItem(at: url) }
        write(nil, to: url, in: draft)
    }

    /// What a file held before the draft's write is ground too, read or not:
    /// another writer's change of it is not written over.
    func write(_ data: Data?, to url: URL, in draft: StoreDraft) {
        if draft.file(url.path) == nil { note(url, try? Data(contentsOf: url)) }
        draft.write(data, to: url.path)
    }

    /// An object never changes under its name: what counts of it is that it is
    /// there, for a collection may take one nothing names yet.
    private func note(_ url: URL, _ data: Data?) {
        guard !isObject(url.path) else {
            if data != nil { noteObject(url) }
            return
        }
        draft?.saw(url.path, data.map { SHA256Digest(data: $0).hex })
    }

    func noteObject(_ url: URL) { draft?.saw(url.path, Self.present) }

    private static let present = "present"

    private func isObject(_ path: String) -> Bool { path.hasPrefix(objectsURL.path + "/") }

    /// The names in a folder that do not begin with a dot, with the draft's.
    func names(in url: URL) -> [String] {
        let found = ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".") }
        guard let draft else { return found }
        if url.path != objectsURL.path { draft.saw(url.path + "/", Self.digest(ofNames: found)) }
        var names = Set(found)
        let prefix = url.path + "/"
        for (path, data) in draft.written where path.hasPrefix(prefix) {
            let rest = path.dropFirst(prefix.count).split(separator: "/", maxSplits: 1)
            guard let first = rest.first else { continue }
            if data != nil { names.insert(String(first)) } else if rest.count == 1 { names.remove(String(first)) }
        }
        return names.sorted()
    }

    // MARK: - A draft made the store's

    /// The draft's files put beside their places, for `applyStaged` to set in
    /// one after another: the objects into the store, which nothing names yet,
    /// the rest under the journal `id`. `last` is the file whose writing makes
    /// the rest a reader's, the module's analysis.
    private func stage(id: String, last: URL?) throws -> (files: [StagedFile], objects: [SHA256Digest]) {
        guard let draft else { throw CodeAnalysisError.analysisMismatch("a store without a draft has nothing to stage") }
        var real = self
        real.draft = nil
        let folder = try real.stagedFolder(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var files: [StagedFile] = [], objects: [SHA256Digest] = []
        let root = self.root.path + "/", objectFolder = objectsURL.path + "/"
        for (path, data) in draft.written {
            if path.hasPrefix(objectFolder) {
                guard let data, let digest = SHA256Digest(hex: String(path.dropFirst(objectFolder.count))) else { continue }
                let url = real.objectURL(digest)
                // One that is there and drafted all the same was damaged when the draft was made.
                if !real.hasFile(url) || !real.isSound(digest) {
                    try real.atomicWrite(data, to: url)
                }
                objects.append(digest)
                continue
            }
            guard path.hasPrefix(root) else {
                throw CodeAnalysisError.analysisMismatch("\(path) is no file of this store")
            }
            let before = real.standing(path)
            let after = data.map { SHA256Digest(data: $0).hex }
            if before == after { continue }
            if let data, let after { try real.atomicWrite(data, to: folder.appendingPathComponent(after)) }
            files.append(StagedFile(path: String(path.dropFirst(root.count)), before: before, after: after))
        }
        if let last, let at = files.firstIndex(where: { root + $0.path == last.path }) {
            files.append(files.remove(at: at))
        }
        return (files, objects)
    }

    /// The draft made the store's, in one hold of the store's lock: what the
    /// draft read is compared with what stands now, its files are staged, the
    /// journal naming them goes down, and they are set in. False, with nothing
    /// written, when another writer changed what was read. `after` is told how
    /// many files of how many stand, from none on.
    public func commitDraft(id: String, last: URL?, journal: ([StagedFile], [SHA256Digest]) throws -> Data,
                            after: (Int, Int) throws -> Void = { _, _ in }) throws -> Bool {
        guard let draft else { throw CodeAnalysisError.analysisMismatch("a store without a draft has nothing to commit") }
        if draft.file(libraryIndexURL.path) != nil, let bare = try entriesWithoutCode().first {
            throw CodeAnalysisError.analysisMismatch(
                "the library entry \(bare.name) (\(bare.id)) has no code of its body \(bare.body), and nothing was written: "
                + "an entry has its code")
        }
        var real = self
        real.draft = nil
        return try real.withLock {
            guard real.holds(draft) else { return false }
            let (files, objects) = try stage(id: id, last: last)
            try real.putJournal(id: id, data: try journal(files, objects))
            try after(0, files.count)
            try real.setIn(files, id: id) { try after($0, files.count) }
            return true
        }
    }

    private struct Change: Codable {
        var change: String
        var files: [StagedFile]
    }

    /// Several files written as one. `body` runs on a draft, with no lock held;
    /// what it wrote is put down together, or not at all, and `body` runs again
    /// when another writer changed what it read. Inside a draft it is part of
    /// that draft, and so it has no effect but what it writes to the store it is
    /// given. `what` names the change in an error.
    func changing<T>(_ what: String, _ body: (ContentStore) throws -> T) throws -> T {
        guard draft == nil else { return try body(self) }
        for _ in 0..<8 {
            let plan = drafting()
            let answer = try body(plan)
            if plan.draft?.written.isEmpty ?? true { return answer }
            let id = "change-\(UUID().uuidString.lowercased())"
            if try plan.commitDraft(id: id, last: nil, journal: { files, _ in
                try encoder.encode(Change(change: what, files: files))
            }) {
                try deleteJournal(id: id)
                return answer
            }
        }
        throw CodeAnalysisError.io("the store was written again and again while \(what) was worked out, "
                                   + "and nothing was written: try again")
    }

    /// Whether everything the draft read is still as it read it, and so what it
    /// answers is an answer about one state of the store.
    public func holdsGround() throws -> Bool {
        guard let draft else { return true }
        var real = self
        real.draft = nil
        return try real.withLock { real.holds(draft) }
    }

    private func holds(_ draft: StoreDraft) -> Bool {
        draft.seen.allSatisfy { standing($0.key) == $0.value }
    }

    /// A file's digest, or a folder's names', as a draft notes them.
    private func standing(_ path: String) -> String? {
        if isObject(path) { return FileManager.default.fileExists(atPath: path) ? Self.present : nil }
        if path.hasSuffix("/") {
            return Self.digest(ofNames: (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
        }
        return (try? Data(contentsOf: URL(fileURLWithPath: path))).map { SHA256Digest(data: $0).hex }
    }

    private static func digest(ofNames names: [String]) -> String {
        SHA256Digest(data: Data(names.filter { !$0.hasPrefix(".") }.sorted().joined(separator: "\n").utf8)).hex
    }

    /// The files of a stopped commit set in their places. Every writer does it
    /// as it takes the store's lock, so none meets a publish half written; this
    /// is for a store nobody has written since.
    public func settleStages() throws { try withLock {} }

    /// Under the store's lock: every stage whose journal is down is set in. One
    /// that cannot be — a program that keeps no lock wrote a file of it — is put
    /// aside for a person, and its publish is as if it had not been: its module
    /// keeps what it had to publish.
    func settleStagesLocked() {
        for folder in contents(of: journalURL) where folder.pathExtension == "files" {
            let id = folder.deletingPathExtension().lastPathComponent
            struct Staged: Decodable {
                var files: [StagedFile]?
                var change: String?
            }
            guard let journal = try? journalFile(id), let data = try? Data(contentsOf: journal),
                  let staged = try? decoder.decode(Staged.self, from: data), let files = staged.files else { continue }
            do {
                try setIn(files, id: id) { _ in }
                // A publish has its project's steps to come; a change is done.
                if staged.change != nil { try deleteJournal(id: id) }
            } catch CodeAnalysisError.analysisMismatch(let why) {
                FileHandle.standardError.write(Data("\(staged.change ?? "the publish \(id)") is put aside, not done: \(why)\n".utf8))
                try? FileManager.default.moveItem(at: journal, to: journal.appendingPathExtension("aside"))
                try? FileManager.default.moveItem(at: folder, to: folder.appendingPathExtension("aside"))
            } catch {
                // A full disk or the like: the next writer tries again.
                FileHandle.standardError.write(Data("\(staged.change ?? "the publish \(id)") is not finished: \(error)\n".utf8))
            }
        }
    }

    /// Sets the staged files in their places, in their order. Done twice it
    /// gives what it gives once, and the stage goes with the last file: without
    /// one there is nothing left to set. A file that holds neither what stood
    /// there nor what is to stand there was written since: nothing is set over it.
    private func setIn(_ files: [StagedFile], id: String, after done: (Int) throws -> Void) throws {
        let folder = try stagedFolder(id)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let standing = files.map { self.standing(root.appendingPathComponent($0.path).path) }
        for (file, now) in zip(files, standing) where now != file.before && now != file.after {
            throw CodeAnalysisError.analysisMismatch("\(file.path) was written since the publish \(id) was decided")
        }
        for (position, (file, now)) in zip(files, standing).enumerated() {
            let url = root.appendingPathComponent(file.path)
            if now != file.after {
                if let after = file.after {
                    let data = try Data(contentsOf: folder.appendingPathComponent(after))
                    guard SHA256Digest(data: data).hex == after else { throw CodeAnalysisError.objectCorrupt(after) }
                    try placeFile(data, at: url)
                } else {
                    try FileManager.default.removeItem(at: url)
                }
            }
            try done(position + 1)
        }
        try dropStaged(id: id)
    }

    public func dropStaged(id: String) throws {
        let folder = try stagedFolder(id)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    public func hasStage(id: String) -> Bool {
        (try? stagedFolder(id)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// What a stop left that nobody finishes: a stage whose journal never went
    /// down, with nothing written, and the journal of a change all of whose
    /// files are in their places.
    public func dropOrphanedStages() throws {
        // Under the lock: a commit puts its stage down before its journal.
        try withLock {
            for (id, data) in try journals() where (try? decoder.decode(Change.self, from: data)) != nil && !hasStage(id: id) {
                try deleteJournal(id: id)
            }
            for folder in contents(of: journalURL) where folder.pathExtension == "files" {
                let id = folder.deletingPathExtension().lastPathComponent
                if !hasFile(try journalFile(id)) { try dropStaged(id: id) }
            }
        }
    }

    private func stagedFolder(_ id: String) throws -> URL {
        try journalFile(id).deletingPathExtension().appendingPathExtension("files")
    }
}
