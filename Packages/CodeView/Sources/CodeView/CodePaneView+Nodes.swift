import AppKit
import CodeAnalysis
import Localization

// The module's other code in the Code tab — types, peripherals, variables,
// constants: choosing one, its C, and its New mark.
extension CodePaneView {
    /// What a node's record is kept under among the functions' records.
    static func nodeSeenKey(_ node: CodeNodes.Node) -> String {
        "node:" + nodeKey(node)
    }

    /// A node's C as a digest, for its record.
    static func nodeFingerprint(_ node: CodeNodes.Node) -> String {
        CodeArtifact.fingerprint(name: node.name, signature: nil, c: node.c)
    }

    /// Every node seen at `revision`.
    func nodeSeenRecords(revision: Int) -> [String: SeenRecord] {
        var records: [String: SeenRecord] = [:]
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
        let knewNodes = records.keys.contains { $0.hasPrefix("node:") }
        var marked: Set<String> = []
        for node in state.nodes.nodes {
            let key = Self.nodeSeenKey(node), fingerprint = Self.nodeFingerprint(node)
            if let record = records[key] {
                if record.fingerprint == fingerprint {
                    seen[key] = SeenRecord(revision: revision, fingerprint: fingerprint)
                } else {
                    marked.insert(Self.nodeKey(node))
                }
            } else if knewNodes {
                // Added since: unseen until the reader leaves it.
                marked.insert(Self.nodeKey(node))
            } else {
                seen[key] = SeenRecord(revision: revision, fingerprint: fingerprint)
            }
        }
        setUnopenedNodes(unopenedNodes.union(marked))
    }

    /// A revision came while the panel was open: the nodes whose C it
    /// changed, and those it added, are New. An earlier artifact with no
    /// node at all marks none.
    func markNodeChanges(from previous: CodeArtifact) {
        let before = CodeNodes(artifact: previous)
        guard !before.nodes.isEmpty else { return }
        var old: [String: String] = [:]
        for node in before.nodes { old[Self.nodeKey(node)] = node.c }
        let marked = state.nodes.nodes.filter { old[Self.nodeKey($0)] != $0.c }.map(Self.nodeKey)
        guard !marked.isEmpty else { return }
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
    }

    /// The node in front has been read: leaving it takes its mark, and the
    /// next launch is told so.
    func noteNodeSeen(_ index: Int) {
        guard state.nodes.nodes.indices.contains(index), let revision = manifest.reading?.rev else { return }
        let node = state.nodes.nodes[index]
        seen[Self.nodeSeenKey(node)] = SeenRecord(revision: revision, fingerprint: Self.nodeFingerprint(node))
        if seenLoaded { onSeenChanged?(seen) }
    }

    // help: panel.code.nodes
    /// Shows a node's C in place of the function's. The listing stays on
    /// the function: a node has no instructions of its own.
    func selectNode(_ index: Int) {
        guard state.nodes.nodes.indices.contains(index) else { return }
        if let previous = state.node, previous != index { leaveNode(previous) }
        state.selectNode(index)
        noteNodeSeen(index)
        updateC()
        updateNewMarkBanner()
    }

    /// Leaving a node: what it changed counts as read.
    func leaveNode(_ index: Int) {
        noteNodeSeen(index)
        let key = Self.nodeKey(state.nodes.nodes[index])
        if unopenedNodes.contains(key) { setUnopenedNodes(unopenedNodes.subtracting([key])) }
    }

    /// The selected node's C, coloured as the functions' C is.
    func nodeText(_ index: Int, font: NSFont, links: inout [CodeLink]) -> NSAttributedString {
        let node = state.nodes.nodes[index]
        var tokens = model.lexC(node.c)
        tokens += state.nodes.registerTokens(in: node.c, taken: tokens)
        tokens.sort { $0.start < $1.start }
        return CodeColors.attributed(node.c, tokens: tokens, font: font, links: &links,
                                     asTextLinks: true, spacedCommas: false)
    }
}
