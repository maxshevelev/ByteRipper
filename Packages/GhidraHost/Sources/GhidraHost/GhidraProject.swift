import CodeAnalysis
import Foundation

/// `state.json` beside a module's kept project: what made it and what was
/// last published (`Design/GHIDRA_SHARED_PLAN.md` §6.2), field for field the
/// same wherever the project was made, so an owner opens one another made.
public struct ProjectState: Codable, Equatable, Sendable {
    public struct Module: Codable, Equatable, Sendable {
        public var sha256: String
        public var size: Int
        public var name: String
        public var kind: String
        public var phase: String?
        /// 32 or 64, from the image's machine; nil in a project made before
        /// it was recorded.
        public var bits: Int? = nil
        /// An EC module's facts (kind `EC`): its family, extent, the slice it
        /// was cut from and the bytes normalised in its identity.
        public var ec: ECModuleFacts? = nil
    }

    public struct MadeWith: Codable, Equatable, Sendable {
        public var ghidra: String
        public var types: String?
        public var passes: [String]
    }

    public struct Source: Codable, Equatable, Sendable {
        public var path: String?
        public var document: String?
        public var node: String?

        public init(path: String? = nil, document: String? = nil, node: String? = nil) {
            self.path = path
            self.document = document
            self.node = node
        }
    }

    public struct Published: Codable, Equatable, Sendable {
        public var artifact: String
        public var recipe: String
        public var review: String?
        /// The SHA-256 of the module description this publish stored.
        public var description: String?
        public var rev: Int?
        public var at: String
        /// The program's modification number when this publish stored it: a
        /// later number is work the store has not got, saved or not.
        public var modification: Int?
        /// The owner's count of the program's changes over all its sessions
        /// when this publish stored it. Unlike `modification`, which starts
        /// again at every open, a later count can be compared with it after a
        /// restart.
        public var writes: Int?
    }

    public var schema: Int
    /// The project's identity: the `reading.project` of its publishes.
    public var project: String
    public var module: Module
    /// The program's name inside the Ghidra project.
    public var program: String
    public var madeWith: MadeWith
    public var source: Source?
    /// The EDK2 type archive the program was typed with, for the owner.
    public var archive: String?
    public var createdAt: String
    public var reviewed: Bool
    public var published: Published?
    /// The reviews carried into this program from another build of the
    /// firmware (`ghidra_sibling_transfer`), oldest first.
    public var carried: [Carried]?

    /// One carry: the module it came from and the revision it took.
    public struct Carried: Codable, Equatable, Sendable {
        public var from: String
        public var rev: Int
        public var at: String
        /// The digest of the pair list a carry between firmwares placed by;
        /// nil for one between builds.
        public var pairs: String?

        public init(from: String, rev: Int, at: String, pairs: String? = nil) {
            self.from = from
            self.rev = rev
            self.at = at
            self.pairs = pairs
        }
    }

    private enum CodingKeys: String, CodingKey {
        case schema, project, module, program, source, archive, reviewed, published, carried
        case madeWith = "made_with"
        case createdAt = "created_at"
    }
}

/// One module's kept project: `GhidraProjects/<module-sha>/`.
public struct GhidraProject: Sendable {
    public static let name = "module"

    public let module: SHA256Digest
    public let folder: URL

    public init(root: URL, module: SHA256Digest) {
        self.module = module
        self.folder = root.appendingPathComponent(module.hex, isDirectory: true)
    }

    var stateURL: URL { folder.appendingPathComponent("state.json") }
    var ownerURL: URL { folder.appendingPathComponent("owner.json") }

    public var exists: Bool {
        FileManager.default.fileExists(atPath: stateURL.path)
            && FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(Self.name).gpr").path)
    }

    /// The user Ghidra keeps the project for (`module.rep/project.prp`): the one
    /// whose machine made it. Ghidra opens it for no other, so a project brought
    /// from another machine is opened in this name.
    var user: String? {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("\(Self.name).rep/project.prp"),
                                     encoding: .utf8),
              let state = text.range(of: #"<STATE NAME="OWNER"[^>]*VALUE=""#, options: .regularExpression),
              let end = text[state.upperBound...].firstIndex(of: "\"") else { return nil }
        let name = String(text[state.upperBound..<end])
        return name.isEmpty ? nil : name
    }

    public func state() throws -> ProjectState {
        do {
            return try JSONDecoder().decode(ProjectState.self, from: Data(contentsOf: stateURL))
        } catch {
            throw GhidraHostError(.project, "\(stateURL.path): \(error)")
        }
    }

    public func write(_ state: ProjectState) throws {
        try Self.encoded(state).write(to: stateURL, options: .atomic)
    }

    /// `state.json` as every writer writes it.
    static func encoded(_ state: ProjectState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(state) + Data("\n".utf8)
    }

    /// The modules that have a project under `root`.
    public static func all(in root: URL) -> [GhidraProject] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return entries.compactMap { SHA256Digest(hex: $0.lastPathComponent) }
            .map { GhidraProject(root: root, module: $0) }
            .filter(\.exists)
            .sorted { $0.module < $1.module }
    }
}

/// The owner's record beside its project — `owner.json`, as the Python
/// client writes it, so a client finds an owner the other started.
struct OwnerRecord: Codable, Equatable, Sendable {
    var pid: Int32
    var port: Int
    var startedAt: String

    private enum CodingKeys: String, CodingKey {
        case pid, port
        case startedAt = "started_at"
    }
}

/// Where a publish goes: a store on this machine, or a served one. The host
/// stores in the order the store's rules expect (§5.4): the document, the
/// revision, then the analysis naming both.
public protocol AnalysisWriter: Sendable {
    func writeObject(_ data: Data) async throws -> SHA256Digest
    /// Keeps a module's bytes under its name, once: a table's values are
    /// read from them when the code index is made.
    func writeModuleBytes(_ bytes: Data, module: SHA256Digest) async throws
    /// Whether the store keeps a module's bytes.
    func keepsModuleBytes(_ module: SHA256Digest) async throws -> Bool
    /// Makes an artifact's code index where the store keeps it, so the
    /// first reader finds it made.
    func writeCodeIndex(artifact: SHA256Digest, module: SHA256Digest) async throws
    /// The revision recorded, numbered by the store: `reading.rev` is not read.
    func writeRevision(module: SHA256Digest, reading: AnalysisReading, artifact: SHA256Digest,
                       by: String?) async throws -> Int
    /// The module's revisions, oldest first; nil before the first.
    func reviewHistory(module: SHA256Digest) async throws -> ReviewHistory?
    /// The module's last recorded revision; nil before the first.
    func latestRevision(module: SHA256Digest) async throws -> ReviewRevision?
    func storedAnalysis(module: SHA256Digest, recipe: String) async throws -> AnalysisManifest?
    func writeAnalysis(module: ModuleIdentity, recipe: AnalysisRecipe, artifact: Data, source: SourceIdentity,
                       reading: AnalysisReading?, replace: Bool) async throws -> AnalysisManifest
    func writeLibraryEntries(module: SHA256Digest, rev: Int?, by: String?, proposals: [LibraryProposal],
                             take: LibraryTake) async throws -> LibraryWriteResult
    /// What `writeLibraryEntries` would do, writing nothing.
    func previewLibraryEntries(module: SHA256Digest, rev: Int?, by: String?, proposals: [LibraryProposal],
                               take: LibraryTake) async throws -> LibraryWriteResult
    /// A write on the registry itself, as `ContentStore.changeLibrary` does.
    func changeLibrary(_ change: LibraryChange, by: String?, module: SHA256Digest,
                       dryRun: Bool) async throws -> LibraryWriteResult
    /// The last published analysis' review gaps by function entry; nil when
    /// the module has no stored analysis.
    func reviewGaps(module: SHA256Digest) async throws -> [String: [String]]?
    /// The registry as the store holds it, for matching a module against it.
    func readLibraryIndex() async throws -> LibraryIndex
    /// A review's name for a GUID, by the registry's rule (`ContentStore.offerGuid`).
    func offerGuid(_ offer: GuidOffer, by: String?, dryRun: Bool) async throws -> GuidOfferResult
    /// The GUID registry; empty where the store was never seeded.
    func readGuidRegistry() async throws -> GuidRegistry
    /// A chip's register registry: an empty file where the store was never seeded.
    func readRegisterFile(_ chip: String) async throws -> ECRegisterFile
    func readLibraryHistory(id: String) async throws -> LibraryHistory?
    func readObject(_ digest: SHA256Digest) async throws -> Data
    /// Each module's newest analysis, for a question about all of them.
    func newestAnalyses() async throws -> [AnalysisManifest]
    /// One function of the module's newest analysis as a reader of the store
    /// sees it, nil when this store cannot say.
    func functionAsRead(module: SHA256Digest, entry: CodeAddress) async throws -> CodeArtifact.Function?
    /// The project at `file` kept for the revision `rev`, in the store's private part.
    func writeProject(module: SHA256Digest, file: URL, rev: Int, artifact: SHA256Digest, review: SHA256Digest?,
                      environment: ProjectEnvironment) async throws -> ProjectRecord
    /// The module's kept project and the file holding it; nil when the store keeps none.
    func readProject(module: SHA256Digest) async throws -> (record: ProjectRecord, file: URL)?
    /// The registry's sources of `module` naming revision `from` made to name `to`.
    func renumberLibrarySources(module: SHA256Digest, from: Int, to: Int) async throws
    /// A publish's journal, put down before its first write and after each step.
    func writeJournal(id: String, data: Data) async throws
    /// The journals of publishes that have not finished.
    func readJournals() async throws -> [Data]
    func removeJournal(id: String) async throws
    /// Held from a publish's decision to its last step; the answer gives it back.
    func lockPublishes() async throws -> PublishHold
    /// Whether this store keeps the shared type archives in versions; one that
    /// does not leaves the archive beside the projects to the owners.
    var keepsTypeArchives: Bool { get }
    /// The current version of the archive of this size and the folder of its
    /// files; nil when the store keeps none.
    func readTypeArchive(bits: String) async throws -> (version: TypeArchiveVersion, folder: URL)?
    /// The next version of the archive, its files objects of this store.
    func writeTypeArchive(bits: String, version: TypeArchiveVersion) async throws -> TypeArchiveVersion
}

/// A publish's hold on its store: given back once, by `release`.
public struct PublishHold: Sendable {
    let key: String
    let release: @Sendable () -> Void
}

extension ContentStore: AnalysisWriter {
    public func writeObject(_ data: Data) async throws -> SHA256Digest {
        try putObject(data)
    }

    public func writeModuleBytes(_ bytes: Data, module: SHA256Digest) async throws {
        if !hasObject(module) { try putModuleBytes(bytes, module: module) }
    }

    public func keepsModuleBytes(_ module: SHA256Digest) async throws -> Bool {
        hasObject(module)
    }

    public func writeCodeIndex(artifact: SHA256Digest, module: SHA256Digest) async throws {
        _ = try codeIndex(of: artifact, module: module)
    }

    public func offerGuid(_ offer: GuidOffer, by: String?, dryRun: Bool) async throws -> GuidOfferResult {
        try offerGuid(offer, by: by, dryRun: dryRun, now: Date())
    }

    public func writeProject(module: SHA256Digest, file: URL, rev: Int, artifact: SHA256Digest,
                             review: SHA256Digest?, environment: ProjectEnvironment) async throws -> ProjectRecord {
        try putProject(module: module, file: file, rev: rev, artifact: artifact, review: review,
                       environment: environment)
    }

    public func readProject(module: SHA256Digest) async throws -> (record: ProjectRecord, file: URL)? {
        try project(module: module).map { ($0, projectFile(module)) }
    }

    public func renumberLibrarySources(module: SHA256Digest, from: Int, to: Int) async throws {
        try renumberLibrarySources(module: module, from: from, to: to, dryRun: false)
    }

    public func writeJournal(id: String, data: Data) async throws { try putJournal(id: id, data: data) }

    public func readJournals() async throws -> [Data] { try journals().map(\.data) }

    public func removeJournal(id: String) async throws { try deleteJournal(id: id) }

    public var keepsTypeArchives: Bool { true }

    public func readTypeArchive(bits: String) async throws -> (version: TypeArchiveVersion, folder: URL)? {
        guard let current = try typeArchive(bits: bits)?.current else { return nil }
        return (current, typeArchiveFolder(bits: bits, version: current.version))
    }

    public func writeTypeArchive(bits: String, version: TypeArchiveVersion) async throws -> TypeArchiveVersion {
        try putTypeArchive(bits: bits, version: version)
    }

    /// One publish at a time in this process, by the gate, and across
    /// processes writing this store, by the file lock, taken off the
    /// cooperative pool: `flock` blocks.
    public func lockPublishes() async throws -> PublishHold {
        let key = publishLockURL.path
        await PublishGate.shared.enter(key)
        do {
            let descriptor: Int32 = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { continuation.resume(returning: try self.lockPublishFile()) } catch { continuation.resume(throwing: error) }
                }
            }
            return PublishHold(key: key) {
                self.unlockPublishFile(descriptor)
                Task { await PublishGate.shared.leave(key) }
            }
        } catch {
            await PublishGate.shared.leave(key)
            throw error
        }
    }

    public func writeRevision(module: SHA256Digest, reading: AnalysisReading, artifact: SHA256Digest,
                              by: String?) async throws -> Int {
        let history = try recordRevision(module: module, reading: reading, artifact: artifact, by: by)
        guard let rev = history.revisions.last?.rev else {
            throw CodeAnalysisError.analysisMismatch("the store recorded no revision of \(module.hex)")
        }
        return rev
    }

    public func latestRevision(module: SHA256Digest) async throws -> ReviewRevision? {
        try reviewHistory(module: module)?.revisions.last
    }

    public func storedAnalysis(module: SHA256Digest, recipe: String) async throws -> AnalysisManifest? {
        try analysis(module: module, recipe: recipe)
    }

    public func writeAnalysis(module: ModuleIdentity, recipe: AnalysisRecipe, artifact: Data,
                              source: SourceIdentity, reading: AnalysisReading?,
                              replace: Bool) async throws -> AnalysisManifest {
        try putAnalysis(module: module, recipe: recipe, artifact: artifact, source: source,
                        reading: reading, replace: replace)
    }

    public func writeLibraryEntries(module: SHA256Digest, rev: Int?, by: String?, proposals: [LibraryProposal],
                                    take: LibraryTake) async throws -> LibraryWriteResult {
        try putLibraryEntries(module: module, rev: rev, by: by, proposals: proposals, take: take)
    }

    public func previewLibraryEntries(module: SHA256Digest, rev: Int?, by: String?,
                                      proposals: [LibraryProposal],
                                      take: LibraryTake) async throws -> LibraryWriteResult {
        try putLibraryEntries(module: module, rev: rev, by: by, proposals: proposals, take: take, dryRun: true)
    }

    public func changeLibrary(_ change: LibraryChange, by: String?, module: SHA256Digest,
                              dryRun: Bool) async throws -> LibraryWriteResult {
        try changeLibrary(change, by: by, changedFrom: module, dryRun: dryRun)
    }

    public func reviewGaps(module: SHA256Digest) async throws -> [String: [String]]? {
        guard let manifest = try analysis(module: module), let artifact = try? artifact(for: manifest) else {
            return nil
        }
        return artifact.reviewGapsByEntry()
    }

    public func readLibraryIndex() async throws -> LibraryIndex { try libraryIndex() }
    public func readGuidRegistry() async throws -> GuidRegistry { try guidRegistry() }
    public func readRegisterFile(_ chip: String) async throws -> ECRegisterFile { try registerFile(chip) }
    public func readLibraryHistory(id: String) async throws -> LibraryHistory? { try libraryHistory(id: id) }
    public func readObject(_ digest: SHA256Digest) async throws -> Data { try object(digest) }
    public func newestAnalyses() async throws -> [AnalysisManifest] {
        try Set(analyses().map(\.module.sha256)).compactMap { try analysis(module: $0) }
    }

    public func functionAsRead(module: SHA256Digest, entry: CodeAddress) async throws -> CodeArtifact.Function? {
        guard let manifest = try analysis(module: module) else { return nil }
        if try skeleton(of: manifest.artifact.sha256) != nil {
            return try functions([entry], of: manifest.artifact.sha256).first
        }
        return try artifact(for: manifest).functions.first { $0.entry == entry }
    }
}

extension RemoteStore: AnalysisWriter {
    public func writeObject(_ data: Data) async throws -> SHA256Digest {
        try await putObject(data)
    }

    public func writeModuleBytes(_ bytes: Data, module: SHA256Digest) async throws {
        guard SHA256Digest(data: bytes) == module else { throw CodeAnalysisError.objectCorrupt(module.hex) }
        if try await !hasObject(module) { _ = try await putObject(bytes) }
    }

    public func keepsModuleBytes(_ module: SHA256Digest) async throws -> Bool {
        try await hasObject(module)
    }

    /// The server makes the index when it is first asked for it: asked now.
    public func writeCodeIndex(artifact: SHA256Digest, module: SHA256Digest) async throws {
        _ = try await codeIndex(of: artifact, module: module)
    }

    /// Only the server writes the GUID registry, in its own process.
    public func offerGuid(_ offer: GuidOffer, by: String?, dryRun: Bool) async throws -> GuidOfferResult {
        throw GhidraHostError(.install, "the GUID registry is written by the analysis server, not through its store")
    }

    /// A served store keeps its projects to itself: the server keeps what its
    /// own host publishes, and nothing reaches it from outside.
    public func writeProject(module: SHA256Digest, file: URL, rev: Int, artifact: SHA256Digest,
                             review: SHA256Digest?, environment: ProjectEnvironment) async throws -> ProjectRecord {
        throw GhidraHostError(.refused, "a served store keeps no project sent to it")
    }

    public func readProject(module: SHA256Digest) async throws -> (record: ProjectRecord, file: URL)? { nil }
    public func renumberLibrarySources(module: SHA256Digest, from: Int, to: Int) async throws {
        throw CodeAnalysisError.analysisMismatch("a served store numbers its revisions and its sources itself")
    }

    /// A served store's publishes are its server's: a client keeps no journal
    /// of them, and holds only this process's gate.
    public func writeJournal(id: String, data: Data) async throws {}
    public func readJournals() async throws -> [Data] { [] }
    public func removeJournal(id: String) async throws {}

    /// The archive a client's owners merge into stays beside its projects.
    public var keepsTypeArchives: Bool { false }
    public func readTypeArchive(bits: String) async throws -> (version: TypeArchiveVersion, folder: URL)? { nil }
    public func writeTypeArchive(bits: String, version: TypeArchiveVersion) async throws -> TypeArchiveVersion {
        throw GhidraHostError(.refused, "a served store keeps its type archives itself")
    }
    public func lockPublishes() async throws -> PublishHold {
        let key = "remote:\(base.absoluteString)"
        await PublishGate.shared.enter(key)
        return PublishHold(key: key) { Task { await PublishGate.shared.leave(key) } }
    }

    public func writeRevision(module: SHA256Digest, reading: AnalysisReading, artifact: SHA256Digest,
                              by: String?) async throws -> Int {
        let history = try await recordRevision(module: module, reading: reading, artifact: artifact, by: by)
        guard let rev = history.revisions.last?.rev else {
            throw CodeAnalysisError.analysisMismatch("the store recorded no revision of \(module.hex)")
        }
        return rev
    }

    public func latestRevision(module: SHA256Digest) async throws -> ReviewRevision? {
        try await reviewHistory(module: module)?.revisions.last
    }

    public func storedAnalysis(module: SHA256Digest, recipe: String) async throws -> AnalysisManifest? {
        try await self.module(module).manifests.first { $0.recipe.id == recipe }
    }

    public func writeAnalysis(module: ModuleIdentity, recipe: AnalysisRecipe, artifact: Data,
                              source: SourceIdentity, reading: AnalysisReading?,
                              replace: Bool) async throws -> AnalysisManifest {
        try await putAnalysis(module: module, recipe: recipe, artifact: artifact, source: source,
                              reading: reading, replace: replace)
    }

    public func writeLibraryEntries(module: SHA256Digest, rev: Int?, by: String?, proposals: [LibraryProposal],
                                    take: LibraryTake) async throws -> LibraryWriteResult {
        // An agreed proposal is applied by the server that keeps the proposals;
        // over the wire only the reasons go, and a conflict stays one.
        try await putLibraryEntries(module: module, rev: rev, by: by, proposals: proposals, entryReasons: take.entryReasons)
    }

    public func previewLibraryEntries(module: SHA256Digest, rev: Int?, by: String?,
                                      proposals: [LibraryProposal],
                                      take: LibraryTake) async throws -> LibraryWriteResult {
        try await putLibraryEntries(module: module, rev: rev, by: by, proposals: proposals,
                                    entryReasons: take.entryReasons, dryRun: true)
    }

    public func reviewGaps(module: SHA256Digest) async throws -> [String: [String]]? {
        guard let manifest = try await self.module(module).manifests.first else { return nil }
        let data = try await object(manifest.artifact.sha256)
        return (try? JSONDecoder().decode(CodeArtifact.self, from: data))?.reviewGapsByEntry()
    }

    public func readLibraryIndex() async throws -> LibraryIndex { try await libraryIndex() }
    public func readGuidRegistry() async throws -> GuidRegistry { try await guidRegistry() }
    public func readRegisterFile(_ chip: String) async throws -> ECRegisterFile { try await registerFile(chip) }
    public func readLibraryHistory(id: String) async throws -> LibraryHistory? { try await libraryHistory(id: id) }
    public func readObject(_ digest: SHA256Digest) async throws -> Data { try await object(digest) }

    /// Only a citation crosses the wire: a change of the registry itself is
    /// applied by the server that keeps the proposals, once agreed.
    public func changeLibrary(_ change: LibraryChange, by: String?, module: SHA256Digest,
                              dryRun: Bool) async throws -> LibraryWriteResult {
        guard change.action == .cite else {
            throw GhidraHostError(.refused, "a change of the registry is a proposal's: the server that keeps the "
                + "proposals applies it once agreed", status: 409)
        }
        return try await citeLibrary(change, by: by, module: module, dryRun: dryRun)
    }
    /// A served store renders on the server: this side cannot, and a marked
    /// function then answers without `text`.
    public func functionAsRead(module: SHA256Digest, entry: CodeAddress) async throws -> CodeArtifact.Function? { nil }
    public func newestAnalyses() async throws -> [AnalysisManifest] {
        try await modules().compactMap(\.manifests.first)
    }
}

/// One publish at a time per store in this process: the next waits its turn,
/// and the turn passes straight to it.
actor PublishGate {
    static let shared = PublishGate()
    private var busy: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]

    func enter(_ key: String) async {
        guard busy.contains(key) else {
            busy.insert(key)
            return
        }
        await withCheckedContinuation { waiting[key, default: []].append($0) }
    }

    func leave(_ key: String) {
        if var queue = waiting[key], !queue.isEmpty {
            let next = queue.removeFirst()
            waiting[key] = queue
            next.resume()
        } else {
            busy.remove(key)
        }
    }
}
