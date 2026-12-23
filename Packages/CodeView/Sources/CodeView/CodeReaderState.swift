import CodeAnalysis
import Foundation

/// What the code screen is showing, apart from how it is drawn: the list in
/// the navigator, the search over it, the selected function and instruction.
///
/// The presentation layer of the Code panel. `CodePaneView` draws this state
/// and turns clicks into its calls; the rules — a function the search hides is
/// brought back before it is selected, an instruction selects its function —
/// live here, where a test reaches them without a window.
public struct CodeReaderState: Sendable {
    /// How the Functions list is laid out: as the artifact lists the functions
    /// (by entry address), as the tree of calls around the selected function, or
    /// by the groups the review made — each subsystem's functions, variables,
    /// types and constants together, the library functions and the stubs
    /// apart, and the functions in no group after them. `groups` keeps the raw
    /// value the grouping by review level had, so a kept choice opens in it.
    public enum FunctionOrder: Int, CaseIterable, Sendable {
        case address, calls, groups
    }

    /// How far the review has got with a function: its mark in every order,
    /// the readiness band's shares, and — for the library functions and the
    /// stubs — a heading of the grouped order. The words are the view's; the
    /// state names the level, so a test is not tied to a language.
    public enum FunctionGroup: Int, CaseIterable, Sendable {
        /// Nothing keeps it from full.
        case full
        /// Some review work is done, but a gap remains.
        case partial
        /// Nothing of the review: a placeholder name, no comments, no names.
        case decompiled
        /// A library routine the module links in, or one tagged `library`.
        case library
        /// An external function or a thunk: the exporter writes no C for it.
        case noBody
        /// A body that does nothing: the prologue and the epilogue, or one
        /// call of another stub.
        case stub
        /// An artifact from before the level was recorded, or one whose level
        /// this reader does not know.
        case unknown
    }

    /// Whose library a library function is, as the grouped list sorts the
    /// Library functions group: the three kinds a review names, then a library
    /// whose kind was not recorded (a bare `library` tag, a v7 artifact).
    /// A library under Shared Libraries, by the name the registry or the
    /// shared types give it: `edk2`, `amd`, `insyde`, `board:NM-D562`, …;
    /// empty for a library function whose kind was never recorded
    /// (TOOL_CONTRACTS §16.1 L4).
    public struct LibrarySection: Hashable, Sendable, CustomStringConvertible {
        public let name: String

        public init(_ name: String) { self.name = name }

        public static let edk2 = LibrarySection("edk2")
        public static let amd = LibrarySection("amd")
        public static let intel = LibrarySection("intel")
        public static let ite = LibrarySection("ite")
        public static let toolchain = LibrarySection("toolchain")
        public static let unrecorded = LibrarySection("")

        public var description: String { name.isEmpty ? "unrecorded" : name }

        /// The order Shared Libraries lists them in: the specifications and
        /// reference code, the vendors by name, the boards, and a kind never
        /// recorded last.
        static func ordered(_ a: LibrarySection, _ b: LibrarySection) -> Bool {
            func rank(_ section: LibrarySection) -> Int {
                if let known = ["edk2", "amd", "intel", "ite", "toolchain"].firstIndex(of: section.name) { return known }
                if section.name.isEmpty { return 7 }
                return section.name.hasPrefix("board:") ? 6 : 5
            }
            let (l, r) = (rank(a), rank(b))
            return l != r ? l < r : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// One row of the Functions list: a heading, a library kind's heading
    /// inside the Library functions group, or a function and how deep in the
    /// call tree or the groups it sits.
    public enum FunctionRow: Equatable, Sendable {
        /// The library functions' or the stubs' heading.
        case group(FunctionGroup)
        case section(LibrarySection)
        /// A group the review made, by its place in `nodes.groups`.
        case reviewGroup(Int)
        /// By groups, the heading of what no group holds.
        case other
        case function(Int, level: Int)
        /// The end of a call tree cut short: more ways lead to the function
        /// than the list can walk.
        case callsCut
        /// The heading of a kind of the module's other code: its types,
        /// peripherals, variables or constants.
        case nodeKind(CodeNodes.Kind)
        /// One of those, by its place in `nodes`.
        case node(Int)

        /// The node's place in `nodes`, nil for any other row.
        public var node: Int? {
            if case let .node(index) = self { return index }
            return nil
        }

        /// The kind's heading, nil for any other row.
        public var nodeKind: CodeNodes.Kind? {
            if case let .nodeKind(kind) = self { return kind }
            return nil
        }

        /// The function's place in the artifact, nil for a heading.
        public var function: Int? {
            if case let .function(index, _) = self { return index }
            return nil
        }

        /// The heading's group, nil for a function and a library kind.
        public var group: FunctionGroup? {
            if case let .group(group) = self { return group }
            return nil
        }

        /// The review group's heading, nil for any other row.
        public var reviewGroup: Int? {
            if case let .reviewGroup(index) = self { return index }
            return nil
        }

        /// The library kind's heading, nil for any other row.
        public var section: LibrarySection? {
            if case let .section(section) = self { return section }
            return nil
        }

        /// Whether the row is a heading — a group or a library kind — and not
        /// a function.
        public var isHeading: Bool { function == nil && node == nil }

        /// How far the row is set in: a group's heading, a library kind's
        /// heading under it, or a function of the tree or the groups.
        public var level: Int {
            switch self {
            case let .function(_, level): level
            case .section, .node: 1
            case .group, .callsCut, .nodeKind, .reviewGroup, .other: 0
            }
        }
    }
    /// What the left navigator lists. One at a time, so every function stays
    /// visible when Functions is chosen; the other lists are a click away.
    public enum List: Int, CaseIterable, Sendable {
        case functions, strings, postCodes, statusCodes
    }

    public private(set) var model: CodeModel
    public private(set) var list: List = .functions
    public private(set) var searchText = ""
    /// The selected function by its place in the artifact, not by a row: the
    /// navigator may be showing strings at the time.
    public private(set) var function: Int?
    /// The selected node of the module's other code; the C shows it in
    /// place of the function's while it is chosen.
    public private(set) var node: Int?
    /// The module's types, peripherals, variables and constants.
    public private(set) var nodes: CodeNodes
    /// Names what the model's code and the nodes are now: new with every
    /// state, every read of functions and every change of the nodes, so
    /// what is made of them knows when to be made again.
    public private(set) var contentID = UUID()
    /// The kinds whose nodes are hidden. All start closed: the functions are
    /// what a reader opens the tab for, and a kind is one click away.
    private var collapsedKinds: Set<CodeNodes.Kind> = Set(CodeNodes.Kind.allCases)
    private var kindCounts: [CodeNodes.Kind: Int] = [:]
    /// The selected instruction by its place in the whole listing.
    public private(set) var line: Int?

    /// The navigator's rows for each list after the search, as indices into
    /// the artifact's functions, strings, POST writes and status-code calls.
    public private(set) var listedFunctions: [Int] = []
    public private(set) var listedStrings: [Int] = []
    public private(set) var listedPostCodes: [Int] = []
    public private(set) var listedStatusCodes: [Int] = []

    /// How the Functions list is laid out, and its rows in that order: the
    /// search narrows them in every order.
    public private(set) var functionOrder: FunctionOrder = .address
    public private(set) var functionRows: [FunctionRow] = []
    /// A function's row, in the order in front.
    private var functionRowByIndex: [Int: Int] = [:]
    /// A row of the call tree is a place, not a function: the selected function
    /// has a row at the end of every way down to it, and a function it calls
    /// has a row under every function that calls it. A place is named by its
    /// path, the functions from a root down to it. The paths of the rows, in
    /// step with them, and the row of a path.
    private var callPaths: [[Int]] = []
    private var callRowByPath: [[Int]: Int] = [:]
    /// Whether the call tree keeps to the one way down to the place being read,
    /// its calls under it, and leaves the function's other ways out.
    public private(set) var showsOnlyOpenWay = false
    /// What the reader folded by hand, for the function selected now: a new
    /// selection opens every way down to it again. And the places the tree
    /// shows open now.
    private var openCalls: Set<[Int]> = []
    private var closedCalls: Set<[Int]> = []
    private var shownOpenCalls: Set<[Int]> = []
    /// The place the selected function's own calls hang under: where the reader
    /// chose it, or else its first place.
    private var selectedCallPath: [Int]?
    /// What a layout of the tree would otherwise work out again: each function's
    /// calls, and the ways down to the selected function, so a fold or another
    /// place of it takes no walk. The calls come with the list of functions and
    /// do not change as a function's code is read.
    private var knownCalls: [Int: [Int]] = [:]
    private var knownWays: (focus: Int, ways: [[Int]], cut: Bool)?
    /// The library functions' and the stubs' headings when hidden, and how
    /// many functions each holds whether it is open or closed.
    /// Stubs start closed: a body that does nothing is not what a reader came for.
    private var collapsedGroups: Set<FunctionGroup> = [.stub]
    /// The review's groups the reader opened, by name: a group starts
    /// closed, so the module reads first as the list of its subsystems.
    private var openReviewGroups: Set<String> = []
    private var reviewGroupCounts: [Int: Int] = [:]
    /// Whether what no group holds is hidden, and how much there is.
    private var otherCollapsed = true
    private var otherCount = 0
    private var groupCounts: [FunctionGroup: Int] = [:]
    /// The same for the library kinds inside the Library functions group.
    private var collapsedSections: Set<LibrarySection> = []
    private var sectionCounts: [LibrarySection: Int] = [:]
    /// How many of a kind's functions are the library registry's entries.

    /// A reader over `model`. Its nodes are the code index's, which the
    /// store makes and the pane reads (`CodePaneView+Index`): none until
    /// they come.
    public init(model: CodeModel, nodes: CodeNodes = CodeNodes(nodes: [], registerNames: [])) {
        self.model = model
        self.nodes = nodes
        refilter()
        selectFunction(0)
    }

    /// The same reader over another artifact of the module — a later
    /// revision, another analysis: the list in front, its order, its filter
    /// and what was folded stay; the selection and the call tree's places
    /// are numbered by the old artifact, so the caller puts them back.
    public func carried(to model: CodeModel) -> CodeReaderState {
        // The nodes stay until the new reading's index brings its own: they
        // are what that index is compared with for the New marks.
        var next = CodeReaderState(model: model, nodes: nodes)
        next.list = list
        next.functionOrder = functionOrder
        next.searchText = searchText
        next.showsOnlyOpenWay = showsOnlyOpenWay
        next.collapsedGroups = collapsedGroups
        next.openReviewGroups = openReviewGroups
        next.otherCollapsed = otherCollapsed
        next.collapsedSections = collapsedSections
        next.collapsedKinds = collapsedKinds
        next.refilter()
        return next
    }

    private var artifact: CodeArtifact { model.artifact }

    // MARK: - The navigator

    /// The number of rows the list in front has.
    public var rowCount: Int {
        switch list {
        case .functions: functionRows.count
        case .strings: listedStrings.count
        case .postCodes: listedPostCodes.count
        case .statusCodes: listedStatusCodes.count
        }
    }

    /// Switches the navigator. Returns whether anything changed.
    @discardableResult
    public mutating func show(_ list: List) -> Bool {
        guard self.list != list else { return false }
        self.list = list
        return true
    }

    /// Lays the Functions list out in `order`. Returns whether anything
    /// changed.
    @discardableResult
    public mutating func show(_ order: FunctionOrder) -> Bool {
        guard functionOrder != order else { return false }
        functionOrder = order
        refilter()
        return true
    }

    /// Filters every list. Functions match their name, signature, address or
    /// instruction text; strings and the two call lists match what they say.
    public mutating func search(_ text: String) {
        searchText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        refilter()
    }

    /// Takes the nodes of the reading's code index. The node chosen stays
    /// chosen by its kind and name, or is let go when the index has none.
    public mutating func setNodes(_ nodes: CodeNodes) {
        let chosen = node.flatMap { self.nodes.nodes.indices.contains($0) ? self.nodes.nodes[$0] : nil }
        self.nodes = nodes
        node = chosen.flatMap { old in nodes.nodes.firstIndex { $0.kind == old.kind && $0.name == old.name } }
        contentID = UUID()
        refilter()
    }

    private mutating func refilter() {
        let needle = searchText.lowercased()
        func matches(_ fields: String...) -> Bool {
            needle.isEmpty || fields.contains { $0.lowercased().contains(needle) }
        }
        layOutFunctions(model.functions(matching: needle), searching: !needle.isEmpty)
        listedStrings = artifact.strings.indices.filter { index in
            let entry = artifact.strings[index]
            return matches(entry.value, entry.type, entry.address.description)
        }
        // POST codes by value, the places that send one together, and what
        // the analysis could not tell after the codes it could.
        listedPostCodes = artifact.postCodes.indices.filter { index in
            let entry = artifact.postCodes[index]
            let function = entry.function.flatMap(model.function(at:)).map { model.functions[$0].name } ?? ""
            return matches(entry.text, entry.port, entry.address.description, function,
                           entry.value.map { String(format: "0x%llX", $0) } ?? "")
                || entry.via.contains { matches($0.name ?? "") }
        }.sorted { left, right in
            let a = artifact.postCodes[left], b = artifact.postCodes[right]
            switch (a.value, b.value) {
            case let (x?, y?) where x != y: return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return left < right
            }
        }
        listedStatusCodes = artifact.statusCodeCalls.indices.filter { index in
            let entry = artifact.statusCodeCalls[index]
            return matches(entry.text, entry.address.description)
                || entry.context.contains { matches($0) }
        }
    }

    /// The navigator row of a function, when Functions lists it.
    public func row(ofFunction index: Int) -> Int? {
        if let path = selectedCallPath, path.last == index, let row = callRowByPath[path] {
            return row
        }
        return functionRowByIndex[index]
    }

    /// The rows the selected function stands at. In the call tree that is every
    /// place it has, a recursive call among them; in any other layout, its row.
    public var selectedFunctionRows: IndexSet {
        guard let function, let row = row(ofFunction: function) else { return [] }
        guard functionOrder == .calls, searchText.isEmpty else { return [row] }
        return IndexSet(functionRows.indices.filter { functionRows[$0].function == function })
    }

    /// The row at `row`, when the navigator has one.
    public func functionRow(at row: Int) -> FunctionRow? {
        functionRows.indices.contains(row) ? functionRows[row] : nil
    }

    /// The function at `row`, nil for a heading and for a row out of reach.
    public func function(atRow row: Int) -> Int? {
        functionRow(at: row)?.function
    }

    // MARK: - Laying the Functions list out

    /// Builds `functionRows` from the functions `matching` the search, in the
    /// order in front, and the indices the view looks rows up by.
    private mutating func layOutFunctions(_ matching: [Int], searching: Bool) {
        groupCounts = [:]
        sectionCounts = [:]
        reviewGroupCounts = [:]
        otherCount = 0
        kindCounts = [:]
        callPaths = []
        callRowByPath = [:]
        shownOpenCalls = []
        switch functionOrder {
        case .address:
            functionRows = matching.map { .function($0, level: 0) }
        case .calls:
            functionRows = callRows(matching, searching: searching)
        case .groups:
            functionRows = groupRows(matching, searching: searching)
        }
        listedFunctions = functionRows.compactMap(\.function)
        functionRowByIndex = [:]
        for (row, item) in functionRows.enumerated() {
            // The first of a function's places answers for it.
            if let function = item.function, functionRowByIndex[function] == nil {
                functionRowByIndex[function] = row
            }
        }
        for (row, path) in callPaths.enumerated() { callRowByPath[path] = row }
        layOutNodes(searchText.lowercased())
    }

    /// The module's other code ahead of the functions, in the orders by
    /// address and by calls: a heading per kind that has nodes the search
    /// finds, and its nodes by name while it is open. A search opens every
    /// kind it finds in. By groups only the peripherals; the rest are the
    /// groups' and Other's.
    private mutating func layOutNodes(_ needle: String) {
        // The call tree lists functions only: no node and no library type,
        // with or without a search.
        guard functionOrder != .calls else { return }
        var rows: [FunctionRow] = []
        // By groups only the peripherals head the list: the chip's, never a
        // subsystem's, so no group holds them.
        let kinds = functionOrder == .groups ? [CodeNodes.Kind.peripheral] : CodeNodes.Kind.allCases
        for kind in kinds {
            let members = nodes.nodes(of: kind).filter {
                !isSharedLibraryNode($0)
                    && (functionOrder != .groups || nodes.nodes[$0].group == nil) && nodeMatches($0, needle)
            }
            guard !members.isEmpty else { continue }
            kindCounts[kind] = members.count
            rows.append(.nodeKind(kind))
            guard needle.isEmpty ? !collapsedKinds.contains(kind) : true else { continue }
            rows.append(contentsOf: members.map(FunctionRow.node))
        }
        // By address the library types follow the module's own; by groups
        // they are with the library functions.
        if functionOrder != .groups { rows += libraryRows(functions: [], needle: needle) }
        guard !rows.isEmpty else { return }
        let shift = rows.count
        functionRows = rows + functionRows
        functionRowByIndex = functionRowByIndex.mapValues { $0 + shift }
        var paths: [[Int]: Int] = [:]
        for (path, row) in callRowByPath { paths[path] = row + shift }
        callRowByPath = paths
        if !callPaths.isEmpty { callPaths = Array(repeating: [], count: shift) + callPaths }
    }

    /// Whether a node is found by a search for `needle`: its name, and a
    /// variables node by the variables its C declares.
    private func nodeMatches(_ index: Int, _ needle: String) -> Bool {
        let node = nodes.nodes[index]
        return needle.isEmpty || node.name.lowercased().contains(needle)
            || (node.kind == .variable && node.c.lowercased().contains(needle))
    }

    /// Whether a kind shows its nodes.
    public func isKindExpanded(_ kind: CodeNodes.Kind) -> Bool {
        !collapsedKinds.contains(kind)
    }

    /// Opens or closes a kind's nodes.
    public mutating func toggleKindExpanded(_ kind: CodeNodes.Kind) {
        if collapsedKinds.contains(kind) {
            collapsedKinds.remove(kind)
        } else {
            collapsedKinds.insert(kind)
        }
        refilter()
    }

    /// The row of a node, when the list shows it.
    public func row(ofNode index: Int) -> Int? {
        functionRows.firstIndex(of: .node(index))
    }

    /// Chooses a node: its C is shown until a function is chosen again. By
    /// groups, a closed review group, Other or the peripherals' heading opens
    /// to show it. Returns whether the rows were laid out again, which
    /// the view then draws.
    @discardableResult
    public mutating func selectNode(_ index: Int?) -> Bool {
        node = index.flatMap { nodes.nodes.indices.contains($0) ? $0 : nil }
        if let node, let library = nodes.nodes[node].library {
            let section = LibrarySection(library)
            guard collapsedGroups.contains(.library) || collapsedSections.contains(section) else { return false }
            collapsedGroups.remove(.library)
            collapsedSections.remove(section)
            refilter()
            return true
        }
        if let node, nodes.nodes[node].unnamedLibrary == true {
            guard collapsedGroups.contains(.library) else { return false }
            collapsedGroups.remove(.library)
            refilter()
            return true
        }
        guard functionOrder == .groups, let node else { return false }
        if let group = nodes.nodes[node].group {
            guard !openReviewGroups.contains(group) else { return false }
            openReviewGroups.insert(group)
        } else if nodes.nodes[node].kind == .peripheral {
            guard collapsedKinds.contains(.peripheral) else { return false }
            collapsedKinds.remove(.peripheral)
        } else {
            guard otherCollapsed, !nodes.groups.isEmpty else { return false }
            otherCollapsed = false
        }
        refilter()
        return true
    }

    /// The review group a function is in, by its place in `nodes.groups`;
    /// nil for a function in none. A library function and a stub are listed
    /// under their own headings whatever group names them.
    public func reviewGroup(of index: Int) -> Int? {
        guard group(of: index) != .library, group(of: index) != .stub else { return nil }
        let entry = model.functions[index].entry
        return nodes.groups.firstIndex { $0.functions.contains(entry) }
    }

    /// The grouped order: the review's groups by name, each with its
    /// types, constants, variables and functions; what no group holds —
    /// with no review group at all, the same under no heading, first; the
    /// stubs; and the library functions under their kinds.
    /// A heading with nothing the search finds is not shown, and a search
    /// opens every review group it finds in.
    private mutating func groupRows(_ matching: [Int], searching: Bool) -> [FunctionRow] {
        var rows: [FunctionRow] = []
        let needle = searchText.lowercased()
        var byGroup: [Int: [Int]] = [:]
        var other: [Int] = []
        var entryGroups: [CodeAddress: Int] = [:]
        for (group, listed) in nodes.groups.enumerated() {
            for entry in listed.functions where entryGroups[entry] == nil { entryGroups[entry] = group }
        }
        for index in matching where group(of: index) != .library && group(of: index) != .stub {
            if let group = entryGroups[model.functions[index].entry] {
                byGroup[group, default: []].append(index)
            } else {
                other.append(index)
            }
        }
        let kindOrder: [CodeNodes.Kind] = [.type, .constant, .variable, .peripheral]
        let named = nodes.groups.indices.sorted {
            nodes.groups[$0].name.localizedStandardCompare(nodes.groups[$1].name) == .orderedAscending
        }
        for group in named {
            let name = nodes.groups[group].name
            let functions = (byGroup[group] ?? []).sorted(by: byName)
            let members = nodes.nodes.indices.filter { nodes.nodes[$0].group == name && nodeMatches($0, needle) }
                .sorted { byKindAndName($0, $1, kindOrder) }
            guard !functions.isEmpty || !members.isEmpty else { continue }
            reviewGroupCounts[group] = functions.count + members.count
            rows.append(.reviewGroup(group))
            guard searching || openReviewGroups.contains(name) else { continue }
            rows.append(contentsOf: members.map(FunctionRow.node))
            rows.append(contentsOf: functions.map { FunctionRow.function($0, level: 1) })
        }
        // A module the review did not divide is one group: its types,
        // constants, variables and functions head the list with no heading
        // of their own, the stubs and the library after them.
        if nodes.groups.isEmpty { rows += oneGroupRows(other, needle: needle, kindOrder: kindOrder) }
        // What no group holds follows the groups; the stubs come after it,
        // and the library functions, which are not the module's own work,
        // close the list.
        if !nodes.groups.isEmpty { rows += otherRows(other, needle: needle, searching: searching, kindOrder: kindOrder) }
        let stubs = matching.filter { self.group(of: $0) == .stub }.sorted(by: byName)
        if !stubs.isEmpty {
            groupCounts[.stub] = stubs.count
            rows.append(.group(.stub))
            if !collapsedGroups.contains(.stub) { rows.append(contentsOf: stubs.map { FunctionRow.function($0, level: 1) }) }
        }
        rows += libraryRows(functions: matching.filter { self.group(of: $0) == .library }, needle: needle)
        return rows
    }

    /// Shared Libraries: each library the module uses, its types first, then
    /// its functions (TOOL_CONTRACTS §16.1 L4); a library with none the
    /// search finds is not shown. The other orders list the functions where
    /// they stand in the code, and only the types here.
    private mutating func libraryRows(functions: [Int], needle: String) -> [FunctionRow] {
        let types = nodes.nodes.indices.filter { nodes.nodes[$0].library != nil && nodeMatches($0, needle) }
            .sorted { byKindAndName($0, $1, [.type, .constant]) }
        // A held type no agent named the library of stands in Shared
        // Libraries itself, above the named ones (§16.1 L4).
        let unnamed = nodes.nodes.indices.filter {
            nodes.nodes[$0].library == nil && nodes.nodes[$0].unnamedLibrary == true && nodeMatches($0, needle)
        }.sorted { byKindAndName($0, $1, [.type, .constant]) }
        guard !types.isEmpty || !unnamed.isEmpty || !functions.isEmpty else { return [] }
        groupCounts[.library] = types.count + unnamed.count + functions.count
        var rows: [FunctionRow] = [.group(.library)]
        guard !collapsedGroups.contains(.library) || !needle.isEmpty else { return rows }
        rows.append(contentsOf: unnamed.map(FunctionRow.node))
        var sections = Set(functions.compactMap { librarySection(of: $0) })
        for index in types { sections.insert(LibrarySection(nodes.nodes[index].library ?? "")) }
        for section in sections.sorted(by: LibrarySection.ordered) {
            let own = types.filter { nodes.nodes[$0].library == section.name }
            let calls = functions.filter { librarySection(of: $0) == section }.sorted(by: byName)
            sectionCounts[section] = own.count + calls.count
            rows.append(.section(section))
            guard !collapsedSections.contains(section) || !needle.isEmpty else { continue }
            rows.append(contentsOf: own.map(FunctionRow.node))
            rows.append(contentsOf: calls.map { FunctionRow.function($0, level: 2) })
        }
        return rows
    }

    /// The row of the heading `row` stands under: a library's for its types
    /// and functions, Shared Libraries' for a library and for a type with no
    /// library named; nil for a row under no heading. A library and a node
    /// are set in alike, so a library's row is known by what it is.
    func headingRow(over row: Int) -> Int? {
        guard let item = functionRow(at: row), item.level > 0 else { return nil }
        let above = (0..<row).reversed().first { index in
            guard let other = functionRow(at: index), other.node == nil else { return false }
            return other.level < item.level || (other.section != nil && item.section == nil)
        }
        guard let above, let heading = functionRow(at: above), heading.isHeading else { return nil }
        // A module with no groups lists its own nodes under no heading, after
        // the peripherals' (`oneGroupRows`).
        if let kind = heading.nodeKind, let node = item.node, nodes.nodes[node].kind != kind { return nil }
        return above
    }

    /// Whether a node is a library's — its library named or not yet — and so
    /// listed in Shared Libraries, never among the module's own (§16.1 L4).
    public func isSharedLibraryNode(_ index: Int) -> Bool {
        nodes.nodes[index].library != nil || nodes.nodes[index].unnamedLibrary == true
    }

    /// Nodes by their kinds' order, then by name as the functions read.
    private func byKindAndName(_ a: Int, _ b: Int, _ kindOrder: [CodeNodes.Kind]) -> Bool {
        let (left, right) = (nodes.nodes[a], nodes.nodes[b])
        let (l, r) = (kindOrder.firstIndex(of: left.kind) ?? 0, kindOrder.firstIndex(of: right.kind) ?? 0)
        guard l == r else { return l < r }
        return left.name.localizedStandardCompare(right.name) == .orderedAscending
    }

    /// A module with no review groups, by groups: its nodes, then its
    /// functions, as one group lists them, under no heading.
    private func oneGroupRows(_ functions: [Int], needle: String, kindOrder: [CodeNodes.Kind]) -> [FunctionRow] {
        let members = nodes.nodes.indices.filter {
            nodes.nodes[$0].kind != .peripheral && !isSharedLibraryNode($0) && nodeMatches($0, needle)
        }.sorted { byKindAndName($0, $1, kindOrder) }
        return members.map(FunctionRow.node) + functions.sorted(by: byName).map { FunctionRow.function($0, level: 0) }
    }

    /// Whether the grouped order lists the module as one group, under no
    /// heading: the review made none.
    public var listsOneGroup: Bool { functionOrder == .groups && nodes.groups.isEmpty }

    /// Other: what no group of the review holds, one flat list as a group's
    /// — its types, constants and variables, then its functions. A search
    /// opens it.
    private mutating func otherRows(_ functions: [Int], needle: String, searching: Bool,
                                    kindOrder: [CodeNodes.Kind]) -> [FunctionRow] {
        let members = nodes.nodes.indices.filter {
            nodes.nodes[$0].group == nil && !isSharedLibraryNode($0) && nodes.nodes[$0].kind != .peripheral
                && nodeMatches($0, needle)
        }.sorted { byKindAndName($0, $1, kindOrder) }
        let count = members.count + functions.count
        guard count > 0 else { return [] }
        otherCount = count
        guard searching || !otherCollapsed else { return [.other] }
        return [.other] + members.map(FunctionRow.node)
            + functions.sorted(by: byName).map { FunctionRow.function($0, level: 1) }
    }

    /// Whose library a library function is; nil for a function at any other
    /// level.
    public func librarySection(of index: Int) -> LibrarySection? {
        let function = model.functions[index]
        guard function.reviewLevel == .library else { return nil }
        return LibrarySection(function.libraryKind?.rawValue ?? "")
    }

    /// Whether a library kind shows its functions. Open until the reader
    /// closes it, as a group is.
    public func isSectionExpanded(_ section: LibrarySection) -> Bool {
        !collapsedSections.contains(section)
    }

    /// Opens or closes a library kind's functions.
    public mutating func toggleSectionExpanded(_ section: LibrarySection) {
        if collapsedSections.contains(section) {
            collapsedSections.remove(section)
        } else {
            collapsedSections.insert(section)
        }
        refilter()
    }

    /// Whether a review group shows its members.
    public func isReviewGroupExpanded(_ group: Int) -> Bool {
        nodes.groups.indices.contains(group) && openReviewGroups.contains(nodes.groups[group].name)
    }

    /// Opens or closes a review group's members.
    public mutating func toggleReviewGroupExpanded(_ group: Int) {
        guard nodes.groups.indices.contains(group) else { return }
        let name = nodes.groups[group].name
        if openReviewGroups.contains(name) { openReviewGroups.remove(name) } else { openReviewGroups.insert(name) }
        refilter()
    }

    /// Whether what no group holds is shown.
    public var isOtherExpanded: Bool { !otherCollapsed }

    /// Opens or closes what no group holds.
    public mutating func toggleOtherExpanded() {
        otherCollapsed.toggle()
        refilter()
    }

    /// Whether the library functions' or the stubs' heading shows its
    /// functions: open until the reader closes it, the stubs closed at first.
    public func isGroupExpanded(_ group: FunctionGroup) -> Bool {
        !collapsedGroups.contains(group)
    }

    /// Opens or closes the library functions' or the stubs' heading.
    public mutating func toggleGroupExpanded(_ group: FunctionGroup) {
        if collapsedGroups.contains(group) {
            collapsedGroups.remove(group)
        } else {
            collapsedGroups.insert(group)
        }
        refilter()
    }

    /// The navigator's alphabetical order: by name, case aside; two functions
    /// with one name keep the artifact's order.
    private func byName(_ left: Int, _ right: Int) -> Bool {
        let order = model.functions[left].name.caseInsensitiveCompare(model.functions[right].name)
        return order == .orderedSame ? left < right : order == .orderedAscending
    }

    /// The review level the artifact records for a function; nil — an
    /// artifact from before v7 — is shown as unrecorded rather than guessed.
    /// The review group a function belongs to, in any order of the list.
    public func group(of index: Int) -> FunctionGroup {
        switch model.functions[index].reviewLevel {
        case .full: .full
        case .partial: .partial
        case .decompiled: .decompiled
        case .library: .library
        case .noBody: .noBody
        case .stub: .stub
        case nil: .unknown
        }
    }

    /// How many functions the heading at `row` covers, open or closed; nil
    /// when the row is not a heading.
    public func groupCount(at row: Int) -> Int? {
        switch functionRow(at: row) {
        case let .group(group)?: groupCounts[group]
        case let .section(section)?: sectionCounts[section]
        case let .nodeKind(kind)?: kindCounts[kind]
        case let .reviewGroup(group)?: reviewGroupCounts[group]
        case .other?: otherCount
        default: nil
        }
    }

    /// How many places a look at the tree may visit on its way to the selected
    /// function, how many ways down to it are listed, and how many of the calls
    /// under it open by themselves. The ways down double with every function
    /// that is reached twice, and a selection lays the tree out on the spot.
    private static let callPathVisits = 50_000
    private static let callPathRows = 2_000
    private static let callTreeRows = 1_000

    /// The call tree around the selected function, as rows: every way down to
    /// it from the tops of the trees, all of it open, and under it the tree of
    /// what it calls. A way down that would pass a function twice is not one,
    /// and a function that a call below the selected one brings back shows as a
    /// recursive call that goes no deeper, so a circle ends where it closes.
    ///
    /// A function not on a way down and not called from the selected one is
    /// not listed. Where the selected function has several places its calls
    /// open under one of them; the others keep theirs behind the arrow.
    ///
    /// A search shows what it matches as one alphabetical list, whatever the
    /// tree holds: a find is not a walk down the calls.
    private mutating func callRows(_ matching: [Int], searching: Bool) -> [FunctionRow] {
        guard !model.functions.isEmpty else { return [] }
        if searching {
            return matching.sorted(by: byName).map { FunctionRow.function($0, level: 0) }
        }
        guard let focus = function else {
            return callRoots().map { FunctionRow.function($0, level: 0) }
        }
        var known = knownCalls
        func callsOf(_ index: Int) -> [Int] {
            if let calls = known[index] { return calls }
            let found = calls(of: index)
            known[index] = found
            return found
        }
        func isRecursive(_ path: [Int]) -> Bool {
            guard let last = path.last else { return false }
            return path.dropLast().contains(last)
        }

        let (ways, cut): ([[Int]], Bool)
        if let held = knownWays, held.focus == focus {
            (ways, cut) = (held.ways, held.cut)
        } else {
            (ways, cut) = callWays(to: focus, callsOf: callsOf)
            knownWays = (focus, ways, cut)
        }
        let home = selectedCallPath.flatMap { $0.last == focus && ways.contains($0) ? $0 : nil }
            ?? ways.first { $0.last == focus }
        selectedCallPath = home

        // The calls under the selected function open nearest first, as far as
        // the list has room; the arrow opens any that is left closed.
        var open: Set<[Int]> = []
        if let home {
            var waiting = [home], next = 0, room = Self.callTreeRows
            while next < waiting.count {
                let path = waiting[next]
                next += 1
                guard !isRecursive(path), !closedCalls.contains(path), let last = path.last else { continue }
                let calls = callsOf(last)
                guard !calls.isEmpty, calls.count <= room else { continue }
                room -= calls.count
                open.insert(path)
                waiting += calls.map { path + [$0] }
            }
        }

        var rows: [FunctionRow] = []
        var paths: [[Int]] = []
        var shownOpen: Set<[Int]> = []
        func add(_ path: [Int]) {
            guard let index = path.last else { return }
            rows.append(.function(index, level: path.count - 1))
            paths.append(path)
        }
        func addCalls(under path: [Int]) {
            guard let last = path.last, !isRecursive(path), !closedCalls.contains(path),
                  open.contains(path) || openCalls.contains(path) else { return }
            let calls = callsOf(last)
            guard !calls.isEmpty else { return }
            shownOpen.insert(path)
            for callee in calls {
                add(path + [callee])
                addCalls(under: path + [callee])
            }
        }
        var folded: [Int]?
        for way in ways where !showsOnlyOpenWay || home?.starts(with: way) == true {
            if let folded, way.starts(with: folded) { continue }
            folded = nil
            add(way)
            if way.last == focus {
                addCalls(under: way)
            } else if closedCalls.contains(way) {
                folded = way
            } else {
                shownOpen.insert(way)
            }
        }
        knownCalls = known
        shownOpenCalls = shownOpen
        callPaths = paths
        if cut, !showsOnlyOpenWay { rows.append(.callsCut) }
        return rows
    }

    /// Every way down to `focus` from the tops of the trees, a place before the
    /// places under it, and whether the walk stopped before it had them all.
    /// The way stops at `focus`; what `focus` calls is the tree's other half.
    private func callWays(to focus: Int, callsOf: (Int) -> [Int]) -> (ways: [[Int]], cut: Bool) {
        var callersOf: [Int: [Int]] = [:]
        for index in model.functions.indices {
            for callee in callsOf(index) { callersOf[callee, default: []].append(index) }
        }
        var leading: Set<Int> = []
        var waiting = [focus]
        while let index = waiting.popLast() {
            guard leading.insert(index).inserted else { continue }
            waiting += callersOf[index] ?? []
        }

        var ways: [[Int]] = []
        var onWay: Set<Int> = []
        var visits = 0
        var cut = false
        func walk(_ path: [Int]) -> Bool {
            guard let index = path.last else { return false }
            visits += 1
            guard visits <= Self.callPathVisits else {
                cut = true
                return false
            }
            let start = ways.count
            ways.append(path)
            if index == focus { return true }
            onWay.insert(index)
            defer { onWay.remove(index) }
            var arrives = false
            for callee in callsOf(index) where leading.contains(callee) && !onWay.contains(callee) {
                guard ways.count < Self.callPathRows else {
                    cut = true
                    break
                }
                if walk(path + [callee]) { arrives = true }
            }
            // Every way on from here came back to a function already passed.
            if !arrives { ways.removeSubrange(start...) }
            return arrives
        }
        for root in callRoots() where leading.contains(root) { _ = walk([root]) }
        return (ways, cut)
    }

    /// The functions a function calls, each once, alphabetically.
    private func calls(of index: Int) -> [Int] {
        Array(Set(model.functions[index].callees.compactMap { model.function(at: $0) })).sorted(by: byName)
    }

    /// The tops of the trees: the image's entry, then the functions nothing
    /// calls, then the first of each circle no root reaches, each set
    /// alphabetically. Built the same way on every look, so opening one row
    /// never moves another.
    private func callRoots() -> [Int] {
        var roots = model.functions.indices.filter { model.functions[$0].callers.isEmpty }
        roots.sort(by: byName)
        // The image's entry first, where the headers or the name place it.
        if let entry = entryFunction() {
            roots.removeAll { $0 == entry }
            roots.insert(entry, at: 0)
        }
        var reached: Set<Int> = []
        func reach(_ start: Int) {
            var waiting = [start]
            while let index = waiting.popLast() {
                guard reached.insert(index).inserted else { continue }
                waiting += model.functions[index].callees.compactMap { model.function(at: $0) }
            }
        }
        roots.forEach(reach)
        for index in model.functions.indices.sorted(by: byName) where !reached.contains(index) {
            roots.append(index)
            reach(index)
        }
        return roots
    }

    /// The place a row of the call tree stands for; nil in any other layout.
    public func callPath(atRow row: Int) -> [Int]? {
        callPaths.indices.contains(row) && !callPaths[row].isEmpty ? callPaths[row] : nil
    }

    /// The row of a place, when the tree shows it.
    public func row(ofCallPath path: [Int]) -> Int? {
        callRowByPath[path]
    }

    /// Keeps the call tree to the way down to the place being read, or shows
    /// every way again.
    public mutating func showOnlyOpenWay(_ only: Bool) {
        guard showsOnlyOpenWay != only else { return }
        showsOnlyOpenWay = only
        if functionOrder == .calls, searchText.isEmpty { layOutFunctions([], searching: false) }
    }

    /// Whether the row is the place the selected function's calls open at, and
    /// not one of its other places.
    public func isOpenPlace(atRow row: Int) -> Bool {
        guard let path = callPath(atRow: row) else { return false }
        return path == selectedCallPath
    }

    /// Whether the row lies on the way down to the place the selected function's
    /// calls open at: the functions from its root to that place, itself too.
    public func isOnChosenWay(atRow row: Int) -> Bool {
        guard let path = callPath(atRow: row), let chosen = selectedCallPath,
              path.count <= chosen.count else { return false }
        return chosen.starts(with: path)
    }

    /// Whether this place gives calls to open. A function already on the way
    /// down to it is a recursive call: its row says so and goes no deeper, or
    /// the tree would have no bottom.
    public func hasCalls(path: [Int]) -> Bool {
        guard let index = path.last, !isRecursiveCall(path: path) else { return false }
        return !calls(of: index).isEmpty
    }

    /// Whether this place is a call back to a function already on the way down
    /// to it: where the tree cuts a circle.
    public func isRecursiveCall(path: [Int]) -> Bool {
        guard let index = path.last else { return false }
        return path.dropLast().contains(index)
    }

    /// Whether the tree shows what lies under this place.
    public func isExpanded(path: [Int]) -> Bool {
        shownOpenCalls.contains(path)
    }

    /// Opens or closes one place. The same function under another caller stays
    /// as it is. A place with no calls has nothing to open.
    public mutating func toggleExpanded(path: [Int]) {
        guard hasCalls(path: path) else { return }
        if shownOpenCalls.contains(path) {
            closedCalls.insert(path)
            openCalls.remove(path)
        } else {
            closedCalls.remove(path)
            openCalls.insert(path)
        }
        refilter()
    }

    /// The reader chose the function at this row: that is the place its
    /// selection stays at, and its calls open under.
    public mutating func chooseCallPlace(atRow row: Int) {
        guard let path = callPath(atRow: row), path != selectedCallPath else { return }
        guard path.last == function, let function else {
            selectedCallPath = path
            return
        }
        // Where a circle closes is not a place of its own to read from.
        guard !isRecursiveCall(path: path) else { return }
        selectedCallPath = path
        // Its calls open here and close at its other places. What the reader
        // folded or opened anywhere else stays as it is.
        openCalls = openCalls.filter { place in
            guard let at = place.firstIndex(of: function) else { return true }
            return Array(place[...at]) == path
        }
        closedCalls.remove(path)
        if searchText.isEmpty { layOutFunctions([], searching: false) }
    }

    /// The places open now by the functions' entries, which outlive a revision:
    /// a function's index does not.
    public var openCallEntries: [[CodeAddress]] {
        openCalls.map { $0.map { model.functions[$0].entry } }
    }

    /// Opens the places a pane before this one had open; a function no longer
    /// here takes its place with it, and a call no longer made is never walked.
    public mutating func openCallPlaces(_ places: [[CodeAddress]]) {
        for place in places {
            let path = place.compactMap { model.function(at: $0) }
            if path.count == place.count { openCalls.insert(path) }
        }
        refilter()
    }

    /// The module's entry: the function at the image's entry point when the
    /// module's headers are known, or else the one Ghidra named `entry`.
    /// A review renames the entry, so the name alone is not enough.
    private func entryFunction() -> Int? {
        if let layout = model.layout {
            let base = artifact.program?.imageBase?.value ?? layout.imageBase
            var candidates = [base &+ layout.entryPoint]
            // A TE image's entry point is counted from the image base the
            // loader takes the stripped header off.
            if layout.format == .te { candidates.append(base &+ layout.entryPoint &- 40) }
            for address in candidates {
                if let index = model.function(at: CodeAddress(address)) { return index }
            }
        }
        // An EC image (`ModuleLayout.Format.flat`) starts with its vectors:
        // the word at 0 jumps to the reset code, which the EC pass names
        // `ResetEntry`.
        let names = model.layout?.format == .flat ? ["ResetEntry", "entry"] : ["entry"]
        for name in names {
            if let index = model.functions.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                return index
            }
        }
        return nil
    }

    /// Makes Functions the list in front, with the search cleared when it hides
    /// `index`. The call tree needs no opening: selecting the function lays it
    /// out around that function. Returns whether the navigator changed.
    @discardableResult
    public mutating func reveal(function index: Int) -> Bool {
        guard model.functions.indices.contains(index) else { return false }
        var changed = show(.functions)
        if row(ofFunction: index) == nil {
            if !searchText.isEmpty {
                search("")
                changed = true
            }
            if functionOrder == .groups, collapsedGroups.contains(group(of: index)) {
                collapsedGroups.remove(group(of: index))
                refilter()
                changed = true
            }
            if functionOrder == .groups, let group = reviewGroup(of: index),
               !openReviewGroups.contains(nodes.groups[group].name) {
                openReviewGroups.insert(nodes.groups[group].name)
                refilter()
                changed = true
            }
            if functionOrder == .groups, !nodes.groups.isEmpty, otherCollapsed, reviewGroup(of: index) == nil,
               group(of: index) != .library, group(of: index) != .stub {
                otherCollapsed = false
                refilter()
                changed = true
            }
            if functionOrder == .groups, let section = librarySection(of: index),
               collapsedSections.contains(section) {
                collapsedSections.remove(section)
                refilter()
                changed = true
            }
        }
        return changed
    }

    /// Takes in functions' code read after the model was made.
    public mutating func load(_ functions: [CodeArtifact.Function]) {
        model.load(functions)
        contentID = UUID()
        if let function, line == nil { line = model.lines(ofFunction: function).first?.global }
        // A search looks through the instructions, which are here now.
        if !searchText.isEmpty { refilter() }
    }

    // MARK: - Selection

    public var selectedFunction: CodeArtifact.Function? {
        guard let function, model.functions.indices.contains(function) else { return nil }
        return model.functions[function]
    }

    /// The selected function's instructions — the listing shows one function,
    /// the way C does.
    public var lines: ArraySlice<CodeModel.Line> {
        guard let function else { return [] }
        return model.lines(ofFunction: function)
    }

    /// The listing row of an instruction, when it is in the selected function.
    public func row(ofLine line: Int) -> Int? {
        let lines = lines
        guard lines.indices.contains(line) else { return nil }
        return line - lines.startIndex
    }

    public var selectedRow: Int? { line.flatMap(row(ofLine:)) }

    /// Selects a function and its first instruction.
    public mutating func selectFunction(_ index: Int) {
        guard model.functions.indices.contains(index) else { return }
        let moved = function != index
        function = index
        node = nil
        line = model.lines(ofFunction: index).first?.global
        if moved { layOutCallsAroundSelection() }
    }

    /// Selects an instruction, and the function that holds it.
    public mutating func selectLine(_ global: Int) {
        guard model.lines.indices.contains(global) else { return }
        let moved = function != model.lines[global].function
        node = nil
        function = model.lines[global].function
        line = global
        if moved { layOutCallsAroundSelection() }
    }

    /// The call tree stands around the selected function: another selection
    /// lays it out anew, every way down to it open whatever was folded before.
    private mutating func layOutCallsAroundSelection() {
        guard functionOrder == .calls else { return }
        openCalls = []
        closedCalls = []
        if searchText.isEmpty { layOutFunctions([], searching: false) }
    }

    /// The selected instruction, when there is one.
    public var selectedLine: CodeModel.Line? {
        guard let line, model.lines.indices.contains(line) else { return nil }
        return model.lines[line]
    }
}
