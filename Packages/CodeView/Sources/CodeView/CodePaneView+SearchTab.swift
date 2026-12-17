import AppKit
import CodeAnalysis
import Find
import Localization
import ToolModuleKit

/// The navigator's Search tab (#41): one search over the C of every function
/// of the module and its description, the occurrences listed as a tree, and a
/// click that opens the function, or the description, on the occurrence.
///
/// The query controls are the app's — the same field, case rule, whole-word
/// rule and recent queries as the bar over the code; the pane searches and
/// shows.
extension CodePaneView {
    /// Gives the tab the app's query controls.
    public func setSearchQueryView(_ view: NSView) {
        searchPanel.queryView = view
    }

    /// Puts the Search tab in front of the lists, or the lists back.
    public func showSearchTab(_ shows: Bool) {
        if shows, showsInterfacesTab {
            showsInterfacesTab = false
            interfacesPanel.isHidden = true
        }
        if shows, shownRecordSection != nil {
            shownRecordSection = nil
            recordPanel.isHidden = true
        }
        showsSearchTab = shows
        searchPanel.isHidden = !shows
        drawListSwitch()
    }

    /// Searches what the tab's places take in — every function's C, the
    /// description — for `query` and lists what it finds. The functions whose
    /// code has not been read yet are read first.
    public func searchAllFunctions(_ query: TextQuery) {
        searchPanel.endUsages()
        showSearchTab(true)
        startSearchAll(query)
    }

    /// The search itself, the tab left in front or not.
    private func startSearchAll(_ query: TextQuery) {
        searchAllTask?.cancel()
        searchAllTask = nil
        guard !query.text.isEmpty else {
            searchedAll = nil
            searchPanel.clear()
            paintFindMatches()
            return
        }
        searchedAll = query
        guard hasCodeToRead, !searchPanel.places.isDisjoint(with: [.code, .comments]) else { return runSearchAll(query) }
        searchPanel.show(status: L("Reading all functions…"))
        // A read that fails leaves those functions out; the rest is searched.
        whenRead(nil, quietly: true, otherwise: { [weak self] in
            guard let self, self.searchedAll == query else { return }
            self.runSearchAll(query)
        }) { [weak self] in
            guard let self, self.searchedAll == query else { return }
            self.runSearchAll(query)
        }
    }

    private func runSearchAll(_ query: TextQuery) {
        // Nothing ticked: no search, and the line says so, not that the
        // pattern was not found.
        guard !searchPanel.places.isEmpty else {
            searchPanel.show([], truncated: false)
            searchPanel.show(status: L("Tick where to search"))
            paintFindMatches()
            return
        }
        searchedDescription = descriptionView.hasDescription ? descriptionView.textView.string : nil
        let corpus = searchCorpus
        let places = searchPanel.places
        searchPanel.show(status: L("Searching…"))
        searchAllTask = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                try? TextCorpusSearch.search(query, in: corpus, shouldCancel: { Task.isCancelled },
                                             keeping: Self.keeping(places))
            }.value
            guard let self, !Task.isCancelled, self.searchedAll == query, let result else { return }
            let items = result.groups.map { group -> CodeSearchPanel.GroupItem in
                switch group.id {
                case .description:
                    return CodeSearchPanel.GroupItem(target: .description, name: self.manifest.module.name,
                                                     detail: L("Description"),
                                                     nameMark: self.searchModuleMark(), hits: group.hits)
                case .function(let index):
                    return CodeSearchPanel.GroupItem(
                        target: group.id, name: self.navigatorName(of: index),
                        mark: self.navigatorMark(of: index), group: self.groupName(ofFunction: index), hits: group.hits)
                case .node(let index):
                    // The text search reads the functions and the description only.
                    return CodeSearchPanel.GroupItem(target: group.id, name: Self.shownName(of: self.state.nodes.nodes[index]),
                                                     mark: self.nodeMark(of: index), group: self.groupName(ofNode: index),
                                                     hits: group.hits)
                }
            }
            self.searchPanel.show(items, truncated: result.isTruncated)
            self.paintFindMatches()
            self.searchAllTask = nil
            self.onSearchAllFinished?(query, !items.isEmpty)
        }
    }

    /// Which matches of a text of the code count when the search looks in
    /// the code or in its comments only: those outside the comments, or
    /// those in them. Nil — every one — when it looks in both.
    nonisolated static func keeping(_ places: CodeSearchPlaces)
        -> ((CodeSearchPanel.Target, String) -> ((Range<UInt64>) -> Bool)?)? {
        guard places.contains(.code) != places.contains(.comments) else { return nil }
        return { target, text in
            if case .description = target { return nil }
            return codeMatchFilter(places, in: text)
        }
    }

    /// Which matches in a text of C count for the places ticked: those
    /// outside its comments for the code alone, those in them for the
    /// comments alone, nil — every one — for both. A match is where it
    /// starts.
    nonisolated static func codeMatchFilter(_ places: CodeSearchPlaces, in text: String)
        -> ((Range<UInt64>) -> Bool)? {
        let comments = places.contains(.comments)
        guard places.contains(.code) != comments else { return nil }
        let ranges = CodeUsages.commentRanges(in: text as NSString)
        return { match in
            ranges.contains { NSLocationInRange(Int(match.lowerBound), $0) } == comments
        }
    }

    /// Opens a row of the tab: the function on its C, or the description,
    /// and — for an occurrence — the occurrence selected, scrolled to and
    /// flashed.
    func openSearchHit(_ target: CodeSearchPanel.Target, hit: TextSearchHit?) {
        let view: NSTextView
        var shift = 0
        switch target {
        case .description:
            showDescription(true)
            view = descriptionView.textView
        case .function(let index):
            if showsDescription { showDescription(false) }
            selectFunction(at: index)
            showDecompiledC(true)
            view = cTextView
            shift = cShift
        case .node(let index):
            if showsDescription { showDescription(false) }
            selectNode(index)
            showDecompiledC(true)
            view = cTextView
            shift = cShift
        }
        guard let hit else { return }
        // A usage in a function not read yet is marked once its C is in,
        // if the reader is still there and has opened no other row since.
        if case .function(let index) = target, model.isPending(index) {
            searchHitsOpened += 1
            let opened = searchHitsOpened
            whenRead([index], quietly: true) { [weak self] in
                guard let self, self.searchHitsOpened == opened, self.state.function == index,
                      self.state.node == nil, !self.showsDescription else { return }
                self.markSearchHit(target, hit: hit, in: self.cTextView, shift: self.cShift)
            }
            return
        }
        searchHitsOpened += 1
        markSearchHit(target, hit: hit, in: view, shift: shift)
    }

    /// Selects, scrolls to and flashes a row's occurrence in the text it lies in.
    private func markSearchHit(_ target: CodeSearchPanel.Target, hit: TextSearchHit, in view: NSTextView, shift: Int) {
        // A function compared with a revision shows the occurrence in the
        // current side of the comparison, where its line is.
        if case .function = target, showsRevisionDiff {
            let inC = NSRange(location: Int(hit.range.lowerBound), length: Int(hit.range.upperBound - hit.range.lowerBound))
            guard let shown = diffRange(ofC: inC) else { return }
            diffView.show(selecting: shown)
            diffView.flash(shown)
            showFindPlate(shown, in: diffView.textView)
            return
        }
        let range = NSRange(location: Int(hit.range.lowerBound) + shift,
                            length: Int(hit.range.upperBound - hit.range.lowerBound))
        guard NSMaxRange(range) <= (view.string as NSString).length else { return }
        view.setSelectedRange(range)
        view.scrollRangeToVisible(range)
        if view.window != nil { view.showFindIndicator(for: range) }
        showFindPlate(range, in: view)
    }

    /// The module's origin, as the navigator's head draws it before the
    /// name — the category's framed word — in the tab's size. Nil when the
    /// review has not placed the module.
    func searchModuleMark() -> NSImage? {
        ToolPanelOriginBadge.image(for: manifest.reading?.origin,
                                   pointSize: (CodePaneView.navigatorSize * 0.8).rounded())
    }

    // MARK: - Kept with the screen

    /// What the Search tab holds: the search it lists and where it looks —
    /// carried by a screen that moves to another container, and kept in the
    /// workspace. The search is run again when it is put back.
    public struct SearchTabState: Equatable, Sendable {
        public var query: TextQuery?
        public var places: CodeSearchPlaces

        public init(query: TextQuery?, places: CodeSearchPlaces) {
            self.query = query
            self.places = places
        }
    }

    /// The Search tab as it stands; nil while the lists are in front.
    public var searchTabState: SearchTabState? {
        guard showsSearchTab else { return nil }
        return SearchTabState(query: searchedAll, places: searchPanel.places)
    }

    /// Puts the Search tab back in front, with its places, and runs its search
    /// again: the result is the module's as it is now.
    public func restoreSearchTab(_ state: SearchTabState) {
        searchPanel.places = state.places
        guard let query = state.query, !query.text.isEmpty else { return showSearchTab(true) }
        searchAllFunctions(query)
        onSearchRestored?(query)
    }

    /// The description arrived, or changed, while a search stands: it is
    /// searched again so the description's occurrences are in the result.
    func searchDescriptionAgainIfChanged(_ markdown: String?) {
        guard let query = searchedAll, searchPanel.places.contains(.description) else { return }
        let text = descriptionView.hasDescription ? descriptionView.textView.string : nil
        guard text != searchedDescription else { return }
        startSearchAll(query)
    }

    // MARK: - For tests


    /// The tab's tree: each group's name — a function's, or the module's for
    /// the description — and its occurrences' lines.
    public var searchResultsForTests: [(function: String, lines: [String])] {
        searchPanel.items.map { ($0.name, $0.children.map(\.hit.lineText)) }
    }

    /// What the tab says over its tree.
    public var searchSummaryForTests: String { searchPanel.summaryLabel.stringValue }

    /// Whether a search of every function is still running.
    public var isSearchingAllForTests: Bool { searchAllTask != nil }

    /// The places the tab looks in, ticked as the reader would tick them.
    public func setSearchPlacesForTests(_ places: CodeSearchPlaces) {
        searchPanel.places = places
        searchPanel.onPlacesChanged?(places)
    }

    /// Chooses the row at `row` of the tree, as a click would.
    public func chooseSearchRowForTests(_ row: Int) { searchPanel.choose(row: row) }
}
