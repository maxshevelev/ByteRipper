import Foundation

/// A revision's code index: the module's nodes — its types, tables,
/// variables and peripherals as C — and where each thing the C names is
/// used, made once by the store that holds the artifact and kept beside it.
/// The app and an agent read the same index, and neither builds it.
///
/// What is kept:
/// - the module's bytes, an object under the module's own name — the
///   SHA-256 of those bytes — which a table's values are read from;
/// - one object of usages per function (`CodeUsages.Part`), named in
///   `indexes/v<N>/functions/` by what it was made of, so a function a new
///   revision did not change keeps its object, and a reader that holds it
///   fetches nothing for it;
/// - one object for the nodes and their usages (`CodeIndexNodes`);
/// - the record naming them for an artifact (`CodeIndexRecord`), in
///   `indexes/v<N>/artifacts/`.
///
/// A record is made again when `CodeNodes` writes its nodes otherwise now
/// (`currentNodesText`), when the library registry the functions were
/// read through has changed, when the module's bytes have arrived since, or
/// when an object it names is gone. A mirror makes nothing: it asks the
/// server, which makes what it lacks.
public struct CodeIndexRecord: Codable, Equatable, Sendable {
    /// What a reader has to know to read the index: the parts' format and
    /// what a usage means. Raised when a reader of the version before would
    /// read it wrongly, and only then: a server and an app of different
    /// versions do not read each other's index, so raising it makes both be
    /// updated at once. The folders are named by it, a function's key and
    /// every part carry it, and a part of another version is not read.
    public static let currentVersion = 4
    /// What the nodes' own C looks like, and where its usages stand. Raised
    /// when `CodeNodes` writes the same node otherwise, or `CodeUsages` places
    /// a name in it otherwise: a store that makes indexes makes them again, and
    /// a reader of any build shows what it is given.
    /// 1: an array in a constant is its elements, not one number.
    /// 2: a single structure datum prints a field on each line.
    /// 3: a library's types are nodes of their library (TOOL_CONTRACTS §16.1 L4).
    /// 4: a header's scalar (`UINT32`, `BOOLEAN`) is no node.
    /// 5: a header's alias of a scalar (`EFI_PHYSICAL_ADDRESS`) is one again.
    /// 6: a library type the module wrote counts for its level, one with no
    ///    library named does not, and an own type withdrawn as a library's
    ///    says which (TOOL_CONTRACTS §16.1 L3, L4).
    /// 7: a library's function type the C names is a node, and a function-pointer
    ///    typedef a structure's field is declared with comes with the structure.
    /// 8: the nodes say what no group holds (`ungrouped`); kept nodes of 7
    ///    have none, and read it as not known.
    /// 9: a datum whose value is a name (`gST = NULL`) is defined at its own
    ///    name, not at the value.
    public static let currentNodesText = 9

    public let version: Int
    /// The `currentNodesText` the nodes were made by; nil before it was kept.
    public let nodesText: Int?
    public let artifact: SHA256Digest
    /// The module whose bytes the tables were read from; nil when the store
    /// had none.
    public let module: SHA256Digest?
    /// The library registry the functions were read through: the digest of
    /// its index, or `none`.
    public let registry: String
    /// Each function's usages, in the artifact's order.
    public let functions: [Function]
    /// The nodes and their usages.
    public let nodes: SHA256Digest

    public struct Function: Codable, Equatable, Sendable {
        public let entry: CodeAddress
        public let usages: SHA256Digest

        public init(entry: CodeAddress, usages: SHA256Digest) {
            self.entry = entry
            self.usages = usages
        }
    }

    public init(version: Int, artifact: SHA256Digest, module: SHA256Digest?, registry: String,
                functions: [Function], nodes: SHA256Digest, nodesText: Int? = nil) {
        self.version = version
        self.nodesText = nodesText
        self.artifact = artifact
        self.module = module
        self.registry = registry
        self.functions = functions
        self.nodes = nodes
    }

    /// Every object the record names.
    public var objects: [SHA256Digest] { functions.map(\.usages) + [nodes] }
}

/// The nodes of a revision and their usages, as one object.
public struct CodeIndexNodes: Codable, Equatable, Sendable {
    public let version: Int
    public let nodes: CodeNodes
    public let usages: CodeUsages.Part

    public init(version: Int, nodes: CodeNodes, usages: CodeUsages.Part) {
        self.version = version
        self.nodes = nodes
        self.usages = usages
    }
}

extension ContentStore {
    var indexesURL: URL {
        root.appendingPathComponent("indexes", isDirectory: true)
            .appendingPathComponent("v\(CodeIndexRecord.currentVersion)", isDirectory: true)
    }

    private func indexRecordURL(_ artifact: SHA256Digest) -> URL {
        indexesURL.appendingPathComponent("artifacts", isDirectory: true)
            .appendingPathComponent("\(artifact.hex).json", isDirectory: false)
    }

    private func functionUsagesURL(_ key: SHA256Digest) -> URL {
        indexesURL.appendingPathComponent("functions", isDirectory: true)
            .appendingPathComponent(key.hex, isDirectory: false)
    }

    private static let indexEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    // MARK: - The module's bytes

    /// Keeps a module's bytes, which must be what `module` names.
    @discardableResult
    public func putModuleBytes(_ bytes: Data, module: SHA256Digest) throws -> SHA256Digest {
        guard SHA256Digest(data: bytes) == module else {
            throw CodeAnalysisError.objectCorrupt(module.hex)
        }
        return try putObject(bytes)
    }

    /// Whether the store keeps a module's bytes.
    public func hasModuleBytes(_ module: SHA256Digest) -> Bool { hasObject(module) }

    // MARK: - Records

    /// The record kept for an artifact, as it is: not checked, not made.
    public func storedCodeIndex(of artifact: SHA256Digest) -> CodeIndexRecord? {
        guard let data = try? readFile(indexRecordURL(artifact)),
              let record = try? JSONDecoder().decode(CodeIndexRecord.self, from: data),
              record.version == CodeIndexRecord.currentVersion, record.artifact == artifact else { return nil }
        return record
    }

    /// The digest of the library registry the store reads functions
    /// through now.
    func registryState() -> String {
        guard let data = try? readFile(libraryIndexURL) else { return "none" }
        return SHA256Digest(data: data).hex
    }

    /// The index of an artifact of `module`: the kept record when it is
    /// current, or else one made now and kept. A mirror asks its server, and
    /// keeps the answer; out of reach, it answers with what it kept.
    public func codeIndex(of artifact: SHA256Digest, module: SHA256Digest) throws -> CodeIndexRecord {
        if let partSource, let index = partSource.index {
            do {
                if let data = try index(artifact, module) {
                    let record = try JSONDecoder().decode(CodeIndexRecord.self, from: data)
                    guard record.version == CodeIndexRecord.currentVersion else {
                        throw CodeAnalysisError.indexVersion(found: record.version, expected: CodeIndexRecord.currentVersion)
                    }
                    guard record.artifact == artifact else { throw CodeAnalysisError.objectCorrupt(artifact.hex) }
                    try atomicWrite(data, to: indexRecordURL(artifact))
                    return record
                }
            } catch {
                if let kept = storedCodeIndex(of: artifact) { return kept }
                throw error
            }
            throw CodeAnalysisError.objectMissing(artifact.hex)
        }
        if partSource != nil || objectSource != nil {
            guard let kept = storedCodeIndex(of: artifact) else { throw CodeAnalysisError.objectMissing(artifact.hex) }
            return kept
        }
        guard self.artifact(artifact, isOf: module) else {
            throw CodeAnalysisError.analysisMismatch("no analysis or revision of \(module.hex) names \(artifact.hex)")
        }
        if let kept = storedCodeIndex(of: artifact), isCurrent(kept, module: module) { return kept }
        return try makeCodeIndex(of: artifact, module: module)
    }

    /// Whether `module` names `artifact`: an analysis of it, or a revision in
    /// its history. A reader names the module, and the store believes only
    /// itself: another module's bytes would give the tables other values.
    public func artifact(_ artifact: SHA256Digest, isOf module: SHA256Digest) -> Bool {
        for recipe in recipes(ofModule: module) {
            if (try? analysis(module: module, recipe: recipe))??.artifact.sha256 == artifact { return true }
        }
        if (try? reviewHistory(module: module))??.revisions.contains(where: { $0.artifact == artifact }) == true {
            return true
        }
        return conflicts().contains { $0.module.sha256 == module && $0.artifact.sha256 == artifact }
    }

    private func isCurrent(_ record: CodeIndexRecord, module: SHA256Digest) -> Bool {
        record.nodesText == CodeIndexRecord.currentNodesText && record.registry == registryState()
            && (record.module.map { $0 == module } ?? !hasModuleBytes(module))
            && record.objects.allSatisfy(hasObject)
    }

    /// Makes an artifact's index and keeps it: the nodes again, and the
    /// usages of each function whose C has none kept yet.
    ///
    /// Made under the index lock, which a collection takes too: the objects
    /// it puts are named by no record until the record is written, and a
    /// collection between the two would take them.
    @discardableResult
    public func makeCodeIndex(of digest: SHA256Digest, module: SHA256Digest) throws -> CodeIndexRecord {
        guard artifact(digest, isOf: module) else {
            throw CodeAnalysisError.analysisMismatch("no analysis or revision of \(module.hex) names \(digest.hex)")
        }
        return try withIndexLock { try makeCodeIndexLocked(of: digest, module: module) }
    }

    private func makeCodeIndexLocked(of digest: SHA256Digest, module: SHA256Digest) throws -> CodeIndexRecord {
        let registry = registryState()
        let artifact = throughRegistry(try JSONDecoder().decode(CodeArtifact.self, from: try object(digest)))
        let bytes = hasModuleBytes(module) ? try object(module) : nil
        let nodes = CodeNodes(artifact: artifact, moduleBytes: bytes)
        let names = CodeUsages.Names(artifact: artifact, nodes: nodes)
        let nodesObject = CodeIndexNodes(version: CodeIndexRecord.currentVersion, nodes: nodes,
                                         usages: CodeUsages.part(of: nodes, names: names))
        let nodesDigest = try putObject(try Self.indexEncoder.encode(nodesObject))
        var functions: [CodeIndexRecord.Function] = []
        functions.reserveCapacity(artifact.functions.count)
        for function in artifact.functions {
            functions.append(.init(entry: function.entry, usages: try functionUsages(function)))
        }
        let record = CodeIndexRecord(version: CodeIndexRecord.currentVersion, artifact: digest,
                                     module: bytes == nil ? nil : module, registry: registry,
                                     functions: functions, nodes: nodesDigest,
                                     nodesText: CodeIndexRecord.currentNodesText)
        try atomicWrite(try Self.indexEncoder.encode(record), to: indexRecordURL(digest))
        return record
    }

    /// The object of a function's usages: the one kept for the same C, or
    /// one made now.
    private func functionUsages(_ function: CodeArtifact.Function) throws -> SHA256Digest {
        let key = Self.usageKey(function)
        let url = functionUsagesURL(key)
        if let text = try? String(contentsOf: url, encoding: .utf8),
           let kept = SHA256Digest(hex: text.trimmingCharacters(in: .whitespacesAndNewlines)), hasObject(kept) {
            return kept
        }
        let digest = try putObject(try Self.indexEncoder.encode(CodeUsages.part(of: function)))
        try atomicWrite(Data(digest.hex.utf8), to: url)
        return digest
    }

    /// What a function's usages are made of: its entry, its C, and the
    /// spans and fields that mark the C.
    static func usageKey(_ function: CodeArtifact.Function) -> SHA256Digest {
        var text = "v\(CodeIndexRecord.currentVersion)\u{0}\(function.entry)\u{0}\(function.name)\u{0}\(function.c ?? "")\u{0}"
        for span in function.cSpans {
            text += "\(span.start),\(span.length),\(span.kind.map { "\($0)" } ?? "-"),"
                + "\(span.target?.description ?? "-");"
        }
        text += "\u{0}"
        for field in function.cFields { text += "\(field.start),\(field.length),\(field.type),\(field.offset);" }
        return SHA256Digest(data: Data(text.utf8))
    }

    // MARK: - Reading an index

    /// The nodes and their usages a record names; a mirror fetches the
    /// object when it lacks it.
    public func codeIndexNodes(_ record: CodeIndexRecord) throws -> CodeIndexNodes {
        let nodes: CodeIndexNodes = try readIndexObject(record.nodes)
        for version in [nodes.version, nodes.usages.version] where version != CodeIndexRecord.currentVersion {
            throw CodeAnalysisError.indexVersion(found: version, expected: CodeIndexRecord.currentVersion)
        }
        return nodes
    }

    /// The usages of these objects, each by its name; a mirror fetches what
    /// it lacks of them in one go.
    public func functionUsageParts(_ names: [SHA256Digest]) throws -> [SHA256Digest: CodeUsages.Part] {
        try fetchParts(Array(Set(names)).filter { !hasObject($0) })
        var parts: [SHA256Digest: CodeUsages.Part] = [:]
        for name in Set(names) {
            let part: CodeUsages.Part = try readIndexObject(name)
            guard part.version == CodeIndexRecord.currentVersion else {
                throw CodeAnalysisError.indexVersion(found: part.version, expected: CodeIndexRecord.currentVersion)
            }
            parts[name] = part
        }
        return parts
    }

    /// The whole index a record names, read at once: what an agent asks.
    public func codeIndexContents(_ record: CodeIndexRecord) throws -> (nodes: CodeNodes, usages: CodeUsages) {
        let nodes = try codeIndexNodes(record)
        let parts = try functionUsageParts(record.functions.map(\.usages))
        var usages = CodeUsages()
        usages.add(nodes: nodes.usages)
        for function in record.functions {
            if let part = parts[function.usages] { usages.add(part, function: function.entry) }
        }
        return (nodes.nodes, usages)
    }

    private func readIndexObject<T: Decodable>(_ name: SHA256Digest) throws -> T {
        if !hasObject(name) { try fetchParts([name]) }
        let data = try object(name)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            // `object` checked the hash: the bytes are the object's, and are
            // no JSON of this kind.
            throw CodeAnalysisError.objectUnreadable(name.hex, "\(T.self)", String(describing: error))
        }
    }

    // MARK: - Collection

    /// Holds the index lock for `body`: one making of an index, or the part
    /// of a collection that decides and deletes, at a time — in this process
    /// and in any other on the same store.
    func withIndexLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let path = root.appendingPathComponent(".index-lock").path
        let descriptor = open(path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else {
            throw CodeAnalysisError.io("cannot open \(path): \(String(cString: strerror(errno)))")
        }
        defer {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        guard flock(descriptor, LOCK_EX) == 0 else {
            throw CodeAnalysisError.io("cannot lock \(path): \(String(cString: strerror(errno)))")
        }
        return try body()
    }

    /// The objects the kept artifacts' indexes name, and the modules' bytes
    /// of the kept analyses.
    func indexObjects(artifacts: Set<SHA256Digest>, modules: Set<SHA256Digest>) -> Set<SHA256Digest> {
        var kept = modules
        for artifact in artifacts {
            if let record = storedCodeIndex(of: artifact) { kept.formUnion(record.objects) }
        }
        return kept
    }

    /// Lets go of the records of artifacts no longer kept, the names of
    /// usages whose objects are gone, and indexes of another version.
    func pruneIndexes(keeping artifacts: Set<SHA256Digest>, objects: Set<SHA256Digest>) {
        let all = root.appendingPathComponent("indexes", isDirectory: true)
        for folder in contents(of: all) where folder.lastPathComponent != indexesURL.lastPathComponent {
            try? FileManager.default.removeItem(at: folder)
        }
        for url in contents(of: indexesURL.appendingPathComponent("artifacts", isDirectory: true)) {
            let name = url.deletingPathExtension().lastPathComponent
            if SHA256Digest(hex: name).map(artifacts.contains) != true { try? removeFile(url) }
        }
        for url in contents(of: indexesURL.appendingPathComponent("functions", isDirectory: true)) {
            let text = (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.flatMap(SHA256Digest.init(hex:)).map(objects.contains) != true {
                try? removeFile(url)
            }
        }
    }
}
