import Foundation
import PlatformKit

/// The one way to the registry's index and to a stored analysis
/// (`Design/TOOL_CONTRACTS.md` §7.7): a function of a stored analysis is a link
/// or the module's own, decided here for whoever writes, and a registry that
/// changes takes every stored analysis with it in the same commit.
/// `atomicWrite` refuses these files to all other code.
extension ContentStore {
    /// One module whose stored functions became links.
    public struct Relinked: Codable, Equatable, Sendable {
        public var module: SHA256Digest
        public var recipe: String
        public var links: Int
    }

    /// An artifact in the form a store holds, decided against the registry.
    /// Only the door makes one, and a manifest is written with nothing else.
    struct Decided {
        let artifact: Data
        let digest: SHA256Digest
        let stored: ModuleFormat.Stored

        fileprivate init(_ stored: ModuleFormat.Stored) {
            artifact = stored.artifact
            digest = SHA256Digest(data: stored.artifact)
            self.stored = stored
        }
    }

    /// Whether a file is written through the door only. A mirror copies what
    /// the served store decided, and has none.
    func isDoored(_ url: URL) -> Bool {
        url.path == libraryIndexURL.path
            || (url.lastPathComponent == "manifest.json" && url.path.hasPrefix(analysesURL.path + "/"))
    }

    /// Only a mirror takes the served store's files as they are.
    func requireMirror() throws {
        guard isMirror else {
            throw CodeAnalysisError.io("\(root.path) is a store of its own, and takes nothing as a mirror does")
        }
    }

    // MARK: - An analysis

    /// Link or own for every function of `raw` that comes with its text.
    func decide(_ raw: Data, index: LibraryIndex) throws -> Decided {
        let export = ModuleFormat.Export(raw)
        return Decided(try ModuleFormat.stored(export, index: index,
                                               code: try libraryCode(for: export, index: index)).checked())
    }

    /// The manifest of a decided artifact, written with it.
    func putManifest(_ manifest: AnalysisManifest, as decided: Decided, at url: URL) throws {
        guard manifest.artifact.sha256 == decided.digest else {
            throw CodeAnalysisError.analysisMismatch("the manifest names another artifact than the one decided")
        }
        try putObject(decided.artifact)
        try placeFile(try encoder.encode(manifest), at: url)
    }

    /// What a manifest says beside its artifact: its source, its counts, its reading.
    func amendManifest(_ manifest: AnalysisManifest, at url: URL) throws {
        guard try decodeManifest(at: url).artifact.sha256 == manifest.artifact.sha256 else {
            throw CodeAnalysisError.analysisMismatch("the analysis has another artifact now")
        }
        try placeFile(try encoder.encode(manifest), at: url)
    }

    /// Why an artifact from outside cannot be stored: a link of it to what this
    /// registry holds neither as an entry nor as a record, or without its code.
    /// A link has no text, so it cannot become the module's own.
    func strayLink(in artifact: Data, index: LibraryIndex) -> String? {
        let object = (try? JSONSerialization.jsonObject(with: artifact)) as? [String: Any]
        for function in object?["functions"] as? [[String: Any]] ?? [] {
            guard function["instructions"] == nil, let number = function["registry"] as? String else { continue }
            let body = function["body"] as? String, place = function["entry"] as? String ?? "?"
            guard let standing = index.standing(number, body: body) else {
                return "the function at \(place) links to the library entry \(number), which this store's registry does not hold"
            }
            guard let code = index.code(ofBody: body, entry: standing.id), hasObject(code) else {
                return "the function at \(place) links to the library entry \(number), whose code this store does not hold"
            }
        }
        return nil
    }

    // MARK: - The registry

    /// The registry's index written, and in the same commit every stored
    /// analysis one of whose functions it now decides otherwise.
    @discardableResult
    func putLibraryIndex(_ changed: LibraryIndex) throws -> [Relinked] {
        guard draft != nil else { return try changing("the registry") { try $0.putLibraryIndex(changed) } }
        let before = try libraryIndex(), declared = try declaredLibrariesAsWritten()
        var index = changed
        learnLanguages(&index)
        try placeFile(try encoder.encode(index), at: libraryIndexURL)
        // Another table of libraries may let any function call another.
        let table = declared != nil && declared != index.libraries
        let bodies = table ? nil : index.bodiesDecidedOtherwise(than: before)
        if let bodies, bodies.isEmpty { return [] }
        return try relink(bodies: bodies, index: index)
    }

    /// The table of libraries as the index has it written, which reading it
    /// (`libraryIndex`) completes with this build's own.
    private func declaredLibrariesAsWritten() throws -> [String: LibraryDefinition]? {
        struct Written: Decodable { var libraries: [String: LibraryDefinition]? }
        guard hasFile(libraryIndexURL) else { return nil }
        do {
            return try decoder.decode(Written.self, from: readFile(libraryIndexURL)).libraries
        } catch {
            throw CodeAnalysisError.storeUnreadable(file: libraryIndexURL.path, module: nil, why: "\(error)")
        }
    }

    /// This build's table of libraries written into the index, when the index
    /// has another: what may call what is the registry's word, and changes with
    /// the analyses it decides.
    @discardableResult
    public func settleLibraryTable() throws -> [Relinked] {
        try changing("the table of libraries") { store in
            let index = try store.libraryIndex()
            guard let written = try store.declaredLibrariesAsWritten(), written != index.libraries else { return [] }
            return try store.putLibraryIndex(index)
        }
    }

    /// The language of each entry that says none, from an analysis of a module it came from.
    func learnLanguages(_ index: inout LibraryIndex) {
        for (id, entry) in index.entries where entry.language == nil {
            for module in [entry.source.module] + entry.variants.map(\.module) {
                guard let language = (try? analysis(module: module))?.module.language
                    .flatMap(LibraryIndex.languageGroup) else { continue }
                index.entries[id]?.language = language
                break
            }
        }
    }

    /// Every stored analysis holding one of `bodies`, nil for all of them,
    /// brought to the registry as `index` has it. One that cannot be read stops
    /// the write, but for the one the write itself replaces.
    func relink(bodies: Set<String>?, index: LibraryIndex) throws -> [Relinked] {
        let wanted = bodies?.map { Data($0.utf8) }
        var done: [Relinked] = []
        for (url, found) in try manifestsToWrite() {
            try Platform.step {
                let isReplaced = found.key == replacing
                do {
                    // The artifact's root lists every function's body: most analyses end here.
                    if let wanted, let root = try objectRoot(found.artifact.sha256),
                       !wanted.contains(where: { root.range(of: $0) != nil }) { return }
                    let whole = try object(found.artifact.sha256)
                    if let wanted, !wanted.contains(where: { whole.range(of: $0) != nil }) { return }
                    let decided = try decide(whole, index: index)
                    guard decided.artifact != whole else { return }
                    var manifest = found
                    if let review = found.reading?.review {
                        manifest.reading?.review = try putObject(ModuleFormat.review(try object(review), of: decided.stored))
                    }
                    manifest.relinkedFrom = found.relinkedFrom ?? found.artifact.sha256
                    manifest.artifact = AnalysisArtifact(sha256: decided.digest, size: decided.artifact.count,
                                                         mediaType: found.artifact.mediaType)
                    manifest.stats = ArtifactStats.count(in: decided.artifact)
                    try putManifest(manifest, as: decided, at: url)
                    done.append(Relinked(module: found.module.sha256, recipe: found.recipe.id,
                                         links: decided.stored.functions.count))
                } catch let error as CodeAnalysisError {
                    if isReplaced { return }
                    if case .storeUnreadable = error { throw error }
                    throw CodeAnalysisError.storeUnreadable(file: url.path, module: found.module.sha256.hex, why: "\(error)")
                }
            }
        }
        return done
    }

    /// Every stored analysis, for a write that must know them all: one that
    /// cannot be read is an error here, where `analyses` leaves it out.
    func manifestsToWrite() throws -> [(url: URL, manifest: AnalysisManifest)] {
        var found: [(url: URL, manifest: AnalysisManifest)] = []
        for folder in contents(of: analysesURL).sorted(by: { $0.path < $1.path }) where isDirectory(folder) {
            for recipe in contents(of: folder).sorted(by: { $0.path < $1.path }) where isDirectory(recipe) {
                let url = recipe.appendingPathComponent("manifest.json")
                guard hasFile(url) else { continue }
                do {
                    found.append((url, try decodeManifest(at: url)))
                } catch {
                    if let replacing, manifestURL(replacing).path == url.path { continue }
                    throw CodeAnalysisError.storeUnreadable(file: url.path, module: folder.lastPathComponent, why: "\(error)")
                }
            }
        }
        return found
    }

    /// The code objects an artifact's functions are compared with.
    func libraryCode(for artifact: ModuleFormat.Export, index: LibraryIndex) throws -> [SHA256Digest: Data] {
        var code: [SHA256Digest: Data] = [:]
        for digest in ModuleFormat.codeNeeded(artifact, index: index) {
            do {
                code[digest] = try object(digest)
            } catch {
                throw CodeAnalysisError.storeUnreadable(file: objectURL(digest).path, module: nil,
                                                        why: "the code of a library entry: \(error)")
            }
        }
        return code
    }

    /// The entries without their code: a commit that writes the index has none
    /// (S4), or whether a function is one of them could not be answered.
    public func entriesWithoutCode() throws -> [(id: String, name: String, body: String)] {
        try libraryIndex().entries.sorted { $0.key < $1.key }.flatMap { id, entry in
            entry.variants.filter { $0.code == nil }.map { (id, entry.name, $0.body.key) }
        }
    }
}

extension LibraryIndex {
    /// Where a stored link leads, whatever the registry has learned since: only
    /// its module's publish judges it again.
    public enum Standing: Equatable, Sendable {
        case entry(String)
        /// A body taken out: its record keeps the text and the code.
        case record(LibraryTakenOut)

        public var id: String {
            switch self {
            case .entry(let id): return id
            case .record(let out): return out.id
            }
        }
    }

    /// The entry or the record a link of number `number` names. A body split
    /// off to another entry is followed there.
    public func standing(_ number: String, body: String?) -> Standing? {
        func holds(_ variants: [LibraryVariant]) -> Bool {
            guard let body else { return false }
            return variants.contains { $0.body.key == body || (LibraryBody.isShort(key: body) && $0.body.shape == Self.shape(of: body)) }
        }
        let entry = entries[number]
        if let entry, holds(entry.variants) { return .entry(number) }
        if let out = (takenOut ?? [:]).values.first(where: { $0.id == number && holds([$0.variant]) }) { return .record(out) }
        // A split makes the body an entry under its key; another entry may hold
        // the same bytes, calling something else.
        if let body, let split = entries[body], holds(split.variants) { return .entry(body) }
        if let body, let id = bodies[body] { return .entry(id) }
        if entry != nil { return .entry(number) }
        return (body.flatMap { takenOut?[$0] } ?? takenOut?[number]).map(Standing.record)
    }

    static func shape(of key: String) -> String { key.split(separator: "-").prefix(2).joined(separator: "-") }

    /// The bodies for which what §7.2 reads is not what it was: a function
    /// stored as a module's own may be an entry now. One no entry holds any
    /// more, or none holds with its code, makes no link; a link that stands stays.
    func bodiesDecidedOtherwise(than before: LibraryIndex) -> Set<String> {
        struct Holder: Equatable {
            var variant: LibraryVariant
            var kind: String
            var language: String?
        }
        func holders(_ index: LibraryIndex) -> [String: [String: Holder]] {
            var found: [String: [String: Holder]] = [:]
            for (id, entry) in index.entries {
                for variant in entry.variants {
                    var read = variant
                    // Neither decides which function it is.
                    read.module = SHA256Digest(data: Data())
                    read.codes = nil
                    found[variant.body.key, default: [:]][id] = Holder(variant: read, kind: entry.kind, language: entry.language)
                }
            }
            return found
        }
        let old = holders(before)
        return Set(holders(self).filter { body, now in
            guard now.values.contains(where: { $0.variant.code != nil }) else { return false }
            guard var was = old[body] else { return true }
            // A language learned takes an entry out of the question, and so
            // matters only where another is left.
            if now.count == 1 { for id in was.keys where was[id]?.language == nil { was[id]?.language = now[id]?.language } }
            return was != now
        }.keys)
    }
}
