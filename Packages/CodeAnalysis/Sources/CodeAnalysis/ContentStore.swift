import Foundation

/// The local content-addressed store for code artifacts.
///
/// The layout is the one `Skills/ghidra-review/reference/cas.md` describes:
/// immutable objects under `objects/<sha256>`, a manifest for each analysis
/// under `analyses/<module-sha>/<recipe>/manifest.json`, and named references
/// under `refs/`, another project's reading of an analysis kept aside under
/// `conflicts/<module-sha>/<recipe>/<artifact-sha>.json`, and the revisions of
/// a module's readings under `reviews/<module-sha>/manifest.json`. The
/// directory is the index; a reader walks it.
///
/// This is the store's one implementation. The skill's Python reaches it
/// through the `byteripper-cas` tool (`CASCommand`), so a rule — which reading
/// replaces which — is written once.
///
/// Writes are atomic and the writes that can race — a manifest, a reference, a
/// collection — take a file lock. Reads verify an object against its hash. The
/// store links no library: `Platform` hashes, Foundation writes, `flock` locks.
public struct ContentStore: Sendable {
    /// Where a missing object comes from, when the store is a mirror of a
    /// served one (`StoreMirror`): asked for the bytes, which the store checks
    /// against the hash and keeps before it returns them. It may block on the
    /// network, so a mirror is read off the main actor, as every store is.
    public typealias ObjectSource = @Sendable (SHA256Digest) throws -> Data

    /// How a mirror takes a cut artifact piece by piece: its root, nil when the
    /// server has none to give and the object comes whole from `ObjectSource`,
    /// and objects by name as gzip files, each already checked against its name.
    public struct PartSource: Sendable {
        public var root: @Sendable (SHA256Digest) throws -> Data?
        public var files: @Sendable ([SHA256Digest]) throws -> [SHA256Digest: Data]
        /// An artifact's code index record, as the server keeps it — made
        /// there when it lacks it; nil from a server that keeps none.
        public var index: (@Sendable (_ artifact: SHA256Digest, _ module: SHA256Digest) throws -> Data?)?

        /// A module's confirmed translations with their texts.
        public var translations: (@Sendable (SHA256Digest) throws -> ServedTranslations)?

        public init(root: @escaping @Sendable (SHA256Digest) throws -> Data?,
                    files: @escaping @Sendable ([SHA256Digest]) throws -> [SHA256Digest: Data],
                    index: (@Sendable (_ artifact: SHA256Digest, _ module: SHA256Digest) throws -> Data?)? = nil,
                    translations: (@Sendable (SHA256Digest) throws -> ServedTranslations)? = nil) {
            self.root = root
            self.files = files
            self.index = index
            self.translations = translations
        }
    }

    public let root: URL
    public var objectSource: ObjectSource?
    /// Said for a mirror that must not ask its server, as while it collects.
    var mirrorsOffline = false
    /// A copy of a served store, which decided everything it holds.
    var isMirror: Bool { mirrorsOffline || objectSource != nil }
    public var partSource: PartSource?
    /// Where this copy's writes are kept instead of the folder (`drafting`).
    var draft: StoreDraft?
    /// Set by the one walk that writes a store of the earlier form, to raise it.
    var raising = false
    /// The analysis this copy's writes end by replacing: that it cannot be read
    /// does not stop them, for the write is its repair.
    public var replacing: AnalysisKey?

    public init(root: URL, create: Bool = true) throws {
        self.root = root.standardizedFileURL
        self.objectSource = Self.registeredSource(for: self.root)
        self.partSource = Self.partSources.get(self.root.path)
        if create {
            for folder in [self.root, objectsURL, analysesURL, refsURL, tmpURL] {
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o700], ofItemAtPath: folder.path)
            }
        }
    }

    // MARK: - Mirrors

    private static let sources = SourceRegistry<ObjectSource>()
    private static let partSources = SourceRegistry<PartSource>()

    /// Beside `register(objectSource:forRoot:)`: the root also takes what it
    /// lacks of a cut artifact one part at a time.
    public static func register(partSource source: PartSource?, forRoot root: URL) {
        partSources.set(source, for: root.standardizedFileURL.path)
    }

    /// Every store opened at `root` from now on fetches what it lacks from
    /// `source` — how a mirror is read by code that only knows a directory.
    /// Nil makes the root an ordinary store again.
    public static func register(objectSource source: ObjectSource?, forRoot root: URL) {
        sources.set(source, for: root.standardizedFileURL.path)
    }

    static func registeredSource(for root: URL) -> ObjectSource? {
        sources.get(root.path)
    }

    private final class SourceRegistry<Source>: @unchecked Sendable {
        private let lock = NSLock()
        private var sources: [String: Source] = [:]

        func set(_ source: Source?, for path: String) {
            lock.lock()
            defer { lock.unlock() }
            sources[path] = source
        }

        func get(_ path: String) -> Source? {
            lock.lock()
            defer { lock.unlock() }
            return sources[path]
        }
    }

    // MARK: - Paths

    public var objectsURL: URL { root.appendingPathComponent("objects", isDirectory: true) }
    public var analysesURL: URL { root.appendingPathComponent("analyses", isDirectory: true) }
    public var refsURL: URL { root.appendingPathComponent("refs", isDirectory: true) }
    public var tmpURL: URL { root.appendingPathComponent("tmp", isDirectory: true) }
    public var conflictsURL: URL { root.appendingPathComponent("conflicts", isDirectory: true) }
    public var reviewsURL: URL { root.appendingPathComponent("reviews", isDirectory: true) }
    /// The lock of a build from before the store's form was checked: a directory
    /// stands there in a store of form 2, so such a build cannot write it. A
    /// mirror has no form and keeps this lock.
    var earlierLockURL: URL { root.appendingPathComponent(".lock") }
    private var lockURL: URL { isMirror ? earlierLockURL : root.appendingPathComponent(".store-lock") }

    public func objectURL(_ digest: SHA256Digest) -> URL {
        objectsURL.appendingPathComponent(digest.hex, isDirectory: false)
    }

    public func manifestURL(_ key: AnalysisKey) -> URL {
        analysesURL
            .appendingPathComponent(key.module.hex, isDirectory: true)
            .appendingPathComponent(key.recipe, isDirectory: true)
            .appendingPathComponent("manifest.json", isDirectory: false)
    }

    public func reviewHistoryURL(_ module: SHA256Digest) -> URL {
        reviewsURL
            .appendingPathComponent(module.hex, isDirectory: true)
            .appendingPathComponent("manifest.json", isDirectory: false)
    }

    public func refURL(_ name: String) throws -> URL {
        guard SafeName.isSafe(name) else { throw CodeAnalysisError.invalidName(name) }
        return refsURL.appendingPathComponent("\(name).json", isDirectory: false)
    }

    // MARK: - Objects

    public func hasObject(_ digest: SHA256Digest) -> Bool {
        if draft?.file(objectURL(digest).path) != nil { return true }
        var isDirectory: ObjCBool = false
        let found = FileManager.default.fileExists(atPath: objectURL(digest).path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
        if found, draft != nil { noteObject(objectURL(digest)) }
        return found
    }

    /// Whether `object` can return these bytes: they are here, or the store
    /// is a mirror that fetches them on read.
    public func canRead(_ digest: SHA256Digest) -> Bool {
        objectSource != nil || hasObject(digest)
    }

    @discardableResult
    public func putObject(_ data: Data) throws -> SHA256Digest {
        let digest = SHA256Digest(data: data)
        let url = objectURL(digest)
        if hasObject(digest) { return digest }
        try writeParted(data, digest: digest)
        return digest
    }

    /// An object whose file is there and cannot be read, put down again with
    /// every part of it that is damaged: the write that brings it is its repair.
    func repairObject(_ data: Data) throws {
        let digest = SHA256Digest(data: data)
        guard hasObject(digest), (try? object(digest)) == nil else { return }
        try writeParted(data, digest: digest, repairing: true)
    }

    public func object(_ digest: SHA256Digest) throws -> Data {
        let url = objectURL(digest)
        guard let data = try? readFile(url) else {
            if try fetchRoot(digest) { return try object(digest) }
            if let objectSource {
                let fetched = try objectSource(digest)
                guard SHA256Digest(data: fetched) == digest else {
                    throw CodeAnalysisError.objectCorrupt(digest.hex)
                }
                try putObject(fetched)
                return fetched
            }
            throw CodeAnalysisError.objectMissing(digest.hex)
        }
        do {
            return try unpacked(data, digest: digest)
        } catch CodeAnalysisError.objectMissing where partSource != nil {
            try fetchParts(parts(of: digest).filter { !hasObject($0) })
            return try unpacked(data, digest: digest)
        }
    }

    /// The typed artifact a manifest names: its object, checked against its
    /// hash, then decoded. The one way the app and an agent load an artifact,
    /// so a reader that refuses an exporter version refuses it everywhere. A
    /// function the library registry has reads as its entry (`LibraryView`).
    public func artifact(for manifest: AnalysisManifest) throws -> CodeArtifact {
        let data = try object(manifest.artifact.sha256)
        do {
            return throughRegistry(try JSONDecoder().decode(CodeArtifact.self, from: data))
        } catch let error as CodeArtifactError {
            throw error
        } catch {
            throw CodeArtifactError.invalid("\(error)")
        }
    }

    /// The module description a manifest's reading names, as Markdown; nil
    /// when the reading has none. Text that is not UTF-8 is an invalid object.
    public func moduleDescription(for manifest: AnalysisManifest) throws -> String? {
        guard let digest = manifest.reading?.description else { return nil }
        guard let text = String(data: try object(digest), encoding: .utf8) else {
            throw CodeAnalysisError.io("object \(digest.hex) is not UTF-8 text")
        }
        return text
    }

    // MARK: - Analyses

    /// Store an artifact and the manifest that names it.
    ///
    /// The same artifact under the same key is the same analysis: what the
    /// caller names of its source is merged in, and a newer reading — over
    /// none, or a later revision of the same project — replaces the stored
    /// one. Another artifact replaces the stored one
    /// when its reading is newer (`ReadingOrder.newer`). Otherwise it is
    /// refused, except that `replace` lets a mechanical artifact replace a
    /// mechanical one — a re-run by hand — and `discardReading` lets anything
    /// replace anything.
    @discardableResult
    public func putAnalysis(module: ModuleIdentity, recipe: AnalysisRecipe,
                            artifact: Data, source: SourceIdentity = SourceIdentity(),
                            reading: AnalysisReading? = nil,
                            replace: Bool = false,
                            discardReading: Bool = false) throws -> AnalysisManifest {
        guard SafeName.isSafe(recipe.id) else {
            throw CodeAnalysisError.invalidRecipe(recipe.id)
        }
        guard draft != nil else {
            return try changing("the analysis of \(module.name)") {
                try $0.putAnalysis(module: module, recipe: recipe, artifact: artifact, source: source,
                                   reading: reading, replace: replace, discardReading: discardReading)
            }
        }
        // What goes into a store is the stored form, from whatever writes it.
        var index = try libraryIndex()
        if let language = module.language.flatMap(LibraryIndex.languageGroup),
           index.entries.values.contains(where: { $0.language == nil && $0.source.module == module.sha256 }) {
            for (id, entry) in index.entries where entry.language == nil && entry.source.module == module.sha256 {
                index.entries[id]?.language = language
            }
            var store = self
            store.replacing = AnalysisKey(module: module.sha256, recipe: recipe.id)
            try store.putLibraryIndex(index)
            index = try libraryIndex()
        }
        let decided = try decide(artifact, index: index)
        try repairObject(decided.artifact)
        let artifact = decided.artifact, digest = decided.digest
        let manifest = AnalysisManifest(
            module: module,
            recipe: recipe,
            artifact: AnalysisArtifact(sha256: digest, size: artifact.count,
                                       mediaType: "application/json"),
            source: source,
            analyzedAt: Timestamps.now(),
            stats: ArtifactStats.count(in: artifact),
            reading: reading)
        let url = manifestURL(manifest.key!)
        return try withLock {
            // One that cannot be read is replaced: this write is its repair.
            if hasFile(url), let existing = try? decodeManifest(at: url) {
                if existing.artifact.sha256 == digest {
                    // The artifact is the same analysis; a re-run may still
                    // know where it came from. Merge only what the caller
                    // names, so a later run without a node does not erase the
                    // binding an earlier one wrote.
                    var merged = existing.source
                    var rebound = false
                    if let path = source.path, path != merged.path {
                        merged.path = path
                        rebound = true
                    }
                    if let document = source.document, document != merged.document {
                        merged.document = document
                        rebound = true
                    }
                    if let node = source.node, node != merged.node {
                        merged.node = node
                        rebound = true
                    }
                    // A newer revision of the same reading may render to the
                    // same artifact — a comment is in the review document, not
                    // in the artifact — and still has to name its document.
                    var updated = existing
                    // A module named again carries its name in a publish of
                    // the same artifact; the name is all of the identity that
                    // may change.
                    if module.name != existing.module.name, !module.name.isEmpty {
                        updated.module.name = module.name
                        rebound = true
                    }
                    if let reading, reading != existing.reading,
                       ReadingOrder(incoming: reading, stored: existing.reading) == .newer {
                        updated.reading = reading
                        // The module's newest analysis goes by this time: a
                        // revision that printed the same artifact is still the
                        // last publish, whatever recipe stands beside it.
                        updated.analyzedAt = manifest.analyzedAt
                        rebound = true
                    }
                    guard rebound else { return existing }
                    updated.source = merged
                    try amendManifest(updated, at: url)
                    return updated
                }
                if !discardReading {
                    let key = manifest.key!
                    switch ReadingOrder(incoming: reading, stored: existing.reading) {
                    case .newer:
                        break
                    case .unreviewed:
                        guard replace else {
                            throw CodeAnalysisError.analysisMismatch(
                                "\(key) already exists with another artifact; pass replace")
                        }
                    case .notNewer:
                        throw CodeAnalysisError.analysisMismatch(
                            "\(key) already holds revision \(existing.reading!.rev) of this reading")
                    case .unreviewedOverReviewed:
                        throw CodeAnalysisError.analysisMismatch(
                            "\(key) holds a reviewed reading; pass discard-reading to replace it")
                    case .otherProject:
                        throw CodeAnalysisError.analysisMismatch(
                            "\(key) holds another project's reading; pass discard-reading to replace it")
                    }
                }
            }
            try putManifest(manifest, as: decided, at: url)
            return manifest
        }
    }

    public func analysis(module: SHA256Digest, recipe: String) throws -> AnalysisManifest? {
        guard SafeName.isSafe(recipe) else {
            throw CodeAnalysisError.invalidRecipe(recipe)
        }
        let url = manifestURL(AnalysisKey(module: module, recipe: recipe)!)
        guard hasFile(url) else { return nil }
        return try decodeManifest(at: url)
    }

    /// The newest analysis of a module, whatever its recipe.
    public func analysis(module: SHA256Digest) throws -> AnalysisManifest? {
        var manifests: [AnalysisManifest] = []
        for recipe in recipes(ofModule: module) {
            if let manifest = try analysis(module: module, recipe: recipe) {
                manifests.append(manifest)
            }
        }
        return manifests.max(by: Self.olderThan)
    }

    /// The order "the newest analysis of a module" is the maximum of.
    static func olderThan(_ left: AnalysisManifest, _ right: AnalysisManifest) -> Bool {
        if left.analyzedAt == right.analyzedAt {
            return left.recipe.id < right.recipe.id
        }
        return left.analyzedAt < right.analyzedAt
    }

    public func recipes(ofModule module: SHA256Digest) -> [String] {
        let folder = analysesURL.appendingPathComponent(module.hex, isDirectory: true)
        return contents(of: folder)
            .filter { hasFile($0.appendingPathComponent("manifest.json")) }
            .map(\.lastPathComponent)
            .sorted()
    }

    /// Every valid manifest, module by module, recipe by recipe. An unreadable
    /// manifest is left out here and reported by `verify`.
    public func analyses() -> [AnalysisManifest] {
        loadedManifests().loaded.map(\.manifest).sorted {
            if $0.module.sha256 == $1.module.sha256 { return $0.recipe.id < $1.recipe.id }
            return $0.module.sha256 < $1.module.sha256
        }
    }

    /// Each module's newest analysis, and apart from them the modules one of
    /// whose manifests cannot be read: which analysis is newest is not known.
    /// `async`, so that no actor that asks is held while every manifest is read.
    public func newestAnalysesAndUnreadable() async -> (analyses: [AnalysisManifest], unreadable: [UnreadableAnalysis]) {
        var newest: [AnalysisManifest] = []
        var unreadable: [UnreadableAnalysis] = []
        for folder in contents(of: analysesURL).sorted(by: { $0.path < $1.path }) where isDirectory(folder) {
            guard let module = SHA256Digest(hex: folder.lastPathComponent) else { continue }
            var found: [AnalysisManifest] = []
            var lost: UnreadableAnalysis?
            for recipe in contents(of: folder) where isDirectory(recipe) {
                let url = recipe.appendingPathComponent("manifest.json")
                guard hasFile(url) else { continue }
                do {
                    found.append(try decodeManifest(at: url))
                } catch {
                    lost = UnreadableAnalysis(module: module, file: url.path, why: "\(error)")
                }
            }
            if let lost { unreadable.append(lost) } else if let last = found.max(by: Self.olderThan) { newest.append(last) }
        }
        return (newest, unreadable)
    }

    public struct UnreadableAnalysis: Sendable {
        public let module: SHA256Digest
        public let file: String
        public let why: String
    }

    /// The language each analysed module is of, as the registry's entries are
    /// kept apart by it (`LibraryIndex.foreign`).
    public func languageGroups() -> [SHA256Digest: String] {
        analyses().reduce(into: [:]) { $0[$1.module.sha256] = $1.module.language.flatMap(LibraryIndex.languageGroup) }
    }

    /// The analyses the panel may offer: a readable manifest whose artifact
    /// object is present. An object whose bytes are corrupt is still present;
    /// opening it reports that, and `verify` names it before then.
    ///
    /// This is the one walk the code-analysis index makes. It never reads an
    /// artifact body, so an empty or missing store costs no hashing.
    public func usableAnalyses() -> [AnalysisManifest] {
        // A mirror fetches an object on first read, so every manifest it holds
        // is usable; a fetch that fails says so when the panel opens it.
        // One a newer exporter wrote is left to the build that reads it, so
        // the newest this build can read is the one it opens.
        analyses().filter {
            canRead($0.artifact.sha256) && CodeArtifact.supportedScriptVersions.contains($0.recipe.exporter)
        }
    }

    /// One module's usable analyses, by the rule `usableAnalyses` keeps,
    /// read from that module's folder alone: what a screen that shows one
    /// module at a time asks, without decoding every manifest of the store.
    public func usableAnalyses(of module: SHA256Digest) -> [AnalysisManifest] {
        let folder = analysesURL.appendingPathComponent(module.hex, isDirectory: true)
        return contents(of: folder).compactMap { recipe -> AnalysisManifest? in
            let url = recipe.appendingPathComponent("manifest.json")
            guard hasFile(url), let manifest = try? decodeManifest(at: url), manifest.module.sha256 == module,
                  canRead(manifest.artifact.sha256),
                  CodeArtifact.supportedScriptVersions.contains(manifest.recipe.exporter) else { return nil }
            return manifest
        }
    }

    public func key(of manifest: AnalysisManifest) -> AnalysisKey? { manifest.key }

    /// The readings a bundle import kept aside, because another project's
    /// reading of the same analysis is stored.
    public func conflicts() -> [AnalysisManifest] {
        var found: [AnalysisManifest] = []
        for module in contents(of: conflictsURL) where isDirectory(module) {
            for recipe in contents(of: module) where isDirectory(recipe) {
                for url in contents(of: recipe) where url.pathExtension == "json" {
                    if let manifest = try? decodeManifest(at: url) { found.append(manifest) }
                }
            }
        }
        return found.sorted {
            ($0.key?.description ?? "", $0.artifact.sha256) < ($1.key?.description ?? "", $1.artifact.sha256)
        }
    }

    private func conflictURL(for manifest: AnalysisManifest, key: AnalysisKey) -> URL {
        conflictsURL
            .appendingPathComponent(key.module.hex, isDirectory: true)
            .appendingPathComponent(key.recipe, isDirectory: true)
            .appendingPathComponent("\(manifest.artifact.sha256.hex).json", isDirectory: false)
    }

    // MARK: - Review history

    /// Record a revision in its module's history, the store choosing its
    /// number: the last revision's when this one holds what it holds — a
    /// publish that changed nothing — or when the last is ahead of every
    /// analysis of the module, a publish that stopped after recording it; the
    /// next one after the newest otherwise. `reading.rev` is not read. A
    /// publish stores, in this order, the review document, this revision, and
    /// then the analysis whose `reading` names it (`Design/GHIDRA_SHARED_PLAN.md`
    /// §5.4): the document must already be here. The revision recorded is the
    /// last of the history answered.
    @discardableResult
    public func recordRevision(module: SHA256Digest, reading: AnalysisReading,
                               artifact: SHA256Digest? = nil,
                               by: String? = nil,
                               publisher: RevisionPublisher? = nil) throws -> ReviewHistory {
        guard let review = reading.review else {
            throw CodeAnalysisError.analysisMismatch("a revision names its review document")
        }
        for object in reading.objects where !hasObject(object) {
            throw CodeAnalysisError.objectMissing(object.hex)
        }
        if let artifact, !hasObject(artifact) {
            throw CodeAnalysisError.objectMissing(artifact.hex)
        }
        let url = reviewHistoryURL(module)
        // Off the lock: it reads the code of two revisions.
        let known = (try? reviewHistory(module: module))?.revisions ?? []
        let changed = artifact.flatMap { artifact -> [String]? in
            changedFunctions(in: artifact, after: revisionBefore(rev: (known.map(\.rev).max() ?? 0) + 1, in: known))
        }
        return try withLock {
            var history = try reviewHistory(module: module) ?? ReviewHistory(module: module)
            if let last = history.revisions.last, last.review == review, last.description == reading.description,
               last.artifact == artifact {
                return history
            }
            let stored = recipes(ofModule: module).compactMap { recipe -> Int? in
                guard let key = AnalysisKey(module: module, recipe: recipe) else { return nil }
                return (try? decodeManifest(at: manifestURL(key)))?.reading?.rev
            }.max() ?? 0
            let newest = history.revisions.map(\.rev).max() ?? 0
            var revision = ReviewRevision(rev: newest + 1, review: review, description: reading.description,
                                          artifact: artifact, changedFunctions: changed,
                                          recordedAt: Timestamps.now(), by: by, publisher: publisher,
                                          profile: reading.profile)
            if let last = history.revisions.indices.last, history.revisions[last].rev == newest, newest > stored {
                revision.rev = newest
                revision.changedFunctions = artifact.flatMap {
                    changedFunctions(in: $0, after: revisionBefore(rev: newest, in: history.revisions))
                }
                history.revisions[last] = revision
            } else {
                history.revisions.append(revision)
            }
            try atomicWrite(try encoder.encode(history), to: url)
            return history
        }
    }

    public func reviewHistory(module: SHA256Digest) throws -> ReviewHistory? {
        let url = reviewHistoryURL(module)
        guard hasFile(url) else { return nil }
        do {
            return try decoder.decode(ReviewHistory.self, from: readFile(url))
        } catch {
            throw CodeAnalysisError.io("\(url.path): \(error)")
        }
    }

    /// Every module's history; an unreadable one is left out here and
    /// reported by `verify`.
    public func reviewHistories() -> [ReviewHistory] {
        contents(of: reviewsURL).compactMap { folder in
            SHA256Digest(hex: folder.lastPathComponent).flatMap { try? reviewHistory(module: $0) }
        }
    }

    // MARK: - References

    @discardableResult
    public func setRef(_ name: String, analyses keys: [AnalysisKey]) throws -> AnalysisRef {
        let url = try refURL(name)
        for key in keys {
            guard try analysis(module: key.module, recipe: key.recipe) != nil else {
                throw CodeAnalysisError.analysisMissing(key.description)
            }
        }
        let record = AnalysisRef(name: name, analyses: Array(Set(keys)).sorted(),
                                 updatedAt: Timestamps.now())
        return try withLock {
            try atomicWrite(try encoder.encode(record), to: url)
            return record
        }
    }

    public func refs() -> [AnalysisRef] {
        return contents(of: refsURL)
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(AnalysisRef.self,
                                              from: readFile($0)) }
            .sorted { $0.name < $1.name }
    }

    public func referencedKeys() -> Set<AnalysisKey> {
        Set(refs().flatMap(\.analyses))
    }

    @discardableResult
    public func removeRef(_ name: String) throws -> Bool {
        let url = try refURL(name)
        return try withLock {
            guard hasFile(url) else { return false }
            try removeFile(url)
            return true
        }
    }

    // MARK: - Integrity

    /// Every object's hash, every manifest's path and artifact, every
    /// reference's target. Empty means the store is sound.
    public func verify() -> [String] {
        var problems: [String] = []
        // A mirror holds what was asked of it and fetches the rest: an object
        // it has not got is not a problem of the store.
        let lacks: (SHA256Digest) -> Bool = { self.partSource == nil && !self.hasObject($0) }
        let objects = contents(of: objectsURL)
        for url in objects {
            let name = url.lastPathComponent
            guard let digest = SHA256Digest(hex: name) else {
                problems.append("objects/\(name): not a SHA-256 name")
                continue
            }
            guard let data = try? readFile(url) else {
                problems.append("objects/\(name): cannot be read")
                continue
            }
            do {
                _ = try unpacked(data, digest: digest)
            } catch CodeAnalysisError.objectMissing(let part) {
                // A mirror holds what was asked of it, and fetches the rest.
                if partSource == nil { problems.append("objects/\(name): part \(part) is missing") }
            } catch {
                problems.append("objects/\(name): bytes hash to \(SHA256Digest(data: data).hex)")
            }
        }

        let loaded = loadedManifests()
        problems += loaded.problems
        for entry in loaded.loaded {
            let manifest = entry.manifest
            guard let key = manifest.key else {
                problems.append("\(entry.module)/\(entry.recipe): manifest key is not a name")
                continue
            }
            if key.module.hex != entry.module || key.recipe != entry.recipe {
                problems.append("\(entry.module)/\(entry.recipe): manifest names \(key.description)")
            }
            if lacks(manifest.artifact.sha256) {
                problems.append("\(key.description): artifact \(manifest.artifact.sha256.hex) is missing")
            }
            if let review = manifest.reading?.review, lacks(review) {
                problems.append("\(key.description): review document \(review.hex) is missing")
            }
            if let description = manifest.reading?.description, lacks(description) {
                problems.append("\(key.description): module description \(description.hex) is missing")
            }
        }

        // A history entry ahead of every manifest of its project is a publish
        // that stopped after recording the revision.
        let readings = loaded.loaded.map(\.manifest) + conflicts()
        for folder in contents(of: reviewsURL) {
            let name = folder.lastPathComponent
            guard let module = SHA256Digest(hex: name) else {
                problems.append("reviews/\(name): not a SHA-256 name")
                continue
            }
            guard let history = try? reviewHistory(module: module) else {
                problems.append("reviews/\(name): cannot be read")
                continue
            }
            for revision in history.revisions {
                if lacks(revision.review) {
                    problems.append("reviews/\(name): revision \(revision.rev): "
                                    + "review document \(revision.review.hex) is missing")
                }
                if let description = revision.description, lacks(description) {
                    problems.append("reviews/\(name): revision \(revision.rev): "
                                    + "module description \(description.hex) is missing")
                }
                if let artifact = revision.artifact, lacks(artifact) {
                    problems.append("reviews/\(name): revision \(revision.rev): "
                                    + "artifact \(artifact.hex) is missing")
                }
            }
            if let rev = history.revisions.map(\.rev).max() {
                let named = readings.filter { $0.module.sha256 == module }.compactMap(\.reading?.rev).max()
                if named.map({ $0 < rev }) ?? true {
                    problems.append("reviews/\(name): revision \(rev) is ahead of its analysis"
                                    + (named.map { " (revision \($0))" } ?? ""))
                }
            }
        }

        for manifest in conflicts() where lacks(manifest.artifact.sha256) {
            problems.append("conflicts/\(manifest.key?.description ?? "?"): artifact "
                            + "\(manifest.artifact.sha256.hex) is missing")
        }

        problems += verifyProjects()
        problems += verifyTypeArchives()
        problems += verifyLibrarySources()
        problems += verifyTranslations()

        let refEntries = contents(of: refsURL).filter { $0.pathExtension == "json" }
        for url in refEntries {
            guard let data = try? readFile(url),
                  let record = try? decoder.decode(AnalysisRef.self, from: data) else {
                problems.append("refs/\(url.lastPathComponent): cannot be read")
                continue
            }
            for key in record.analyses {
                if (try? analysis(module: key.module, recipe: key.recipe)) == nil {
                    problems.append("refs/\(record.name): no analysis for \(key.description)")
                }
            }
        }
        return problems
    }

    // MARK: - Collection

    /// Remove objects no manifest names; with `deleteUnreferencedAnalyses`,
    /// also analyses no reference names. A dry run reports without deleting.
    public func collectGarbage(dryRun: Bool = true,
                               deleteUnreferencedAnalyses: Bool = false) throws -> GarbageReport {
        let referenced = referencedKeys()
        // One that cannot be read stops the collection: its objects are not garbage.
        let all = try manifestsToWrite().map(\.manifest)
        let keep: [AnalysisManifest]
        let drop: [AnalysisManifest]
        if deleteUnreferencedAnalyses {
            keep = all.filter { manifest in
                manifest.key.map(referenced.contains) ?? false
            }
            drop = all.filter { manifest in
                manifest.key.map { !referenced.contains($0) } ?? false
            }
        } else {
            keep = all
            drop = []
        }
        // An object stays while a kept manifest names it: as its artifact, or
        // as the review document or the description of its reading. A reading
        // kept aside is still a person's to choose, so its objects stay too.
        let named = keep + conflicts()
        // Every document a history names stays too: the history is the base
        // for a diff, and pruning it is what lets its documents go.
        let keepObjects = Set(named.map(\.artifact.sha256))
            .union(named.flatMap { $0.reading?.objects ?? [] })
            .union(reviewHistories().flatMap { $0.revisions.flatMap(\.objects) })
            // The library registry's entries, every version its histories keep.
            .union(try libraryObjects())
            .union(journalObjects())
            .union(try translationObjects())
        // A kept artifact's functions and sections are kept with it, and so
        // are its code index and its module's bytes.
        let keptParts = Set(keepObjects.flatMap { parts(of: $0) })
            .union(indexObjects(artifacts: keepObjects, modules: keptModules(named)))
        let orphanObjects = contents(of: objectsURL).filter {
            guard let digest = SHA256Digest(hex: $0.lastPathComponent) else { return true }
            return !keepObjects.contains(digest) && !keptParts.contains(digest)
        }
        let report = GarbageReport(objects: orphanObjects.count, analyses: drop.count,
                                   keptAnalyses: keep.count, keptObjects: keepObjects.count,
                                   dryRun: dryRun)
        guard !dryRun else { return report }

        return try withLock {
            for manifest in drop {
                guard let key = manifest.key else { continue }
                try? FileManager.default.removeItem(at: manifestURL(key).deletingLastPathComponent())
            }
            // An index being made names its objects only when it is done:
            // what the indexes name is read again once none is being made.
            try withIndexLock {
                let indexed = indexObjects(artifacts: keepObjects, modules: keptModules(named))
                for url in orphanObjects {
                    if let digest = SHA256Digest(hex: url.lastPathComponent), indexed.contains(digest) { continue }
                    try? removeFile(url)
                }
                pruneIndexes(keeping: keepObjects, objects: keptParts.union(indexed))
            }
            for folder in contents(of: analysesURL) {
                if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                    try? FileManager.default.removeItem(at: folder)
                }
            }
            try dropStrayTranslations()
            for url in contents(of: tmpURL) {
                try? removeFile(url)
            }
            return report
        }
    }

    /// The modules whose bytes a collection keeps: those a kept analysis,
    /// a history or a kept Ghidra project names — a module created and not
    /// yet published has a project, and its bytes wait for its first index.
    private func keptModules(_ named: [AnalysisManifest]) -> Set<SHA256Digest> {
        Set(named.map(\.module.sha256))
            .union(reviewHistories().map(\.module))
            .union(projects())
    }

    // MARK: - Bundles

    /// Write the chosen analyses and their objects as a stored zip. The
    /// bundle is what a project carries to another machine.
    @discardableResult
    public func exportBundle(_ keys: [AnalysisKey], to url: URL) throws -> BundleInfo {
        var manifests: [AnalysisManifest] = []
        for key in keys {
            guard let manifest = try analysis(module: key.module, recipe: key.recipe) else {
                throw CodeAnalysisError.analysisMissing(key.description)
            }
            manifests.append(manifest)
        }
        let info = BundleInfo(createdAt: Timestamps.now(), analyses: keys)
        var entries: [String: Data] = ["bundle.json": try encoder.encode(info)]
        for manifest in manifests {
            guard let key = manifest.key else {
                throw CodeAnalysisError.invalidRecipe(manifest.recipe.id)
            }
            let manifestURL = manifestURL(key)
            entries["analyses/\(key.description)/manifest.json"] = try readFile(manifestURL)
            try addToBundle(manifest.artifact.sha256, entries: &entries)
            // The reading travels with its rendering.
            for named in manifest.reading?.objects ?? [] {
                try addToBundle(named, entries: &entries)
            }
        }
        try BundleArchive.write(entries: entries, to: url)
        return info
    }

    /// Read a bundle and take each analysis it carries by the rule
    /// `putAnalysis` follows: a new key or a newer reading is written, the
    /// same artifact is left as it is, another project's reading is kept
    /// aside under `conflicts/`, and the rest is skipped. Every object that
    /// matches its hash is stored, so a workspace naming a skipped artifact
    /// still opens it. Only a bundle with no readable `bundle.json` throws.
    ///
    /// An artifact the bundle holds only part of is taken when the bundle and
    /// this store together hold all of it, and one with a link this registry
    /// holds no entry for is not taken.
    @discardableResult
    public func importBundle(from url: URL) throws -> BundleImport {
        let entries = try BundleArchive.read(from: url)
        guard let bundleData = entries["bundle.json"],
              let bundle = try? decoder.decode(BundleInfo.self, from: bundleData) else {
            throw CodeAnalysisError.bundleInvalid("bundle.json is missing or unreadable")
        }
        guard bundle.schema == CodeAnalysisSchema.current else {
            throw CodeAnalysisError.bundleInvalid("schema \(bundle.schema) is not \(CodeAnalysisSchema.current)")
        }
        var result = BundleImport()
        for key in bundle.analyses {
            switch try changing("the import of \(key.description)", { try $0.take(key, from: entries) }) {
            case .imported(let manifest): result.imported.append(manifest)
            case .unchanged(let manifest): result.unchanged.append(manifest)
            case .skipped(let entry): result.skipped.append(entry)
            case .conflict(let entry): result.conflicts.append(entry)
            }
        }
        return result
    }

    private enum Taken {
        case imported(AnalysisManifest)
        case unchanged(AnalysisManifest)
        case skipped(BundleImport.Entry)
        case conflict(BundleImport.Entry)
    }

    private func take(_ key: AnalysisKey, from entries: [String: Data]) throws -> Taken {
        let name = key.description
        func skipped(_ reason: String, _ kind: BundleImport.Entry.Kind) -> Taken {
            .skipped(.init(key: name, reason: reason, kind: kind))
        }
        let manifestPath = "analyses/\(name)/manifest.json"
        guard let manifestData = entries[manifestPath],
              var manifest = try? decoder.decode(AnalysisManifest.self, from: manifestData) else {
            return skipped("\(manifestPath) is missing or unreadable", .damaged)
        }
        guard manifest.schema == CodeAnalysisSchema.current else {
            return skipped("schema is not \(CodeAnalysisSchema.current)", .damaged)
        }
        guard manifest.key == key else { return skipped("the manifest names another analysis", .damaged) }
        let came = manifest.artifact.sha256, objectPath = "objects/\(came.hex)"
        let raw: Data
        if let artifact = entries[objectPath], SHA256Digest(data: artifact) == came {
            raw = artifact
        } else if let root = entries["roots/\(came.hex)"] {
            do {
                guard let whole = try wholeArtifact(root, of: came, entries: entries) else {
                    return skipped("the bundle holds only part of this artifact, and the store does not have the rest", .incomplete)
                }
                raw = whole
            } catch {
                return skipped("\(objectPath): \(error)", .damaged)
            }
        } else if hasObject(came) {
            raw = try object(came)
        } else {
            return skipped("\(objectPath) is missing or does not match its hash", .damaged)
        }
        let index = try libraryIndex()
        if let stray = strayLink(in: raw, index: index) { return skipped(stray, .incomplete) }
        let decided = try decide(raw, index: index)
        try repairObject(decided.artifact)
        // A bundle written before documents travelled has none; the
        // analysis still imports, and `verify` names the missing document.
        for named in manifest.reading?.objects ?? [] {
            if let document = entries["objects/\(named.hex)"], SHA256Digest(data: document) == named {
                try putObject(document)
            }
        }
        if decided.digest != came {
            manifest.relinkedFrom = manifest.relinkedFrom ?? came
            manifest.artifact = AnalysisArtifact(sha256: decided.digest, size: decided.artifact.count,
                                                 mediaType: manifest.artifact.mediaType)
            manifest.stats = ArtifactStats.count(in: decided.artifact)
            if let review = manifest.reading?.review, hasObject(review) {
                manifest.reading?.review = try putObject(ModuleFormat.review(try object(review), of: decided.stored))
            }
        }
        let target = manifestURL(key)
        guard hasFile(target), let existing = try? decodeManifest(at: target) else {
            try putManifest(manifest, as: decided, at: target)
            return .imported(manifest)
        }
        if existing.artifact.sha256 == decided.digest { return .unchanged(existing) }
        switch ReadingOrder(incoming: manifest.reading, stored: existing.reading) {
        case .newer:
            try putManifest(manifest, as: decided, at: target)
            return .imported(manifest)
        case .notNewer:
            return skipped("the store holds a later revision of this reading", .olderRevision)
        case .unreviewedOverReviewed:
            return skipped("the store holds a reviewed reading", .reviewedStored)
        case .unreviewed:
            return skipped("the store holds another analysis", .otherAnalysis)
        case .otherProject:
            try putObject(decided.artifact)
            try atomicWrite(try encoder.encode(manifest), to: conflictURL(for: manifest, key: key))
            return .conflict(.init(key: name, reason: "the store holds another project's reading", kind: .otherProject))
        }
    }

    // MARK: - Files

    private struct LoadedManifest {
        let module: String
        let recipe: String
        let manifest: AnalysisManifest
    }

    private func loadedManifests() -> (loaded: [LoadedManifest], problems: [String]) {
        var loaded: [LoadedManifest] = []
        var problems: [String] = []
        for moduleFolder in contents(of: analysesURL) {
            guard isDirectory(moduleFolder) else { continue }
            for recipeFolder in contents(of: moduleFolder) {
                guard isDirectory(recipeFolder) else { continue }
                let url = recipeFolder.appendingPathComponent("manifest.json")
                guard hasFile(url) else { continue }
                do {
                    let manifest = try decodeManifest(at: url)
                    loaded.append(LoadedManifest(module: moduleFolder.lastPathComponent,
                                                 recipe: recipeFolder.lastPathComponent,
                                                 manifest: manifest))
                } catch {
                    problems.append("\(moduleFolder.lastPathComponent)/"
                                    + "\(recipeFolder.lastPathComponent): \(error)")
                }
            }
        }
        return (loaded, problems)
    }

    func decodeManifest(at url: URL) throws -> AnalysisManifest {
        do {
            return try decoder.decode(AnalysisManifest.self, from: readFile(url))
        } catch {
            throw CodeAnalysisError.io("\(url.path): \(error)")
        }
    }

    func contents(of url: URL) -> [URL] {
        names(in: url).map { url.appendingPathComponent($0) }
    }

    func isDirectory(_ url: URL) -> Bool {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false { return true }
        let prefix = url.path + "/"
        return draft?.written.contains { $0.data != nil && $0.path.hasPrefix(prefix) } ?? false
    }

    func atomicWrite(_ data: Data, to url: URL) throws {
        guard !isDoored(url) else {
            throw CodeAnalysisError.io("\(url.path) is written through the store's door only")
        }
        try placeFile(data, at: url)
    }

    /// A file put in its place, a doored one too: for the door, for a mirror's
    /// copy of a served store, and for a commit's own files.
    func placeFile(_ data: Data, at url: URL) throws {
        if let draft { return write(data, to: url, in: draft) }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        do {
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw CodeAnalysisError.io("\(url.path): \(error)")
        }
    }

    func withLock<T>(_ body: () throws -> T) throws -> T {
        // A draft writes nothing another writer could meet.
        if draft != nil { return try body() }
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else {
            throw CodeAnalysisError.io("cannot open \(lockURL.path): \(String(cString: strerror(errno)))")
        }
        defer {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        guard flock(descriptor, LOCK_EX) == 0 else {
            throw CodeAnalysisError.io("cannot lock \(lockURL.path): \(String(cString: strerror(errno)))")
        }
        try checkForm()
        settleStagesLocked()
        return try body()
    }

    var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    var decoder: JSONDecoder { JSONDecoder() }
}

/// The counts a manifest carries, read from the artifact without knowing the
/// artifact's own model. The Code panel will read the model; the store only
/// needs enough to list and to show what an analysis holds.
enum ArtifactStats {
    static func count(in data: Data) -> AnalysisStats {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return AnalysisStats()
        }
        let functions = root["functions"] as? [[String: Any]] ?? []
        let instructions = functions.reduce(0) { total, function in
            total + ((function["instructions"] as? [Any])?.count ?? 0)
        }
        var levels: [String: Int] = [:]
        for function in functions {
            // A link's row holds no level of its own: it is the registry's.
            let level = function["registry"] != nil ? "library" : function["review_level"] as? String
            if let level { levels[level, default: 0] += 1 }
        }
        return AnalysisStats(
            functions: functions.count,
            instructions: instructions,
            strings: (root["strings"] as? [Any])?.count ?? 0,
            postCodeWrites: (root["post_codes"] as? [Any])?.count ?? 0,
            statusCodeCandidates: (root["status_code_calls"] as? [Any])?.count ?? 0,
            reviewLevels: levels.isEmpty ? nil : levels,
            ungrouped: ungrouped(in: data)?.count)
    }

    /// What no group holds (`CodeNodes.ungrouped`); nil for bytes that are no
    /// artifact this build reads.
    static func ungrouped(in data: Data) -> [String]? {
        guard let artifact = try? JSONDecoder().decode(CodeArtifact.self, from: data) else { return nil }
        return CodeNodes(artifact: artifact, read: nil).ungrouped ?? []
    }
}
