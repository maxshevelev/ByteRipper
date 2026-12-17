import AppKit
import CodeAnalysis
import Find
import Localization

// help: panel.code.usages
/// The usages of a thing in the Search tab: where it is defined, who calls
/// it, who writes and who reads it, or who uses it, each place with its
/// function or node and the line of C that holds it. The tab's field shows
/// the thing after a `Usages:` badge; its cancel button gives the text
/// search back.
extension CodePaneView {
    /// Gives the search field back in place of the usages — a search of the
    /// module (⇧⌘F) starts from it.
    public func endUsages() {
        shownUsages = nil
        searchPanel.endUsages()
    }

    /// Show Usages for the `width` bytes at `address`, named `name`: the
    /// fields of the structure a global there is typed with that start in
    /// them — an EC RAM row of the module's EC RAM, which may span several
    /// fields — or the globals themselves.
    func showUsages(ofDataAt address: CodeAddress, width: Int = 1, name: String) {
        let structures = Dictionary(model.artifact.types.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        // The nearest typed global at or below the address that covers it.
        let holder = model.artifact.symbols.filter { symbol in
            guard symbol.address <= address, let type = symbol.type.flatMap({ structures[$0] }) else { return false }
            return address.value < symbol.address.value + UInt64(max(type.size, 1))
        }.max { $0.address < $1.address }
        // Inside a global, a field. At the global's own address, its first
        // field only when its type is a structure or a union — written as one
        // or as a typedef of one; a scalar there is the global itself.
        func composite(_ name: String) -> Bool {
            guard let type = structures[name] else { return false }
            switch type.kind {
            case "struct", "union": return true
            case "typedef": return type.c.contains("struct") || type.c.contains("union")
                || type.c.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" })
                    .contains { $0 != Substring(name) && structures[String($0)].map { ["struct", "union"].contains($0.kind) } == true }
            default: return false
            }
        }
        let bytes = 0..<max(width, 1)
        if let holder, let type = holder.type, holder.address != address || composite(type) {
            let offset = Int(address.value - holder.address.value)
            showUsages(of: bytes.map { .field(type: type, offset: offset + $0) }, name: type + "." + name)
        } else {
            showUsages(of: bytes.map { .global(CodeAddress(address.value + UInt64($0))) }, name: name)
        }
    }

    /// Shows the usages of `subject`, named `name`, in the Search tab, from
    /// the reading's code index: at once when it is here, once it is read
    /// while it is being read. No function's code is read for it.
    public func showUsages(of subject: CodeUsages.Subject, name: String) {
        showUsages(of: [subject], name: name)
    }

    /// Show Usages for a whole record, by its key: a type; an enum with its
    /// members; a table; every variable of a group or register of a
    /// peripheral. What it holds is the index's to say, so the list waits
    /// for it.
    func showUsages(ofRecord key: String, name: String) {
        showUsages(of: [], name: name)
        whenIndexed { [weak self] in
            guard let self, self.searchPanel.showsUsages, self.shownUsages?.name == name else { return }
            self.showUsages(of: self.subjects(ofRecord: key), name: name)
        }
    }

    /// What a record defines, as the usages know it. A structure's fields
    /// are not counted in: their usages are listed field by field.
    func subjects(ofRecord key: String) -> [CodeUsages.Subject] {
        guard let index = state.nodes.nodes.firstIndex(where: { $0.key == key }) else { return [] }
        let node = state.nodes.nodes[index]
        let defined = usageIndex().definitions(in: .node(index)).filter { subject in
            switch subject {
            case .field: false
            // The index takes a table's name for a type's too.
            case .type: node.address == nil
            default: true
            }
        }
        guard defined.isEmpty else { return defined }
        return [node.address.map(CodeUsages.Subject.global) ?? .type(node.name)]
    }

    /// Shows the usages of several things under one name — the fields one
    /// record row spans — as one list.
    func showUsages(of subjects: [CodeUsages.Subject], name: String) {
        searchAllTask?.cancel()
        searchAllTask = nil
        searchedAll = nil
        shownUsages = (subjects, name)
        showSearchTab(true)
        searchPanel.show(usagesOf: name, categories: [])
        if indexed == nil, isIndexing {
            searchPanel.show(status: L("Loading index…"))
        } else if indexed == nil, let indexProblem {
            searchPanel.show(status: indexProblem)
        }
        whenIndexed { [weak self] in self?.listUsages(of: subjects, name: name) }
    }

    /// The index of every usage: the code index's, or none while it is not
    /// here.
    func usageIndex() -> CodeUsages {
        indexed?.usages ?? CodeUsages()
    }

    /// The module's own names a node's C may mention: its functions, its
    /// named globals, its types and its named constants.
    func codeNames() -> CodeNames {
        indexed?.names ?? CodeNames(artifact: model.artifact, nodes: state.nodes)
    }

    func listUsages(of subjects: [CodeUsages.Subject], name: String) {
        guard searchPanel.showsUsages, let subject = subjects.first else { return }
        let found = usageIndex().usages(of: subjects)
        var categories: [CodeSearchPanel.CategoryItem] = []
        for kind in CodeUsages.Kind.allCases {
            let ofKind = found.filter { $0.kind == kind }
            guard !ofKind.isEmpty else { continue }
            var places: [CodeUsages.Place] = []
            for usage in ofKind where !places.contains(usage.place) { places.append(usage.place) }
            let groups = places.compactMap { place -> CodeSearchPanel.GroupItem? in
                let hits = ofKind.filter { $0.place == place }.map(Self.hit)
                switch place {
                case .function(let entry):
                    // A place whose function the model does not hold is left out.
                    guard let index = model.function(at: entry) else { return nil }
                    return CodeSearchPanel.GroupItem(target: .function(index), name: navigatorName(of: index),
                                                     mark: navigatorMark(of: index), group: groupName(ofFunction: index),
                                                     hits: hits)
                case .node(let index):
                    return CodeSearchPanel.GroupItem(target: .node(index), name: Self.shownName(of: state.nodes.nodes[index]),
                                                     mark: nodeMark(of: index), group: groupName(ofNode: index), hits: hits)
                }
            }
            guard !groups.isEmpty else { continue }
            categories.append(CodeSearchPanel.CategoryItem(title: Self.title(of: kind, subject: subject),
                                                           groups: groups))
        }
        searchPanel.show(usagesOf: name, categories: categories)
    }

    /// A node's mark as the list draws it: its kind's sign at its level.
    func nodeMark(of index: Int) -> String {
        let node = state.nodes.nodes[index]
        return "node.\(node.kind).\(node.level)"
    }

    /// A usage as the tab lists an occurrence: its line without the
    /// indentation, the thing's place in it.
    static func hit(_ usage: CodeUsages.Usage) -> TextSearchHit {
        let indent = usage.lineText.utf16.prefix { $0 == 0x20 || $0 == 0x09 }.count
        let line = String(usage.lineText.utf16.dropFirst(indent)) ?? usage.lineText
        let start = max(0, usage.rangeInLine.lowerBound - indent)
        let end = max(start, usage.rangeInLine.upperBound - indent)
        return TextSearchHit(range: UInt64(usage.range.location)..<UInt64(NSMaxRange(usage.range)),
                             line: usage.line, lineText: line, rangeInLine: start..<end)
    }

    static func title(of kind: CodeUsages.Kind, subject: CodeUsages.Subject) -> String {
        switch kind {
        case .definition: L("Defined")
        case .call: L("Called by")
        case .write: L("Written by")
        case .read:
            if case .function = subject { L("Referenced by") } else { L("Read by") }
        case .use: L("Used by")
        }
    }

    /// The thing a popover explains, as the usages know it; nil for what has
    /// no usages to list.
    static func usageSubject(of subject: CodeExplanation.Subject) -> CodeUsages.Subject? {
        switch subject {
        case let .constant(name, _): .constant(name)
        case let .type(name): .type(name)
        case let .field(type, offset): .field(type: type, offset: offset)
        case let .global(address): .global(address)
        case .unreachable, .pcodeOperation: nil
        }
    }

    // MARK: - For tests

    /// The usages listed: each category's title, and under it each place's
    /// name and lines.
    public var usageResultsForTests: [(category: String, places: [(name: String, lines: [String])])] {
        searchPanel.roots.compactMap { $0 as? CodeSearchPanel.CategoryItem }.map { category in
            (category.title, category.children.map { ($0.name, $0.children.map(\.hit.lineText)) })
        }
    }

    /// What the tab shows in place of the search field while usages stand:
    /// the badge and the name; nil otherwise.
    public var usageTokenForTests: String? {
        guard searchPanel.showsUsages else { return nil }
        return searchPanel.usageBadge.text + " " + searchPanel.usageName.stringValue
    }

    /// Whether the app's search controls are on screen in the tab.
    public var showsSearchQueryForTests: Bool { !searchPanel.showsUsages }

    /// The usages' places with the marks they are drawn with.
    public var usageMarksForTests: [String: String] {
        var marks: [String: String] = [:]
        for category in searchPanel.roots.compactMap({ $0 as? CodeSearchPanel.CategoryItem }) {
            for group in category.children { marks[group.name] = group.mark ?? "" }
        }
        return marks
    }

    /// The cancel button beside the name, pressed.
    public func cancelUsagesForTests() { searchPanel.usageCancel.performClick(nil) }
}

typealias CodeNames = CodeUsages.Names
