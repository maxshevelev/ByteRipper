import Foundation
import HelpBook
import ToolModuleCore

/// One label/value row of a node's detail list — the panel's lower pane, the
/// same shape as `UEFIDetailField` in the UEFI tool-module.
public struct MEAField: Sendable, Equatable, Hashable {
    public var label: String
    public var value: String
    /// What the value says, when it is a verdict: the panel draws it bold and in
    /// the colour the tone names (`ToolValueTone`). `.standard` is ordinary
    /// text, which is what most fields are.
    public var tone: ToolValueTone
    /// What a verdict was read from, shown in brackets after it — empty for a
    /// field with nothing to add. Kept apart from `value` so the panel draws
    /// it in the ordinary font and colour: the tone is the verdict's, and the
    /// evidence beside it must not borrow it (the Summary row's `.verdict`).
    public var evidence: String

    public init(_ label: String, _ value: String, tone: ToolValueTone = .standard,
                evidence: String = "") {
        self.label = label
        self.value = value
        self.tone = tone
        self.evidence = evidence
    }

    /// The field as one line, brackets and all — what an agent and a copy read.
    public var text: String { evidence.isEmpty ? value : "\(value) (\(evidence))" }
}

/// A row of the ME panel's curated tree (`Design`-less by design: this is the
/// pure target's word for what a real ME dump's structures are, built from the
/// `FirmwareAnalysis` the engine returned).
///
/// The tree is *curated* rather than a raw reflection of the model: each
/// present top-level structure of the analysis becomes a group with a readable
/// name and, where the model carries a byte offset and size, rows that stand
/// for real bytes in the file — the thing the panel reveals and zones. A new
/// top-level field of `FirmwareAnalysis` is surfaced here by adding one node
/// builder, which is the accepted cost of a hand-named tree over a model that
/// grows additively.
///
/// A node is a value, built once per parse and carrying everything the panel
/// can say about it: its title and hex subtitle, its detail rows, and — when it
/// stands for bytes — its absolute file `range`. `children` are the rows under
/// a group. `path` is the node's position in the tree (`[root][child]…`), the
/// identity a parked session keeps and the focus the dump's zone answers to.
public struct MEANode: Sendable, Equatable, Hashable, Identifiable {
    /// Position in the presented tree: an index per level, `[0]` is the first
    /// root. Stable across re-parses of the same file — what a parked selection
    /// and a zone id are made from.
    public var path: [Int]
    /// What the row is called. Empty only for a node that has nothing to name.
    public var title: String
    /// A short second line of the same row — usually the hex `offset · size`
    /// the row stands for. Empty when there is none.
    public var subtitle: String
    /// The byte range the row stands for in the open file, or nil when the model
    /// gives no reliable range (a manifest has an offset but no length). Only
    /// non-nil ranges are revealed and zoned.
    public var range: Range<UInt64>?
    /// Where a row whose bytes are scattered is stored — an MFS or EFS file,
    /// its stretches in the file's own order (`MFSFile.extents`). Nil for
    /// every other row, and for a file from an analysis made before the model
    /// kept them. Zoned as one zone of several stretches (`MEAZones`).
    public var extents: [Range<UInt64>]?
    /// The detail list shown when the row is selected.
    public var fields: [MEAField]
    /// Rows under a group node. Empty for a leaf.
    public var children: [MEANode]
    /// The row stands for a section that holds nothing — a zero-size region,
    /// or one the layout marks erased. The panel draws such a row's value
    /// grey: it is a place in the layout rather than something to read.
    public var isEmptySection: Bool
    /// What the row wears besides its text (`Design/ROW_MARKS.md` §5.3): the
    /// rail, a compressed or holds-checks badge, a problem — decided when the
    /// node is built (`MEATreeMarks`), since everything it is decided from is in
    /// the analysis the node comes out of.
    public var marks: ToolRowMarks
    /// Which glossary entry says what this row *is* — what the `?` beside the
    /// detail list opens for it.
    ///
    /// Decided here, with the name, because this is the one place that knows a
    /// row is the partition table rather than a row that happens to be called
    /// "Regions (FPT)". Nil for a row whose own name is the whole answer (a
    /// file called `home/bup/si_features` is not a term), and the panel then
    /// draws no button rather than one that opens nothing.
    public var helpTerm: HelpTermID?

    public var id: [Int] { path }

    /// True when a deeper selection can pick something: the node has rows of
    /// its own or stands for bytes worth revealing even without them.
    public var isExpandable: Bool { !children.isEmpty }
    public var hasBytes: Bool { range != nil }

    public init(
        path: [Int],
        title: String,
        subtitle: String = "",
        range: Range<UInt64>? = nil,
        extents: [Range<UInt64>]? = nil,
        fields: [MEAField] = [],
        children: [MEANode] = [],
        isEmptySection: Bool = false,
        marks: ToolRowMarks = .none,
        helpTerm: HelpTermID? = nil
    ) {
        self.path = path
        self.title = title
        self.subtitle = subtitle
        self.range = range
        self.extents = extents
        self.fields = fields
        self.children = children
        self.isEmptySection = isEmptySection
        self.marks = marks
        self.helpTerm = helpTerm
    }
}

/// Walking a presented tree by `path` — the identity a parked session keeps and
/// a selection is re-found after a re-parse. `MEANode.path` records the index
/// per level, so re-finding is pure index descent into `children` (no name
/// matching), which stays correct even when titles drift between parses.
public enum MEATree {
    /// The node at `path` in `roots`, or nil when the path leads past the end of
    /// the tree (the file shrank, the tree changed shape). An empty path asks
    /// for a root the caller names differently, so nil too.
    public static func node(at path: [Int], in roots: [MEANode]) -> MEANode? {
        guard let head = path.first else { return nil }
        guard roots.indices.contains(head) else { return nil }
        let root = roots[head]
        let rest = Array(path.dropFirst())
        guard !rest.isEmpty else { return root }
        return node(at: rest, in: root.children)
    }

    /// The tree's shape: how many children each node has, in reading order.
    /// Two trees of one shape have the same paths, so a row found by path
    /// in one is the same row in the other — the names in them may differ
    /// (a file table arriving names the files), the rows do not.
    public static func shape(of roots: [MEANode]) -> [Int] {
        var out = [roots.count]
        func walk(_ nodes: [MEANode]) {
            for node in nodes {
                out.append(node.children.count)
                walk(node.children)
            }
        }
        walk(roots)
        return out
    }
}
