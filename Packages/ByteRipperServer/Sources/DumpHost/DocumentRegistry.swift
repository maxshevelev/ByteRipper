import AgentDocuments
import AgentKit
import Foundation
import PlatformKit
import ToolModuleCore

/// The documents the server holds, and the ids an agent knows them by
/// (`Design/SERVER_HEADLESS_PLAN.md` §6, decisions 9–12 and 18).
///
/// Only the operator changes the set — upload, describe, delete, reorder — and every change is written to `documents.json` at once, so ids,
/// hashes and versions survive a restart. A dump comes by upload alone and is
/// kept as `Uploads/<sha256>`: the server opens no other path, so on a remote
/// host nothing of its disk is reachable through a document. The uploads hold
/// the listed documents and nothing else (`sweepUploads`). An id is never
/// given to another file: new ones come from `next_id`, and a row that cannot
/// be served keeps its id as a "missing" row with the reason.
@MainActor
public final class DocumentRegistry: AgentDocumentSet {
    public enum State {
        case open(DocumentHost)
        case missing(MissingReason)
    }

    /// One document as the console lists it, open or missing.
    public struct Row {
        public let id: String
        public fileprivate(set) var path: URL
        /// What the document is called: the uploaded file's name, or a short
        /// one the operator gave it ("NM-D711 BIOS working").
        public fileprivate(set) var name: String
        /// The file's own name as it was uploaded, when it differs from `name`.
        public fileprivate(set) var file: String?
        /// What the operator wrote of it: the board, the chip, where it was read.
        public fileprivate(set) var note: String?
        /// Uploaded through the console: the one kind whose file the server may delete.
        public let uploaded: Bool
        public fileprivate(set) var sha256: String
        public fileprivate(set) var version: Int
        public fileprivate(set) var stamp: FileStamp?
        public fileprivate(set) var state: State

        var isOpening: Bool {
            if case .missing(.opening) = state { return true }
            return false
        }

        public var host: DocumentHost? {
            if case .open(let host) = state { return host }
            return nil
        }
    }

    /// What the operator is told when a change is refused.
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    public private(set) var rows: [Row] = []
    private var nextID = 1
    public let uploads: URL
    private let file: URL
    public private(set) var limits: DumpLimits
    /// How a file's bytes are read: off the main actor (`contents(of:)`).
    /// A test holds a read here to act while a change awaits it.
    var reader: @Sendable (URL) async -> Data? = { await DocumentRegistry.contents(of: $0) }
    /// The upload or restore under way. Each reads off the
    /// main actor, so without this a second could start from rows the first
    /// is about to change: one file under two ids, or a limit passed twice.
    private var inFlight: Task<Void, Never>?
    /// The uploads being written, by their hash: a delete of a row of the
    /// same bytes leaves their file.
    private var arriving: Set<String> = []

    /// - Parameters:
    ///   - uploads: `<Server>/Uploads`, the one place a document's file is.
    ///   - file: `documents.json`.
    public init(uploads: URL, file: URL, limits: DumpLimits = DumpLimits()) {
        self.uploads = uploads
        self.file = file
        self.limits = limits
    }

    // MARK: - Restore

    /// `load`, then `openLoaded`, for a caller with nothing to serve meanwhile.
    public func restore() async throws {
        try load()
        try await openLoaded()
    }

    /// Reads `documents.json` and lists its rows, none of them read yet. A file
    /// that cannot be read is refused rather than started from empty — that
    /// would hand its ids out again.
    public func load() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let saved: Saved
        do {
            saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))
        } catch {
            throw Failure("\(file.path) cannot be read (\(error)); move it aside to start without documents")
        }
        // An id is never given to another file (decision 10): a file that
        // names one twice, or that claims a `next_id` already passed, is not
        // started from — handing a live id to a new document is worse than
        // naming the file to fix.
        let ids = saved.documents.map(\.id)
        guard Set(ids).count == ids.count else {
            throw Failure("\(file.path) names a document id twice; fix it, or move it aside to start without documents")
        }
        let highest = ids.compactMap(Self.number(of:)).max() ?? 0
        nextID = max(saved.nextID, highest + 1)
        rows = saved.documents.map { entry in
            Row(id: entry.id, path: URL(fileURLWithPath: entry.path), name: entry.name,
                file: entry.file, note: entry.note, uploaded: entry.uploaded, sha256: entry.sha256, version: entry.version,
                stamp: entry.stamp, state: .missing(.opening))
        }
    }

    /// Opens the rows `load` listed in their stored order, each checked to be
    /// an upload, read, hashed and admitted if the limits still allow; a row
    /// that is not keeps its id as a missing one. A read may wait on the system
    /// for as long as it likes, so a server serves while this runs. A row is
    /// looked up again after its read: it may have been deleted meanwhile.
    /// Then the uploads no row names are deleted; answers their names.
    @discardableResult
    public func openLoaded() async throws -> [String] {
        try await oneAtATime {
            try await self.openLoadedNow()
            return self.sweepUploads()
        }
    }

    /// Takes other limits. Lowered, they close no open document; raised, they
    /// open the ones a limit kept closed. `read` is asked here and now: of two
    /// changes at once the later one is read by both.
    public func setLimits(_ read: @escaping @Sendable () -> DumpLimits) async throws {
        guard read() != limits else { return }
        limits = read()
        try await oneAtATime {
            var refused = false
            for index in self.rows.indices {
                guard case .missing(.limit) = self.rows[index].state else { continue }
                self.rows[index].state = .missing(.opening)
                refused = true
            }
            if refused { try await self.openLoadedNow() }
        }
    }

    private func openLoadedNow() async throws {
        for id in rows.map(\.id) {
            guard var row = rows.first(where: { $0.id == id }), row.isOpening else { continue }
            await admit(&row)
            guard let index = rows.firstIndex(where: { $0.id == id }), rows[index].isOpening else { continue }
            rows[index] = row
        }
        try save()
    }

    // MARK: - Changes

    /// Opens an upload's file under a new id.
    private func openUpload(_ path: URL, name: String, file: String?, note: String?) async throws -> String {
        guard let stamp = FileStamp.of(path) else { throw Failure("\(path.path) cannot be read") }
        guard let data = await reader(path) else { throw Failure("\(path.path) cannot be read") }
        let id = mint()
        let host = DocumentHost(id: id, name: name, data: data, version: 1)
        rows.append(Row(id: id, path: path, name: name, file: file == name ? nil : file, note: note, uploaded: true,
                        sha256: host.sha256, version: 1, stamp: stamp, state: .open(host)))
        try save()
        return id
    }

    /// Keeps `data` as `Uploads/<sha256>` and opens it under `name`, with the
    /// uploaded `file`'s own name and a `note` beside it. Nothing a client
    /// sends becomes a path: the file is named by its hash. Bytes already
    /// open answer the id they have, their name and note left as they are.
    @discardableResult
    public func upload(_ data: Data, name: String, file: String? = nil, note: String? = nil) async throws -> String {
        let name = try Self.checkedName(name)
        let note = try Self.checkedNote(note)
        let file = file.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.nameLimit)) }
            .flatMap { $0.isEmpty ? nil : $0 }
        return try await oneAtATime { try await self.uploadNow(data, name: name, file: file, note: note) }
    }

    /// Names a document anew and writes its note; nil leaves either as it is,
    /// an empty note removes it.
    public func describe(_ id: String, name: String?, note: String?) throws {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { throw Failure("no document \(id)") }
        if let name {
            let checked = try Self.checkedName(name)
            // The uploaded file's name stays with the row: a module names the
            // document it was made from by it.
            let file = rows[index].file ?? rows[index].name
            rows[index].file = file == checked ? nil : file
            rows[index].name = checked
            rows[index].host?.name = checked
        }
        if let note { rows[index].note = try Self.checkedNote(note) }
        try save()
    }

    static let nameLimit = 200
    static let noteLimit = 2000

    static func checkedName(_ name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure("a document needs a name") }
        guard name.count <= nameLimit else { throw Failure("a name is \(nameLimit) characters at most") }
        return name
    }

    /// nil or blank: no note.
    static func checkedNote(_ note: String?) throws -> String? {
        guard let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty else { return nil }
        guard note.count <= noteLimit else { throw Failure("a note is \(noteLimit) characters at most") }
        return note
    }

    private func uploadNow(_ data: Data, name: String, file: String?, note: String?) async throws -> String {
        guard UInt64(data.count) <= limits.uploadBytes else {
            throw Failure("an upload is limited to \(DumpLimits.words(limits.uploadBytes))")
        }
        let sha256 = DocumentHost.hash(data)
        if let row = rows.first(where: { $0.host != nil && $0.sha256 == sha256 }) { return row.id }
        if let limit = exceeded(adding: UInt64(data.count), besides: nil) {
            throw Failure("opening \(name) would pass \(limit)")
        }
        let target = uploads.appendingPathComponent(sha256, isDirectory: false)
        arriving.insert(sha256)
        defer { arriving.remove(sha256) }
        try await Self.writeOffMain(data, to: target)
        return try await openUpload(target, name: name, file: file, note: note)
    }

    /// `body` once every change before it has finished, failed or not.
    ///
    /// `body` calls only private steps: a public change would queue behind
    /// this one and wait for itself.
    private func oneAtATime<T: Sendable>(_ body: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = inFlight
        let task = Task { @MainActor in
            await previous?.value
            return try await body()
        }
        inFlight = Task { _ = try? await task.value }
        return try await task.value
    }

    /// Takes a document, served or missing, off the list for good; its id is
    /// retired with it, not freed. Its upload is deleted from the disk unless
    /// another row or an upload under way is of the same bytes. A file outside
    /// the uploads, which an earlier build opened by path, is never touched.
    public func delete(_ id: String) throws {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { throw Failure("no document \(id)") }
        let row = rows.remove(at: index)
        do { try save() } catch {
            rows.insert(row, at: index)
            throw error
        }
        guard row.uploaded, row.path.deletingLastPathComponent().standardizedFileURL == uploads.standardizedFileURL,
              !namedUploads.contains(row.path.lastPathComponent) else { return }
        try? FileManager.default.removeItem(at: row.path)
    }

    /// The files in the uploads a row or an upload under way names.
    private var namedUploads: Set<String> {
        Set(rows.flatMap { [$0.sha256, $0.path.lastPathComponent] }).union(arriving)
    }

    /// Deletes the uploads no row names: what an earlier build's Close left,
    /// or a stop between a write and its row. Only names the server itself
    /// gives a file are touched. An empty list deletes nothing: a
    /// `documents.json` moved aside would otherwise take every dump with it.
    private func sweepUploads() -> [String] {
        guard !rows.isEmpty else { return [] }
        let manager = FileManager.default
        let named = namedUploads
        let names = (try? manager.contentsOfDirectory(atPath: uploads.path)) ?? []
        return names.filter { name in
            guard name.count == 64, name.allSatisfy({ "0123456789abcdef".contains($0) }),
                  !named.contains(name) else { return false }
            let file = uploads.appendingPathComponent(name, isDirectory: false)
            guard (try? manager.attributesOfItem(atPath: file.path)[.type]) as? FileAttributeType == .typeRegular
            else { return false }
            return (try? manager.removeItem(at: file)) != nil
        }.sorted()
    }

    /// Puts the rows in the order given — the order a restore admits them in.
    public func reorder(_ ids: [String]) throws {
        guard ids.count == rows.count, Set(ids) == Set(rows.map(\.id)) else {
            throw Failure("the order must name every document once")
        }
        rows.sort { ids.firstIndex(of: $0.id)! < ids.firstIndex(of: $1.id)! }
        try save()
    }

    // MARK: - AgentDocumentSet

    public func documents() -> [any AgentDocument] {
        rows.compactMap { $0.host.map(ServedDocument.init) }
    }

    public func resolve(_ document: String?) throws -> any AgentDocument {
        if let document, let row = rows.first(where: { $0.id == document }), case .missing(let reason) = row.state {
            throw AgentToolError("\(row.name) (\(document)) is not served now: \(reason.message). "
                + "The operator can upload it again in the console.")
        }
        return try AgentDocumentRule.resolve(document, in: documents(),
                                             noneOpen: "No dump is open on this server. The operator opens one in the console.")
    }

    // MARK: - Admission

    /// Opens a missing row if it is an upload and the limits allow, under its
    /// id and with `version` by decision 10: the same bytes keep it, other
    /// bytes raise it by one.
    private func admit(_ row: inout Row) async {
        // An upload's file is named by its hash, so the server's folder moved
        // to another path or another machine still holds it: the row follows.
        if row.uploaded {
            let here = uploads.appendingPathComponent(row.sha256, isDirectory: false)
            if here.path != row.path.path, FileManager.default.fileExists(atPath: here.path) { row.path = here }
        }
        guard let resolved = Self.resolved(row.path) else {
            row.state = .missing(.gone)
            return
        }
        guard isUpload(resolved) else {
            row.state = .missing(.notUploaded)
            return
        }
        guard let stamp = FileStamp.of(resolved) else {
            row.state = .missing(.gone)
            return
        }
        if let limit = exceeded(adding: stamp.size, besides: row.id) {
            row.state = .missing(.limit(limit))
            return
        }
        guard let data = await reader(resolved) else {
            // There and not readable: no reason of the plan's fits better.
            row.state = .missing(.gone)
            return
        }
        let sha256 = DocumentHost.hash(data)
        let version = sha256 == row.sha256 ? row.version : row.version + 1
        let host = DocumentHost(id: row.id, name: row.name, data: data, version: version)
        row.sha256 = sha256
        row.version = version
        row.stamp = stamp
        row.state = .open(host)
    }

    /// The limit opening `size` more bytes would pass, in words; nil when
    /// it fits. `besides` is a row whose own bytes are not counted twice.
    private func exceeded(adding size: UInt64, besides id: String?) -> String? {
        let open = rows.filter { $0.id != id && $0.host != nil }
        if open.count + 1 > limits.documents {
            return "the limit of \(limits.documents) open documents"
        }
        let bytes = open.reduce(UInt64(0)) { $0 + ($1.host?.contentSize ?? 0) }
        if bytes + size > limits.openBytes {
            return "the limit of \(DumpLimits.words(limits.openBytes)) of open documents"
        }
        return nil
    }

    /// The path, symlinks followed, inside the uploads. A row of an earlier
    /// build may name a file anywhere; it is not opened.
    private func isUpload(_ resolved: URL) -> Bool {
        guard let root = uploadsResolved else { return false }
        return resolved.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/")
    }

    private var uploadsResolved: URL? { Self.resolved(uploads) }

    private func mint() -> String {
        defer { nextID += 1 }
        return "d\(nextID)"
    }

    // MARK: - Files

    /// `realpath`: symlinks followed, nil when the path does not exist.
    nonisolated static func resolved(_ url: URL) -> URL? {
        guard let pointer = realpath(url.path, nil) else { return nil }
        defer { free(pointer) }
        return URL(fileURLWithPath: String(cString: pointer))
    }

    /// A file read off the main actor: a dump may be hundreds of megabytes,
    /// and that actor also runs the tools and the console. The `stat` is
    /// taken before the read, by the caller (decision 10).
    nonisolated static func contents(of url: URL) async -> Data? {
        await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
    }

    /// A file written off the main actor: an upload may be a quarter of a
    /// gigabyte.
    nonisolated static func writeOffMain(_ data: Data, to target: URL) async throws {
        try await Task.detached(priority: .userInitiated) { try writePrivately(data, to: target) }.value
    }

    /// The number an id carries: `d12` → 12, nil for anything else.
    nonisolated static func number(of id: String) -> Int? {
        guard id.hasPrefix("d") else { return nil }
        return Int(id.dropFirst())
    }

    /// Written to a temporary file 0600 from its first byte, then renamed
    /// into place, in a folder only this user may enter.
    nonisolated static func writePrivately(_ data: Data, to target: URL) throws {
        let folder = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let temporary = folder.appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString)")
        let descriptor = POSIX.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw Failure("\(temporary.path) cannot be written: \(String(cString: strerror(errno)))") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path, target.path) == 0 else {
                throw Failure("\(target.path) cannot be written: \(String(cString: strerror(errno)))")
            }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }

    /// Called after the list changed on disk: an upload, a delete, a rename.
    public var changed: (@MainActor () -> Void)?

    private func save() throws {
        defer { changed?() }
        let saved = Saved(nextID: nextID, documents: rows.map { row in
            SavedRow(id: row.id, path: row.path.path, name: row.name, file: row.file, note: row.note,
                     uploaded: row.uploaded,
                     sha256: row.sha256, version: row.version, stamp: row.stamp)
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try Self.writePrivately(encoder.encode(saved), to: file)
    }

    private struct Saved: Codable {
        var nextID: Int
        var documents: [SavedRow]

        enum CodingKeys: String, CodingKey {
            case nextID = "next_id"
            case documents
        }
    }

    private struct SavedRow: Codable {
        var id: String
        var path: String
        var name: String
        var file: String?
        var note: String?
        var uploaded: Bool
        var sha256: String
        var version: Int
        var stamp: FileStamp?
    }
}

/// An open document as `AgentDocuments`' tools see it.
struct ServedDocument: AgentDocument {
    let host: DocumentHost
    let id: String
    let label: String

    @MainActor init(_ host: DocumentHost) {
        self.host = host
        id = host.id
        label = host.name
    }

    @MainActor func readHost() -> any ToolReadHost { host }
}
