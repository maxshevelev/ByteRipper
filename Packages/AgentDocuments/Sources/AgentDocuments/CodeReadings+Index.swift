import AgentKit
import CodeAnalysis
import Foundation

/// The code indexes an agent read lately, by their record: at most
/// `capacity`, the least lately asked going first. The same revision's index
/// is made again when the library registry changes or the module's bytes
/// arrive, and its record then differs: a question asks the store for the
/// record each time, and a kept index serves only the record it was read for.
struct CodeIndexCache {
    static let capacity = 4
    private var kept: [(record: CodeIndexRecord, query: CodeIndexQuery)] = []

    mutating func query(_ record: CodeIndexRecord) -> CodeIndexQuery? {
        guard let at = kept.firstIndex(where: { $0.record == record }) else { return nil }
        let entry = kept.remove(at: at)
        kept.append(entry)
        return entry.query
    }

    mutating func keep(_ query: CodeIndexQuery, for record: CodeIndexRecord) {
        kept.removeAll { $0.record.artifact == record.artifact }
        kept.append((record, query))
        if kept.count > Self.capacity { kept.removeFirst(kept.count - Self.capacity) }
    }
}

/// `code_query`'s questions of the code index (`ContentStore+CodeIndex`):
/// where a name is defined and used, and the module's nodes — its types,
/// tables, groups of variables and peripherals as C. The store that holds
/// the analysis made the index; nothing here reads a function's code.
extension CodeReadings {
    nonisolated static let indexLists: Set<String> = ["usages", "definition", "nodes"]

    /// The words for a usage's kind, as the Code tab's usages list groups them.
    nonisolated static func kindName(_ kind: CodeUsages.Kind) -> String {
        switch kind {
        case .definition: "defined"
        case .call: "called_by"
        case .write: "written_by"
        case .read: "read_by"
        case .use: "used_by"
        }
    }

    nonisolated static func nodeKindName(_ kind: CodeNodes.Kind) -> String {
        switch kind {
        case .type: "type"
        case .peripheral: "peripheral"
        case .variable: "variable"
        case .constant: "constant"
        }
    }

    nonisolated static func levelName(_ level: CodeNodes.Level) -> String {
        switch level {
        case .full: "full"
        case .partial: "partial"
        case .decompiled: "decompiled"
        case .library: "library"
        }
    }

    /// The analysis a call names, without its code.
    func indexManifest(_ arguments: AgentArguments) async throws -> (AnalysisManifest, [String: JSONValue]) {
        if let text = try arguments.optionalString("module") {
            if arguments.has("node") || arguments.has("document") {
                throw AgentToolError("Give `module`, or `document` and `node`, not both: they name the module two ways.")
            }
            guard let digest = SHA256Digest(hex: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw AgentToolError("`module` is a SHA-256 of the module's bytes: 64 hex digits.")
            }
            let recipe = try arguments.optionalString("recipe")
            let root = store()
            let manifest = await Task.detached(priority: .userInitiated) { () -> AnalysisManifest? in
                // This module's folder alone: a walk asks it once a module.
                let index = CodeAnalysisIndex.load(from: root, module: digest)
                return recipe.map { id in index.manifests(for: digest).first { $0.recipe.id == id } }
                    ?? index.newest(for: digest)
            }.value
            guard let manifest else {
                throw AgentToolError("The store has no analysis of module \(digest.hex)"
                    + (recipe.map { " with recipe \($0)" } ?? "") + ".")
            }
            return (manifest, [:])
        }
        if arguments.has("recipe") {
            throw AgentToolError("`recipe` picks an analysis of a `module`; a node or a Code panel reads the one it shows.")
        }
        // The manifest only: what `source` would add — the whole code — the
        // index does not read.
        let document = try documentNamed(arguments)
        if let code = codePanel(document) { return (code.manifest, [:]) }
        guard let node = try arguments.optionalString("node") else {
            throw AgentToolError(missingNode(document))
        }
        let opening = try await opening(node, in: document)
        return (opening.manifest, ["document": .string(document.id), "node": .string(node)])
    }

    /// The index of an analysis: its record asked of the store each time —
    /// a mirror asks its server — and what the record names read, or kept
    /// from the last question about the same record.
    private func indexQuery(_ manifest: AnalysisManifest) async throws -> CodeIndexQuery {
        let artifact = manifest.artifact.sha256
        let module = manifest.module.sha256
        let root = store()
        let recorded = await Task.detached(priority: .userInitiated) { () -> Result<CodeIndexRecord, Error> in
            Result { try ContentStore(root: root, create: false).codeIndex(of: artifact, module: module) }
        }.value
        let record: CodeIndexRecord
        switch recorded {
        case .success(let found): record = found
        case .failure(CodeAnalysisError.objectMissing):
            throw AgentToolError("The store has no code index of module \(module.hex): an analysis server older "
                + "than the index keeps none.")
        case .failure(let error):
            throw AgentToolError("The code index of module \(module.hex) could not be read: \(error)")
        }
        if let kept = indexes.query(record) { return kept }
        let read = await Task.detached(priority: .userInitiated) { () -> Result<CodeIndexQuery, Error> in
            Result {
                let store = try ContentStore(root: root, create: false)
                let contents = try store.codeIndexContents(record)
                // The names the index was made with: the functions as the
                // registry names them.
                let names = try store.artifactToShow(for: manifest)
                return CodeIndexQuery(nodes: contents.nodes, usages: contents.usages,
                                      names: CodeUsages.Names(artifact: names, nodes: contents.nodes))
            }
        }.value
        switch read {
        case .success(let query):
            indexes.keep(query, for: record)
            return query
        case .failure(let error):
            throw AgentToolError("The code index of module \(module.hex) could not be read: \(error)")
        }
    }

    func indexAnswer(_ arguments: AgentArguments, what: String) async throws -> AgentAnswer {
        for unused in ["function", "address", "level", "search", "pattern", "summary"] where arguments.has(unused) {
            throw AgentToolError("`\(unused)` is not a question of \"\(what)\": give `name`.")
        }
        let name = try arguments.optionalString("name")
        if what != "nodes", name == nil {
            throw AgentToolError("Argument `name` is required for \"\(what)\": a function, a global, a type, "
                + "a constant, `Type.field` or `Function:local`.")
        }
        let (manifest, place) = try await indexManifest(arguments)
        let query = try await indexQuery(manifest)
        let limit = try arguments.limit(default: 200, maximum: 500)
        var body = place
        body["what"] = .string(what)
        body["module"] = .string(manifest.module.name)
        body["sha256"] = .string(manifest.module.sha256.hex)
        body["recipe"] = .string(manifest.recipe.id)

        func placeItem(_ place: CodeUsages.Place) -> JSONValue {
            switch place {
            case .function(let entry):
                return ["function": ["entry": .string(entry.description), "name": .string(query.functionName(entry))]]
            case .node(let index):
                let node = query.nodes.nodes.indices.contains(index) ? query.nodes.nodes[index] : nil
                return ["node": ["kind": .string(node.map { Self.nodeKindName($0.kind) } ?? "unknown"),
                                 "name": .string(node?.name ?? "")]]
            }
        }
        func usageItem(_ usage: CodeUsages.Usage) -> JSONValue {
            var item = placeItem(usage.place).objectValue ?? [:]
            item["kind"] = .string(Self.kindName(usage.kind))
            item["line"] = .int(Int64(usage.line + 1))
            item["text"] = .string(usage.lineText.trimmingCharacters(in: .whitespaces))
            return .object(item)
        }
        func page(_ key: String, _ items: [JSONValue]) throws -> AgentAnswer {
            let page = try AgentPage(arguments, fingerprint: AgentPage.fingerprint(
                [manifest.artifact.sha256.hex, what, name]),
                changed: "The analysis changed since that page, or the question did; ask again without `after`.")
            body["total"] = .int(Int64(items.count))
            let slice = items.dropFirst(page.first).prefix(limit).map { (key: key, item: $0) }
            return .json(try page.answer(body, keys: [key], items: Array(slice), total: items.count,
                                         bound: arguments.answerBound))
        }

        if what == "nodes" {
            if let name {
                guard let index = query.node(named: name) else {
                    throw AgentToolError("No node \"\(name)\" in this analysis; without `name`, \"nodes\" lists them.")
                }
                let node = query.nodes.nodes[index]
                body["node"] = nodeItem(node)
                body["c"] = .string(node.c)
                return .json(.object(body))
            }
            return try page("nodes", query.nodes.nodes.map(nodeItem))
        }

        guard let name, let subject = query.subject(named: name) else {
            throw AgentToolError("Nothing in this analysis is named \"\(name ?? "")\": give a function, a global, a type, "
                + "a constant, `Type.field` or `Function:local` as the C writes it.")
        }
        body["name"] = .string(query.name(of: subject))
        let usages = query.usages.usages(of: subject)
        if what == "definition" {
            let defined = usages.filter { $0.kind == .definition }
            body["definitions"] = .array(defined.map(usageItem))
            if defined.isEmpty {
                body["note"] = .string("The module does not define it: it comes from outside, or is used only.")
            }
            return .json(.object(body))
        }
        var counts: [String: JSONValue] = [:]
        for kind in CodeUsages.Kind.allCases {
            counts[Self.kindName(kind)] = .int(Int64(usages.filter { $0.kind == kind }.count))
        }
        body["counts"] = .object(counts)
        return try page("usages", usages.map(usageItem))
    }

    private func nodeItem(_ node: CodeNodes.Node) -> JSONValue {
        var item: [String: JSONValue] = [
            "kind": .string(Self.nodeKindName(node.kind)),
            "name": .string(node.name),
            "level": .string(Self.levelName(node.level)),
            "gaps": .array(node.gaps.map { .string($0.rawValue) })
        ]
        if let address = node.address { item["address"] = .string(address.description) }
        if let grouping = node.grouping { item["grouping"] = .string(grouping.rawValue) }
        // Whose a type is (TOOL_CONTRACTS §16.1 L4): a library's, listed under
        // it — `written` when this module wrote it and its level counts for
        // this review; one the archive holds with no library named; or an own
        // type withdrawn as the library's type it is.
        if let library = node.library {
            item["library"] = .string(library)
            if node.level != .library { item["written"] = .bool(true) }
        }
        if node.unnamedLibrary == true { item["library_unnamed"] = .bool(true) }
        if let real = node.libraryType { item["library_type"] = .string(real) }
        return .object(item)
    }
}
