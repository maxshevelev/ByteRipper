import AppKit
import CodeAnalysis
import Localization

// The module's other code in the Code tab — types, peripherals, variables,
// constants: choosing one, its C, and its New mark.

/// Why a node wears New: the revision added it, or changed its C; and the
/// revision it is New against, when that is known.
struct NodeNewMark: Equatable {
    var added: Bool
    var revision: Int?
}

extension CodePaneView {
    /// What a node's record is kept under among the functions' records.
    static func nodeSeenKey(_ node: CodeNodes.Node) -> String {
        "node:" + nodeKey(node)
    }

    /// A node's C as a digest, for its record.
    static func nodeFingerprint(_ node: CodeNodes.Node) -> String {
        CodeArtifact.fingerprint(name: node.name, signature: nil, c: node.declaration ?? node.c)
    }

    /// The layout the app writes a node's C in: raised when that changes, so
    /// a new build does not mark every node New for its own rewriting.
    static let nodeFormat = "nodes-2"
    static let nodeFormatKey = "node:format"

    /// Every node seen at `revision`.
    func nodeSeenRecords(revision: Int) -> [String: SeenRecord] {
        guard !state.nodes.nodes.isEmpty else { return [:] }
        var records: [String: SeenRecord] = [Self.nodeFormatKey: SeenRecord(revision: revision, fingerprint: Self.nodeFormat)]
        for node in state.nodes.nodes {
            records[Self.nodeSeenKey(node)] = SeenRecord(revision: revision, fingerprint: Self.nodeFingerprint(node))
        }
        return records
    }

    /// The last launch's records, for the nodes: a node whose C reads
    /// otherwise is New, and so is one the records never had while they
    /// hold others. Records with no node at all are from before the tab
    /// listed nodes: that revision marks none, and they start from here.
    func restoreNodesSeen(_ records: [String: SeenRecord], revision: Int) {
        // Records of another layout of the nodes' C are from before this
        // build wrote them as it does: they seed, and mark nothing.
        guard !state.nodes.nodes.isEmpty else { return }
        let knewNodes = records[Self.nodeFormatKey]?.fingerprint == Self.nodeFormat
        let lastSeen = records[Self.nodeFormatKey]?.revision
        seen[Self.nodeFormatKey] = SeenRecord(revision: revision, fingerprint: Self.nodeFormat)
        var marked: Set<String> = []
        for node in state.nodes.nodes {
            let key = Self.nodeSeenKey(node), fingerprint = Self.nodeFingerprint(node)
            if let record = records[key] {
                if record.fingerprint == fingerprint || !knewNodes {
                    seen[key] = SeenRecord(revision: revision, fingerprint: fingerprint)
                } else {
                    marked.insert(Self.nodeKey(node))
                    nodeNewMarks[Self.nodeKey(node)] = NodeNewMark(added: false, revision: record.revision)
                }
            } else if knewNodes, records.keys.contains(where: { $0.hasPrefix("node:") && $0 != Self.nodeFormatKey }) {
                // Added since: unseen until the reader leaves it.
                marked.insert(Self.nodeKey(node))
                nodeNewMarks[Self.nodeKey(node)] = NodeNewMark(added: true, revision: lastSeen)
            } else {
                seen[key] = SeenRecord(revision: revision, fingerprint: fingerprint)
            }
        }
        setUnopenedNodes(unopenedNodes.union(marked))
    }

    /// A revision came while the panel was open: the nodes whose C it
    /// changed, and those it added, are New — `before` is the index of the
    /// revision shown until then. One with no node at all marks none.
    func markNodeChanges(from before: CodeNodes) {
        guard !before.nodes.isEmpty else { return }
        var old: [String: String] = [:]
        for node in before.nodes { old[Self.nodeKey(node)] = node.c }
        let marked = state.nodes.nodes.filter { old[Self.nodeKey($0)] != $0.c }.map(Self.nodeKey)
        guard !marked.isEmpty else { return }
        let known = Set(before.nodes.map(Self.nodeKey))
        for key in marked {
            nodeNewMarks[key] = NodeNewMark(added: !known.contains(key), revision: nodesBeforeRevisionNumber)
        }
        setUnopenedNodes(unopenedNodes.union(marked))
    }

    func setUnopenedNodes(_ marks: Set<String>) {
        guard marks != unopenedNodes else { return }
        unopenedNodes = marks
        syncingSelection = true
        functionTable.reloadData()
        syncingSelection = false
        drawSelection()
        marksChanged()
        // A mark that comes or goes under the node on screen puts its plate
        // up or takes it down.
        updateNewMarkBanner()
    }

    /// The node in front has been read: leaving it takes its mark, and the
    /// next launch is told so.
    func noteNodeSeen(_ index: Int) {
        guard state.nodes.nodes.indices.contains(index), let revision = manifest.reading?.rev else { return }
        let node = state.nodes.nodes[index]
        let record = SeenRecord(revision: revision, fingerprint: Self.nodeFingerprint(node))
        guard seen[Self.nodeSeenKey(node)] != record else { return }
        seen[Self.nodeSeenKey(node)] = record
        if seenLoaded { onSeenChanged?(seen) }
    }

    /// The module's bytes a node stands for: a table's, or each variable's of
    /// a group, as wide as its type says — one byte where it does not. A
    /// type, an enumeration or a peripheral has none in the module.
    func byteRanges(ofNode node: CodeNodes.Node) -> [(range: Range<UInt64>, name: String)] {
        guard node.kind == .constant || node.kind == .variable else { return [] }
        let symbols = Dictionary(artifact.symbols.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
        var addresses: [CodeAddress] = []
        if node.kind == .constant {
            // A table is one datum; an enumeration has no address.
            guard let address = node.address else { return [] }
            addresses = [address]
        } else {
            // Each variable of the group is declared with `/* at 0x… */`.
            var rest = node.c[...]
            while let at = rest.range(of: "/* at 0x") {
                let digits = rest[at.upperBound...].prefix { $0.isHexDigit }
                if let value = UInt64(digits, radix: 16) { addresses.append(CodeAddress(value)) }
                rest = rest[at.upperBound...]
            }
        }
        return addresses.compactMap { address in
            guard let symbol = symbols[address] else { return nil }
            let count = symbol.type.flatMap { CodeNodes.byteCount(ofType: $0, in: artifact) } ?? 1
            guard let range = model.moduleRange(of: address, count: count) else { return nil }
            return (range, symbol.name)
        }
    }

    // help: panel.code.nodes
    /// Shows a node's C in place of the function's. The listing stays on
    /// the function: a node has no instructions of its own.
    func selectNode(_ index: Int) {
        guard state.nodes.nodes.indices.contains(index) else { return }
        chosenHeading = nil
        let previous = state.node
        // A node reached from outside the list — a link, the search, Back —
        // may open its group: the rows change under the selection.
        if state.selectNode(index) { drawNavigator() }
        // The list is redrawn with the new node chosen, and the function's
        // comparison makes way for the node's C.
        if let previous, previous != index { leaveNode(previous) }
        noteNodeSeen(index)
        syncModeToSelection()
        let ranges = byteRanges(ofNode: state.nodes.nodes[index])
        if ranges.isEmpty { onClearFocus?() } else { onFocusRanges?(ranges) }
        refreshDiffVisibility()
        updateC()
        updateReferences()
        updateNewMarkBanner()
    }

    /// Leaving a node: what it changed counts as read.
    func leaveNode(_ index: Int) {
        noteNodeSeen(index)
        let key = Self.nodeKey(state.nodes.nodes[index])
        if unopenedNodes.contains(key) { setUnopenedNodes(unopenedNodes.subtracting([key])) }
    }

    /// The selected node's C, coloured as the functions' C is.
    func nodeText(_ index: Int, font: NSFont, links: inout [CodeLink]) -> (text: NSAttributedString, tokens: [CodeToken]) {
        let node = state.nodes.nodes[index]
        var tokens = model.lexC(node.c)
        tokens += state.nodes.registerTokens(in: node.c, taken: tokens)
        // The module's own names the lexer does not know — its types, named
        // globals and constants — so a click on one in a node explains it,
        // as in a function's C.
        let names = codeNames()
        let text = node.c as NSString
        let taken = Set(tokens.map(\.start))
        let comments = CodeUsages.commentRanges(in: text)
        for range in CodeUsages.identifierRanges(in: node.c) where !taken.contains(range.location)
            && !comments.contains(where: { NSLocationInRange(range.location, $0) }) {
            let name = text.substring(with: range)
            if names.types.contains(name) {
                tokens.append(CodeToken(start: range.location, length: range.length, kind: .type))
            } else if let address = names.globals[name] {
                tokens.append(CodeToken(start: range.location, length: range.length, kind: .global,
                                        link: model.link(to: address)))
            } else if names.constants.contains(name) {
                tokens.append(CodeToken(start: range.location, length: range.length, kind: .constant))
            }
        }
        tokens.sort { $0.start < $1.start }
        // The record's annotations head its C, as a function's do.
        let header = noteHeader(notesByRecord[node.key] ?? [])
        cShift = header.text.utf16.count
        tokens = header.tokens + tokens.map {
            CodeToken(start: $0.start + cShift, length: $0.length, kind: $0.kind, link: $0.link)
        }
        return (CodeColors.attributed(header.text + node.c, tokens: tokens, font: font, links: &links,
                                      asTextLinks: true, spacedCommas: false), tokens)
    }
}
