import AgentKit
import Foundation
import HexText
import ToolModuleCore
import UEFIImage

/// What the UEFI Structure answers an agent from the bytes alone, with its
/// panel open or not (`Design/AGENT_PLAN.md`, stage 3): the tree, one node in
/// full, a search, and what holds an address.
///
/// Every answer is read off the pane's one shared tree (`UEFITreeProviding`)
/// — the tree the panel draws — so a question asked with the panel closed
/// opens the same branches the panel will find open, and costs it nothing. A
/// node is named by its place in the tree, `"0.2.5"`, which is exact for these
/// bytes; a node in another dump is found by what it is (`uefi_find`), since
/// two images do not number their volumes alike.
@MainActor
public enum UEFIAgentQueries {
    nonisolated public static var all: [ToolAgentQuery] { all(catalogue: { .empty }) }

    /// The same, with `uefi_node` naming a file by the GUID catalogue as the
    /// panel does — `catalogue` is the UI target's, which holds the download.
    nonisolated public static func all(catalogue: @escaping @Sendable () async -> GuidsCatalogue) -> [ToolAgentQuery] {
        [tree, node(catalogue: catalogue), find, at]
    }

    // MARK: - uefi_tree

    nonisolated static let tree = ToolAgentQuery(
        name: "uefi_tree",
        title: "UEFI tree",
        description: """
            The structure of a firmware image as the UEFI Structure panel shows it: regions, volumes, \
            files, sections, NVRAM stores and the rest. Without `node`, the top of the tree and a one-line \
            summary of the image; with it, that node and its children. `depth` (1–3) goes further down. \
            Each node: `id` (pass it back as `node` — never show it to the person), `label` (what to call \
            it to the person: its name, with its addresses where the name is only a kind such as Unused), \
            on a file on disk `link` (the label as a Markdown link that opens the node in ByteRipper — \
            write it where you name the node), type, subtype, name, GUID, its bytes (`start`, `end`, \
            or `in_compressed: true` when it lives inside a decompressed section and has no file address), \
            `compressed` — a compressed section's own algorithm, or for a node it decompresses to the \
            algorithm it came out of — and `compressed_in`, the innermost section it was decompressed out \
            of, on every node with `in_compressed`; `encoded` ("XOR 77") for a LENV block or entry stored \
            encoded in the file; `counterpart` and `decoded_in` for a node also open in a part (see \
            `uefi_at`: {document, node, as}), \
            and `children` — a count, or "unread" for a container not opened yet (asking for it opens it). \
            With `depth` above 1 a child carries the levels under it as `below`. Pages: `limit` is the most \
            children of `node` on one page, a ceiling — a page also stops before the answer passes the size \
            bound and then says `truncated: "size"`; pass `next` back as `after` until it is null. A child \
            whose levels below are too large alone comes without them, marked `truncated: "item"`; ask for \
            it as `node`. Ids belong to the document they were listed on: a part opened with `open_part` has \
            a tree of its own, with ids that start over (the parent's 0.3.4.1.2.5 is 0.0.5 in the \
            decoded block), so give the `document` the id came from. Asked of the parent while the focus is \
            on its part, or the other way round, the answer carries a `focus_note`; a refusal over an id of \
            the other one names the document that has it.
            """,
        properties: [
            "node": AgentSchema.string("A node id such as \"0.2.5\" from an earlier answer. Default: the top."),
            "depth": AgentSchema.integer("How many levels below the node. Default 1, at most 3."),
            "limit": AgentSchema.limit(default: 100, maximum: 400),
            "after": AgentSchema.after
        ]
    ) { host, arguments in
        let tree = try await readyTree(host)
        let id = try nodeID(arguments.optionalString("node"))
        let depth = Int(max(1, min(3, try arguments.has("depth") ? arguments.integer("depth") : 1)))
        let limit = try arguments.limit(default: 100, maximum: 400)
        let paging = try AgentPage(arguments, fingerprint: AgentPage.fingerprint([host.contentVersion, id.description, depth]))

        @MainActor func listed(_ node: UEFINode, level: Int) async -> JSONValue {
            var entry = summary(of: node, in: tree)
            if level < depth, !node.children.isEmpty || node.isExpandable {
                var below: [JSONValue] = []
                for child in await expanded(node.id, in: tree) {
                    below.append(await listed(child, level: level + 1))
                }
                entry = merged(entry, ["below": .array(below)])
            }
            return entry
        }

        var answer: [String: JSONValue] = [:]
        if id == .root {
            answer["image"] = .string(UEFITreeDisplay.summary(of: tree.image(), in: .english))
        } else {
            // The id is of an earlier answer; the containers above it may be
            // closed since: a server started anew opens each at its first use.
            _ = await reachable(id, in: tree)
            guard let node = tree.node(id) else { throw unknownNode(id) }
            answer["node"] = summary(of: node, in: tree)
        }
        let children = await expanded(id, in: tree)
        var items: [JSONValue] = []
        for child in children.dropFirst(paging.first).prefix(limit) {
            items.append(await listed(child, level: 1))
        }
        answer["total"] = .count(children.count)
        return .json(try paging.answer(answer, key: "children", items: items, total: children.count,
                                       bound: arguments.answerBound) { item in
            guard case .object(var members) = item, members["below"] != nil else { return nil }
            members["below"] = nil
            members["truncated"] = "item"
            return .object(members)
        })
    }

    // MARK: - uefi_node

    nonisolated static func node(catalogue: @escaping @Sendable () async -> GuidsCatalogue) -> ToolAgentQuery {
      ToolAgentQuery(
        name: "uefi_node",
        title: "UEFI node",
        description: """
            Everything the UEFI Structure panel's detail says about one node: its fields (header values, \
            sizes, attributes, checksums — a wrong checksum is marked `problem`), its tables, the path of \
            names down to it, and the parser's diagnostics inside its bytes. NVRAM variables come with their \
            value decoded. A module with a dependency expression adds `dependencies`: the expression in \
            words, the GUIDs it pushes, every opcode with its offset, and what does not parse.
            """,
        properties: ["node": AgentSchema.string("The node's id, e.g. \"0.2.5\".")],
        required: ["node"]
    ) { host, arguments in
        let tree = try await readyTree(host)
        let id = try nodeID(arguments.string("node"))
        guard id != .root else { throw AgentToolError("The top of the tree is not a node; call `uefi_tree`.") }
        _ = await reachable(id, in: tree)
        guard let node = tree.node(id) else { throw unknownNode(id) }
        let image = tree.image()
        let readers = tree.spaceReaders
        let repairs = UEFIChecksumCheck.repairs(in: image, only: [id], readers: readers)[id] ?? []
        // A file's sections are its children; make sure they are read before
        // the detail looks for a dependency section among them.
        if node.kind == .file {
            _ = await expanded(id, in: tree)
        }
        let subject = tree.node(id) ?? node
        // What the panel's detail is built with: the catalogue's name for a
        // file or a dependency's GUIDs, and for Lenovo's DMI store the drivers
        // that read it.
        let needsCatalogue = subject.kind == .file || dependencySection(of: subject) != nil
        let names = needsCatalogue ? await catalogue() : .empty
        let lenovo = await lenovoDMIReaders(for: subject, in: tree)
        let detail = UEFIDetail.build(
            for: subject, image: image,
            reader: readers.reader(for: subject.space) ?? ImageReader([UInt8]()),
            repairs: repairs,
            catalogue: names,
            lenovoDMIReaders: lenovo, in: .english)

        var answer: [String: JSONValue] = [
            "node": summary(of: subject, in: tree),
            "path": .array(path(to: id, in: tree).map { .string($0) })
        ].merging(detailMembers(detail)) { first, _ in first }
        if let dependencies = dependencyAnswer(for: subject, in: tree, catalogue: names) {
            answer["dependencies"] = dependencies
        }
        if let range = node.fileRange {
            let inside = image.diagnostics.filter { range.contains($0.offset) && $0.inside == nil }
            if !inside.isEmpty {
                answer["diagnostics"] = .array(inside.prefix(20).map { .string($0.message) })
            }
        }
        return .json(.object(answer))
      }
    }

    /// The drivers that read Lenovo's DMI store, for a node of the store —
    /// searched for the first time it is asked, as the panel does, and
    /// waited for a while; without them the detail says less, not wrong.
    static func lenovoDMIReaders(for node: UEFINode, in tree: LazyUEFITree) async -> LenovoDMIFirmwareReaders? {
        guard UEFILenovoDMIDetail.reads(node.kind) else { return nil }
        if tree.lenovoDMIReadersSearched { return tree.lenovoDMIReaders }
        final class Wait { var done = false; var token: LazyUEFITree.ObserverToken? }
        let wait = Wait()
        return await withCheckedContinuation { continuation in
            let finish: @MainActor () -> Void = {
                guard !wait.done else { return }
                wait.done = true
                if let token = wait.token { tree.removeObserver(token) }
                continuation.resume(returning: tree.lenovoDMIReaders)
            }
            wait.token = tree.addObserver { change in
                if case .lenovoDMIReadersRead = change { finish() }
            }
            tree.resolveLenovoDMIReaders()
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(20))
                finish()
            }
        }
    }

    /// What the panel's detail says, as an answer's members: its `title`,
    /// its `fields` — a wrong one marked `problem` — and its `tables`, where
    /// it has any.
    static func detailMembers(_ detail: UEFINodeDetail) -> [String: JSONValue] {
        var members: [String: JSONValue] = [
            "title": .string(detail.title),
            "fields": .array(detail.fields.map { field in
                var entry: [String: JSONValue] = ["label": .string(field.label), "value": .string(field.value)]
                if field.isProblem { entry["problem"] = true }
                return .object(entry)
            })
        ]
        if !detail.tables.isEmpty {
            members["tables"] = .array(detail.tables.map { table in
                ["title": .string(table.title),
                 "columns": .array(table.columns.map { .string($0) }),
                 "rows": .array(table.rows.map { row in .array(row.map { .string($0.text) }) })]
            })
        }
        return members
    }

    // MARK: - Dependency expressions

    /// The section that carries a dependency expression: the node itself when
    /// it is one, otherwise the dependency section among a file's children.
    public nonisolated static func dependencySection(of node: UEFINode) -> UEFINode? {
        if node.kind == .section, let type = node.subtype,
           DependencyExpression.Kind(sectionType: type) != nil {
            return node
        }
        guard node.kind == .file else { return nil }
        return node.children.first { child in
            child.kind == .section
                && child.subtype.flatMap { DependencyExpression.Kind(sectionType: $0) } != nil
        }
    }

    /// A module's dependency expression, as an agent reads it: the kind, the
    /// text, the GUIDs it pushes, every opcode with its offset, and what does
    /// not parse. Nil when the node has no dependency expression.
    public static func dependencyAnswer(
        for node: UEFINode, in tree: LazyUEFITree, catalogue: GuidsCatalogue
    ) -> JSONValue? {
        guard let section = dependencySection(of: node),
              let type = section.subtype,
              let kind = DependencyExpression.Kind(sectionType: type),
              let reader = tree.spaceReaders.reader(for: section.space),
              let bytes = reader.bytes(section.body)
        else { return nil }
        let expression = DependencyExpression(
            kind: kind, bytes: bytes, offset: section.body.lowerBound)
        let name: (EFIGUID) -> String? = { catalogue.name(of: $0) }
        let tokens: [JSONValue] = expression.tokens.map { token in
            var entry: [String: JSONValue] = [
                "offset": .string(token.offset.hexNumber),
                "operation": .string(token.operation.name)
            ]
            if let guid = token.operation.guid {
                entry["guid"] = .string(guid.description)
                if let name = catalogue.name(of: guid) { entry["name"] = .string(name) }
            }
            return .object(entry)
        }
        return .object([
            "kind": .string(kind.title),
            "section": summary(of: section, in: tree),
            "expression": expression.text(name: name).map { .string($0) } ?? .null,
            "always": .bool(expression.isAlways),
            "never": .bool(expression.isNever),
            "malformed": .bool(expression.isMalformed),
            "guids": .array(expression.pushedGUIDs.map { .string($0.description) }),
            "tokens": .array(tokens),
            "problems": .array(expression.problems.map { .string($0.text(in: .english)) })
        ])
    }

    /// Whether `node`'s dependency expression asks for `guid`. False for a
    /// node without one.
    nonisolated static func dependencyPushes(
        _ guid: EFIGUID, in node: UEFINode, in tree: LazyUEFITree
    ) -> Bool {
        guard let section = dependencySection(of: node),
              let type = section.subtype,
              let kind = DependencyExpression.Kind(sectionType: type),
              let reader = tree.spaceReaders.reader(for: section.space),
              let bytes = reader.bytes(section.body)
        else { return false }
        return DependencyExpression(kind: kind, bytes: bytes).pushedGUIDs.contains(guid)
    }

    // MARK: - uefi_find

    nonisolated static let find = ToolAgentQuery(
        name: "uefi_find",
        title: "Find UEFI nodes",
        description: """
            Finds nodes anywhere in the image — opening every volume and decompressing every section it \
            can, which takes a few seconds on a large image the first time. Give any of: `name` (part of the \
            name, any case; the whole name with `exact`), `guid` (exact), `type` (the Type column, e.g. \
            "File", "Section", "Volume", "VSS entry", "NVAR entry"), `depends_on` (a PPI or protocol GUID — \
            the files whose dependency expression pushes it, and only files). All given must match. Each \
            match has its id and the path of names to it; `total` counts them all. Pages: `limit` is a ceiling — a page \
            also stops before the answer passes the size bound and then says `truncated: "size"`; pass \
            `next` back as `after` until it is null.
            """,
        properties: [
            "name": AgentSchema.string("Part of the node's name, any case."),
            "exact": AgentSchema.boolean("Match the whole name rather than a part of it. Default false."),
            "guid": AgentSchema.string("A GUID, e.g. \"8C8CE578-8A3D-4F1C-9935-896185C32DD3\"."),
            "type": AgentSchema.string("The node type as the Type column shows it."),
            "depends_on": AgentSchema.string("A PPI or protocol GUID a module's dependency expression pushes."),
            "limit": AgentSchema.limit(default: 50, maximum: 200),
            "after": AgentSchema.after
        ]
    ) { host, arguments in
        let name = try arguments.optionalString("name")?.lowercased()
        let guid = try arguments.optionalString("guid").map { text -> String in
            // Parsed, so a GUID written another way is refused rather than
            // matching nothing and reading as "not in this image".
            guard let parsed = EFIGUID(text.trimmingCharacters(in: .whitespaces)) else {
                throw AgentToolError("`guid` is not a GUID: \"\(text)\". Write it as 8C8CE578-8A3D-4F1C-9935-896185C32DD3.")
            }
            return parsed.description.uppercased()
        }
        let type = try arguments.optionalString("type")?.lowercased()
        let exact = try arguments.bool("exact", default: false)
        let dependsOn: EFIGUID?
        if let text = try arguments.optionalString("depends_on") {
            guard let parsed = EFIGUID(text) else {
                throw AgentToolError("`depends_on`: \(text) is not a GUID.")
            }
            dependsOn = parsed
        } else {
            dependsOn = nil
        }
        guard name != nil || guid != nil || type != nil || dependsOn != nil else {
            throw AgentToolError("Give at least one of `name`, `guid`, `type` or `depends_on`.")
        }
        let limit = try arguments.limit(default: 50, maximum: 200)
        let paging = try AgentPage(arguments, fingerprint: AgentPage.fingerprint([
            host.contentVersion, name, guid, type, dependsOn?.description, exact
        ]))
        let tree = try await readyTree(host)
        await openEverything(in: tree)

        var matches: [JSONValue] = []
        var total = 0
        for node in tree.image().allNodes {
            if let name {
                let own = UEFITreeDisplay.ownName(of: node) ?? ""
                let names = [node.name.lowercased(), own.lowercased()]
                guard exact ? names.contains(name) : names.contains(where: { $0.contains(name) }) else { continue }
            }
            if let guid, node.guid?.description.uppercased() != guid { continue }
            if let type, UEFITreeDisplay.typeText(for: node).lowercased() != type { continue }
            if let dependsOn {
                guard node.kind == .file, dependencyPushes(dependsOn, in: node, in: tree) else { continue }
            }
            total += 1
            if total > paging.first, matches.count < limit {
                matches.append(merged(summary(of: node, in: tree),
                                      ["path": .array(path(to: node.id, in: tree).map { .string($0) })]))
            }
        }
        return .json(try paging.answer(["total": .count(total)], key: "matches", items: matches, total: total,
                                       bound: arguments.answerBound))
    }

    // MARK: - uefi_at

    nonisolated static let at = ToolAgentQuery(
        name: "uefi_at",
        title: "UEFI nodes at an address",
        description: """
            The chain of nodes that hold a byte of the file, outermost first — region, volume, file, \
            section — opening the containers on the way. The last one is the innermost. Each node as \
            `uefi_tree` gives it, with `encoded` ("XOR 77") for a LENV block or entry stored encoded and \
            `compressed` / `compressed_in` for one inside a compressed section. A node whose \
            bytes are also those of an open part, or of the parent of the part asked about, names its \
            node there as `counterpart` ({document, node, as: "decoded" | "encoded" | "same"}), and \
            `decoded_in` when that part is its LENV block opened decoded — read and show it there. Asked \
            of the parent while the focus is on its part, or the other way round, the answer carries a \
            `focus_note`.
            """,
        properties: ["offset": AgentSchema.offset("A file address, e.g. \"0x7F3000\".")],
        required: ["offset"]
    ) { host, arguments in
        let offset = try arguments.offset("offset")
        guard offset < host.contentSize else {
            throw AgentToolError("Offset \(offset.hexNumber) is past the end of the file, which is \(host.contentSize.hexNumber) bytes long.")
        }
        let tree = try await readyTree(host)
        let chain = await withCheckedContinuation { continuation in
            tree.materialize(containing: offset) { continuation.resume(returning: $0) }
        }
        return .json(["offset": .string(offset.hexNumber), "chain": .array(chain.map { summary(of: $0, in: tree) })])
    }

    // MARK: - The tree

    /// The pane's shared tree, once its top level is there.
    public static func readyTree(_ host: any ToolReadHost) async throws -> LazyUEFITree {
        guard let tree = (host as? any UEFITreeProviding)?.uefiTree() else {
            throw AgentToolError("This document has no UEFI structure to read.")
        }
        await withCheckedContinuation { continuation in
            tree.whenReady { continuation.resume() }
        }
        return tree
    }

    /// The children of `id`, reading them first if nobody has yet.
    public static func expanded(_ id: NodeID, in tree: LazyUEFITree) async -> [UEFINode] {
        if id == .root { return tree.rootNodes }
        return await withCheckedContinuation { continuation in
            tree.expand(id) { continuation.resume(returning: $0) }
        }
    }

    /// Opens every container on the way down to `id`, so a node an agent was
    /// told about in an earlier session — before the branch was read in this
    /// one — can still be found by its id.
    public static func reachable(_ id: NodeID, in tree: LazyUEFITree) async -> Bool {
        var path: [Int] = []
        for index in id.path.dropLast() {
            path.append(index)
            _ = await expanded(NodeID(path), in: tree)
        }
        return tree.node(id) != nil
    }

    /// Opens every closed container in the image, breadth first.
    public static func openEverything(in tree: LazyUEFITree) async {
        var queue = tree.rootNodes
        while !queue.isEmpty {
            let node = queue.removeFirst()
            let children = node.isExpandable ? await expanded(node.id, in: tree) : node.children
            queue.append(contentsOf: children)
        }
    }

    // MARK: - Shapes

    public static func summary(of node: UEFINode, in tree: LazyUEFITree) -> JSONValue {
        var entry: [String: JSONValue] = [
            "id": .string(node.id.description),
            "type": .string(UEFITreeDisplay.typeText(for: node)),
            "name": .string(UEFITreeDisplay.ownName(of: node) ?? node.name),
            "label": .string(label(of: node, in: tree))
        ]
        let subtype = UEFITreeDisplay.subtypeText(for: node, in: .english)
        if !subtype.isEmpty { entry["subtype"] = .string(subtype) }
        if let guid = node.guid { entry["guid"] = .string(guid.description) }
        if let range = node.fileRange {
            entry["start"] = .string(range.lowerBound.hexNumber)
            entry["end"] = .string(range.upperBound.hexNumber)
        } else {
            entry["in_compressed"] = true
            entry["size"] = .string((node.range.upperBound - node.range.lowerBound).hexNumber)
        }
        if node.isExpandable, node.children.isEmpty {
            entry["children"] = "unread"
        } else if !node.children.isEmpty {
            entry["children"] = .count(node.children.count)
        }
        if node.isErased { entry["erased"] = true }
        if let key = UEFILenovoDMIDetail.storedXORKey(of: node, in: tree) {
            entry["encoded"] = .string(String(format: "XOR %02X", key))
        }
        let outer = enclosingCompression(of: node, in: tree)
        if let algorithm = node.compression?.algorithm ?? outer?.algorithm {
            entry["compressed"] = .string(algorithm)
        }
        if let outer { entry["compressed_in"] = .string(outer.section.description) }
        return .object(entry)
    }

    /// The innermost compressed section `node` was decompressed out of — the
    /// node to open with `part: "decompressed"` — and its algorithm; nil for
    /// a node whose bytes are the file's. A compressed section inside another
    /// has one too: its own `compressed` says how its body is held, this says
    /// what it is in.
    static func enclosingCompression(of node: UEFINode, in tree: LazyUEFITree) -> (algorithm: String, section: NodeID)? {
        guard node.space != .file else { return nil }
        var path = node.id.path
        while !path.isEmpty {
            path.removeLast()
            if let above = tree.node(NodeID(path)), let compression = above.compression {
                return (compression.algorithm, above.id)
            }
        }
        return nil
    }

    /// What to call a node to the person: its name as the panel's Name column
    /// shows it — and, where that name says only what kind of thing it is
    /// (Padding, Unused, Raw…), where it is: its addresses, or for one inside
    /// a compressed section the named node it is in. Never the id, which
    /// means nothing on screen.
    public static func label(of node: UEFINode, in tree: LazyUEFITree?) -> String {
        let name = UEFITreeDisplay.ownName(of: node) ?? node.name
        guard isPlaceholder(name, of: node) else { return name }
        if let range = node.fileRange {
            return "\(name), \(range.hexExtent)"
        }
        // In a buffer: the nearest node above with a name of its own.
        if let tree {
            var path = node.id.path
            while path.count > 1 {
                path.removeLast()
                guard let above = tree.node(NodeID(path)) else { break }
                let aboveName = UEFITreeDisplay.ownName(of: above) ?? above.name
                if !isPlaceholder(aboveName, of: above) { return "\(name) in \(aboveName)" }
            }
        }
        return name
    }

    /// Names that say what a node is rather than which one.
    nonisolated public static let placeholderNames: Set<String> = [
        "unused", "unknown", "padding", "empty padding", "free space", "non-uefi data", "raw"
    ]

    public static func isPlaceholder(_ name: String, of node: UEFINode) -> Bool {
        let lowered = name.lowercased()
        return placeholderNames.contains(lowered)
            || lowered == UEFITreeDisplay.typeText(for: node).lowercased()
            || lowered == UEFITreeDisplay.subtypeText(for: node, in: .english).lowercased()
    }

    /// The names from the top of the tree down to `id`.
    public static func path(to id: NodeID, in tree: LazyUEFITree) -> [String] {
        (1...max(1, id.path.count)).compactMap { length in
            tree.node(NodeID(Array(id.path.prefix(length)))).map { UEFITreeDisplay.ownName(of: $0) ?? $0.name }
        }
    }

    public static func nodeID(_ text: String?) throws -> NodeID {
        guard let text, text != "root" else { return .root }
        // Digits between single dots and nothing else: "0..2.5", "0.2.5." or
        // "0.+2" read as another node, and a fix written there was answered ok.
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        let parts = pieces.map { piece in piece.allSatisfy(\.isASCII) && piece.allSatisfy(\.isNumber) ? Int(piece) : nil }
        guard !text.isEmpty, parts.allSatisfy({ ($0 ?? -1) >= 0 }) else {
            throw AgentToolError("`\(text)` is not a node id. Ids look like \"0.2.5\" and come from `uefi_tree`, `uefi_find` or `uefi_at`.")
        }
        return NodeID(parts.compactMap { $0 })
    }

    public static func unknownNode(_ id: NodeID) -> AgentToolError {
        AgentToolError("No node \(id.description) in this image. Ids come from `uefi_tree`, `uefi_find` or `uefi_at` on the same document: "
            + "a part opened with `open_part` has its own tree and its own ids, and a call that leaves out `document` goes to the focused one — "
            + "the part, after `open_part` — so give the `document` the id was listed on.")
    }

    static func merged(_ value: JSONValue, _ more: [String: JSONValue]) -> JSONValue {
        guard case .object(var members) = value else { return value }
        members.merge(more) { _, new in new }
        return .object(members)
    }
}
