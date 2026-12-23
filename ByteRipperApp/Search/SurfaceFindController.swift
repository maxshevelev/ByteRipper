import AppKit
import Analytics
import ByteRipperCore
import CodeView
import Find
import Localization
import ToolModuleKit

/// The search status bar operation is what a `FindIndexer` shows while it
/// scans: its progress, and its (×).
extension BackgroundOperation: FindActivity {}

/// One surface's Find bar and what its searches do on screen (§11).
///
/// Every surface has one — the tab's, over its panes, and each fragment panel's,
/// over its dump — and each searches only its own panes: the tab's active pane,
/// or the panel's part. The search itself — the pass, the index, the steps — is
/// the searched pane's `FindIndexer`; what is here is the bar, and what an
/// answer does on screen: the selection, the reveal, the plate, the results
/// panel, where the keyboard goes.
///
/// `MainViewController` only delivers the commands — ⌘F, ⌘G, ⌘E, Esc, the
/// toolbar's Find — to the surface in front.
@MainActor final class SurfaceFindController {
    /// The bar, across the top of the surface's content when shown.
    let bar = FindBarView()

    private weak var surface: DocumentSurface?
    private weak var host: (any SurfaceHost)?

    /// The pane a search goes to: the tab's active pane, or the panel's part.
    var searchedPane: () -> PaneViewModel? = { nil }

    /// The code pane the surface shows, when it shows one (#41): the bar then
    /// stands over its code and searches the text on screen, not the dump.
    var searchedCode: () -> CodePaneView? = { nil }

    init(surface: DocumentSurface, host: (any SurfaceHost)?) {
        self.surface = surface
        self.host = host
        bar.isHidden = true
        wireBar()
    }

    private func wireBar() {
        bar.onSearch = { [weak self] request, direction in
            self?.returnsFocusTo = nil
            self?.runSearch(request, direction: direction)
        }
        bar.onSearchAll = { [weak self] request in self?.toggleSearchResults(request) }
        bar.onError = { [weak self] message in self?.showFindMessage(message) }
        bar.onClose = { [weak self] in self?.hide() }
        // A pattern being typed describes no search yet, so the one that was
        // running stops being shown — count and greys together (§11). Its set
        // stays: the file has not moved under it, so a results panel listing it
        // is still telling the truth, until the next search replaces it.
        bar.onPatternEdited = { [weak self] in
            guard let self else { return }
            if let code = self.searchedCode() { code.finder.endHighlighting() } else {
                self.searchedPane()?.endMatchHighlighting()
            }
        }
        // Keeping a pattern needs the one thing the bar has not got — a name —
        // so the bar hands over what the field describes and a sheet asks for
        // the rest (§11).
        bar.onAddToFavorites = { [weak self] entry in self?.host?.askToKeepPattern(entry) }
        bar.onManageFavorites = {
            (NSApp.delegate as? AppDelegate)?.showFavoritePatternSettings()
        }
    }

    // MARK: - The bar

    var isShown: Bool { !bar.isHidden && bar.superview != nil }

    /// ⌘F (§11). On a bar that is already open it focuses the field and
    /// selects what is in it — it does **not** prefill.
    ///
    /// Prefilling from the history belongs to *opening* the bar. Doing it on
    /// every ⌘F threw away the pattern the user had come back to fix: a search
    /// that found nothing records nothing, so "the last search" was an older,
    /// successful one, and it replaced what was in the field.
    func show() {
        guard let surface else { return }
        let wasShown = isShown
        let profileChanged = place(on: surface)
        // The bar lives in the hierarchy between shows, hidden. A layer colour
        // is resolved when it is assigned, and what reaches a view that nobody
        // is drawing is not something to rely on — so the bar re-resolves its
        // own as it appears.
        bar.refreshThemeColors()
        sync()
        surface.view.layoutSubtreeIfNeeded()
        if wasShown, !profileChanged {
            bar.focusForEditing()
        } else {
            bar.prepareForShow()
        }
    }

    /// Puts the bar where the surface's content wants it: over the code of a
    /// code pane, reading text (#41); across the top of the panes otherwise,
    /// reading bytes. Returns whether that changed what the bar reads.
    @discardableResult
    private func place(on surface: DocumentSurface) -> Bool {
        let before = bar.profile
        if let code = searchedCode() {
            surface.hideFindBar()
            bar.profile = .code
            if shownIn !== code { shownIn?.hideFindBar() }
            code.showFindBar(bar)
            attachCodeSearch()
            code.onFindChanged = { [weak self, weak code] in
                guard let self, let code, self.searchedCode() === code else { return }
                self.sync()
            }
            shownIn = code
        } else {
            shownIn?.hideFindBar()
            shownIn = nil
            bar.profile = .hexDump
            surface.showFindBar(bar)
        }
        return bar.profile != before
    }

    /// The code pane the bar stands in now, if any.
    private weak var shownIn: CodePaneView?

    /// The surface's content was replaced — the tab became a code screen, or
    /// stopped being one. An open bar follows to where it now belongs.
    func contentChanged() {
        attachCodeSearch()
        guard let surface else { return }
        guard isShown else {
            if let shownIn, shownIn !== searchedCode() {
                shownIn.hideFindBar()
                self.shownIn = nil
            }
            return
        }
        let changed = place(on: surface)
        sync()
        if changed { bar.prepareForShow() }
    }

    /// Done, Esc: the bar goes, and so does every search's showing on this
    /// surface. The sets survive, so an open results panel goes on listing the
    /// search that was actually run (§11).
    func hide() {
        host?.notices.dismiss()
        surface?.hideFindBar()
        if let code = shownIn {
            code.hideFindBar()
            shownIn = nil
            bar.isHidden = true
            code.focusFoundText()
            return
        }
        bar.isHidden = true
        for pane in surface?.panesInMapOrder() ?? [] {
            pane.finder.cancel()
            pane.endMatchHighlighting()
        }
        if let pane = searchedPane() { host?.filePaneView(for: pane)?.focusHexView() }
    }

    /// The toolbar's Find button: a switch, so pressing it again is Done.
    func toggle() {
        if isShown { hide() } else { show() }
    }

    /// Puts the bar in the hierarchy, hidden: it lives there between shows.
    func park() {
        surface?.showFindBar(bar)
        surface?.hideFindBar()
        attachCodeSearch()
    }

    /// ⌘E: the selection becomes the pattern.
    func stage(_ pattern: SelectionFindPattern) {
        bar.stage(pattern)
    }

    /// Whether the bar matches case — open or closed, the surface's own rule,
    /// kept in the workspace and inherited by a panel taken out of it.
    var caseSensitive: Bool {
        get { bar.query.caseRule }
        set { bar.query.caseRule = newValue }
    }

    /// The pattern of an open bar, for the workspace.
    var openPattern: (text: String, encoding: SearchEncoding)? {
        isShown ? (bar.query.text, bar.query.currentEncoding()) : nil
    }

    /// Opens the bar on `text`, read as `encoding` — a restored workspace's
    /// bar. Runs no search: the highlights come back when the person searches
    /// again.
    func reopen(text: String, encoding: SearchEncoding) {
        show()
        bar.query.select(encoding)
        bar.query.text = text
    }

    /// Hands the bar the searched pane's session: "3 of 128", "Not found", or
    /// nothing at all, and whether its results panel is up (§11). Every
    /// reading is derived on the spot rather than remembered.
    func sync() {
        if let code = shownIn {
            bar.apply(FindBarView.PaneContext(
                count: FindCount.reading(of: code.finder.highlightedMatches,
                                         current: code.finder.currentIndex),
                resultsShown: false))
            return
        }
        guard let pane = searchedPane() else { return }
        bar.apply(FindBarView.PaneContext(
            count: FindCount.reading(of: pane.highlightedMatchSet, current: pane.currentMatchIndex),
            resultsShown: host?.filePaneView(for: pane)?.searchResultsPanelVisible == true))
    }

    /// Something about how a search on this surface *looks* changed: the
    /// count is re-read and the surface's map re-marked. Skipped for the map
    /// while its panel is closed: it paints nothing.
    func appearanceChanged() {
        sync()
        guard let surface, surface.minimapPanelVisible else { return }
        surface.minimapView.invalidateCells()
        surface.minimap.scheduleMatchSync()
    }

    /// Stops every search on this surface: its panes are being rebuilt.
    func cancelAll() {
        for pane in surface?.panesInMapOrder() ?? [] { pane.finder.cancel() }
        shownIn?.finder.cancel()
    }

    // MARK: - Find Next and Find Previous

    /// ⌘G / ⇧⌘G: the next match of what the bar holds — or of the find
    /// pasteboard's string, when another search put a new one there. A closed
    /// bar opens, so what is being looked for is on screen, and the keyboard
    /// stays where it was.
    func findAgain(_ direction: SearchDirection, window: NSWindow?) {
        // A reader who pressed ⌘G in the dump goes on reading the dump: the
        // search hands the keyboard back there, not to the field that opening
        // the bar focused. Pressed in the field, it stays in the field.
        let responder = window?.firstResponder
        let inBar = (responder as? NSView)?.isDescendant(of: bar) ?? false
        if !isShown { show() }
        guard let request = bar.requestForFindAgain() else { return }
        returnsFocusTo = inBar ? nil : responder
        runSearch(request, direction: direction)
        if let responder = returnsFocusTo { window?.makeFirstResponder(responder) }
    }

    /// Where the keyboard goes once a ⌘G's search has landed: where it was when
    /// the key was pressed. Nil for a search from the bar, which leaves it in
    /// the field.
    private var returnsFocusTo: NSResponder?

    // MARK: - Searching

    /// A press of Return or ‹ › (§11): a step through the search already in
    /// hand, or a new search.
    private func runSearch(_ request: FindBarView.Request, direction: SearchDirection) {
        if case .text(let text, let caseSensitive, let wholeWord) = request {
            guard let code = shownIn else { return }
            Analytics.shared.record(.findUsed(kind: .code))
            runCodeSearch(TextQuery(text: text, caseSensitive: caseSensitive, wholeWord: wholeWord),
                          direction: direction, in: code)
            return
        }
        guard let pane = searchedPane(), pane.isOpen, let attempts = attempts(for: request) else { return }
        // A search already running here is stepped rather than started again —
        // including the one a Smart Search settled on, whose attempt is
        // usually not the first (the popup names it).
        if steppable(attempts, of: request)
            .contains(where: { pane.hasMatches(for: $0.pattern, folding: $0.folding) }),
           pane.finder.passInFlight == nil {
            Analytics.shared.record(.findStep(direction: direction == .forward ? .next : .previous))
            step(direction, in: pane)
            return
        }
        // A new search, not a step.
        pass(attempts, direction: direction, goal: .showTheMatch, in: pane,
             settled: countNewSearch(request, attempts))
    }

    /// Which of the attempts a press may *step* through rather than scan for:
    /// all of them, or — where the user has named an encoding — only that one.
    ///
    /// Switching the popup to UTF-16 while standing on an ASCII match means
    /// "find this as UTF-16", not "the next ASCII one" (§11).
    private func steppable(_ attempts: [SmartSearch.Attempt],
                           of request: FindBarView.Request) -> [SmartSearch.Attempt] {
        guard case .smart(_, _, let preferred) = request, let preferred,
              let first = attempts.first, first.encoding == preferred else {
            return attempts
        }
        return [first]
    }

    /// What the field is asking for, as things to look for: one attempt for a
    /// chosen encoding, Smart Search's list otherwise (§11). Nil when there is
    /// nothing to look for at all, which the bar reports where the count goes.
    private func attempts(for request: FindBarView.Request) -> [SmartSearch.Attempt]? {
        switch request {
        case .pattern(let pattern, let folding):
            return [SmartSearch.Attempt(pattern: pattern, folding: folding,
                                        encodings: [pattern.encoding])]
        case .smart(let text, let caseSensitive, let preferred):
            let attempts = SmartSearch.attempts(for: text, caseSensitive: caseSensitive,
                                                preferring: preferred)
            guard !attempts.isEmpty else {
                bar.reportNoUsablePattern()
                return nil
            }
            return attempts
        case .text:
            // The code panel's search (#41) is not the dump's.
            return nil
        }
    }

    /// Counts a new search from the bar — its kind, never its text. A search
    /// of bytes is counted at once; Smart Search once it knows what the text
    /// was taken as and where it was found, by the closure returned, which
    /// the pass calls as it settles.
    private func countNewSearch(_ request: FindBarView.Request,
                                _ attempts: [SmartSearch.Attempt]) -> ((SearchEncoding?) -> Void)? {
        if case .pattern(let pattern, _) = request {
            Analytics.shared.record(.findUsed(kind: .pattern, masked: pattern.hasHoles))
            return nil
        }
        return { found in
            Analytics.shared.record(.findUsed(
                kind: .smart, smartAs: Self.smartAs(found ?? attempts.first?.encoding),
                encoding: found.map(Self.foundEncoding) ?? AnalyticsEvent.FoundEncoding.none))
        }
    }

    /// What Smart Search took its text as, by the encoding of its attempt.
    static func smartAs(_ encoding: SearchEncoding?) -> AnalyticsEvent.SmartAs {
        switch encoding {
        case .hex?: return .hex
        case .guid?: return .guid
        default: return .text
        }
    }

    static func foundEncoding(_ encoding: SearchEncoding) -> AnalyticsEvent.FoundEncoding {
        switch encoding {
        case .hex: return .hex
        case .guid: return .guid
        case .ascii: return .ascii
        case .utf8: return .utf8
        case .utf16LE: return .utf16le
        case .utf16BE: return .utf16be
        }
    }

    /// What a pass does once it knows which encoding to use.
    private enum Goal {
        /// A press of Enter or ‹ ›: put the user on the match.
        case showTheMatch
        /// A press of the results button: list them, and leave the caret alone.
        case listTheMatches
    }

    /// Readies `pane`'s search: its bytes, and the status bar its scans show in.
    private func prepare(_ pane: PaneViewModel) {
        pane.prepareFinder(chunkSize: MainViewController.searchChunkSize)
        pane.finder.beginActivity = { [weak self, weak pane] cancel in
            let operation = BackgroundOperation(name: L("Searching…")) { cancel() }
            if let pane { self?.host?.filePaneView(for: pane)?.beginOperation(operation) }
            return operation
        }
        pane.finder.onFoundSomething = { [weak self] query in
            // An index that turned up matches is a search that found something,
            // so it is remembered — the results button's own case, where no
            // pass ran to say so (§11).
            self?.bar.recordFoundSearch(encoding: query.pattern.encoding)
        }
    }

    /// The candidates in turn until one finds something; then the search is
    /// that one's (§11).
    /// `settled` hears the encoding of the attempt that found something, or
    /// nil when none did.
    private func pass(_ attempts: [SmartSearch.Attempt], direction: SearchDirection,
                      goal: Goal, in pane: PaneViewModel,
                      settled: ((SearchEncoding?) -> Void)? = nil) {
        // Whatever a plate is saying is about the search before this one.
        host?.notices.dismiss()
        prepare(pane)
        let anchor = searchAnchor(in: pane, direction: direction,
                                  matchLength: attempts.map(\.pattern.bytes.count).max() ?? 1)
        // Started here, not inside the task: the search in hand is this one
        // from the press on, so a second press finds it under way.
        pane.finder.start(attempts.map(\.query), from: anchor, direction: direction,
                          landing: goal == .showTheMatch) { [weak self] outcome in
            guard let self, pane.isOpen else { return }
            switch outcome {
            case .found(let index, _, let range, let wrapped):
                settled?(attempts[index].encoding)
                self.adopt(attempts[index], foundAt: range, wrapped: wrapped,
                           direction: direction, goal: goal, in: pane)
            case .nothing:
                settled?(nil)
                self.reportNothingFound(attempts, goal: goal, in: pane)
            case .cancelled, .alreadyRunning:
                break
            }
        }
    }

    /// Where a search starts from: the caret, or the selection (§11). Find
    /// Previous is the last match starting before the selection's start
    /// (`ByteFindContent`, `MatchSet.index(before:)`).
    ///
    /// Find Next depends on what is selected. A selection no longer than a
    /// match — the match the reader stands on — is passed by one byte, not by
    /// its length: matches overlap (#33), and the next one can begin inside
    /// it, so `FF FF` over a run of 0xFF is found a byte at a time. A longer
    /// selection is a stretch the reader marked, and the search goes on after
    /// it, as it always did. `matchLength` is the longest match the search
    /// can make.
    private func searchAnchor(in pane: PaneViewModel, direction: SearchDirection,
                              matchLength: Int) -> UInt64 {
        let selection = pane.hexSelection()
        guard !selection.isEmpty else { return pane.caretOffset }
        guard direction == .forward else { return selection.start }
        return selection.end - selection.start <= UInt64(max(matchLength, 1))
            ? selection.start + 1 : selection.end
    }

    /// The attempt that found something is *the* search: the bar's popup says
    /// which encoding it was, and the search goes into the history (§11).
    private func adopt(_ attempt: SmartSearch.Attempt, foundAt range: Range<UInt64>,
                       wrapped: Bool, direction: SearchDirection, goal: Goal,
                       in pane: PaneViewModel) {
        bar.adopt(encoding: attempt.encoding)
        bar.recordFoundSearch(encoding: attempt.encoding)
        switch goal {
        case .showTheMatch:
            show(match: range, in: pane)
            if wrapped { host?.showWrapNotice(direction: direction) }
        case .listTheMatches:
            // The results button is not a Find Next: the caret stays where it
            // is, and the panel opens on the index as it fills (§11).
            presentSearchResults(for: pane)
        }
        handOffFocus(from: pane)
    }

    /// A pass where every attempt came back empty (§11). Where there was a
    /// choice of encodings, a plate says which ones were tried.
    private func reportNothingFound(_ attempts: [SmartSearch.Attempt], goal: Goal,
                                    in pane: PaneViewModel) {
        // The button opens the panel whatever the search has to say — here,
        // that nothing came back.
        if goal == .listTheMatches { presentSearchResults(for: pane) }
        if attempts.count > 1 {
            host?.showNotice(symbol: "wand.and.sparkles",
                             lines: [L("Smart search.")]
                                 + attempts.map { L("%1$@ — no results.", $0.label) })
        }
        handOffFocus(from: pane)
    }

    /// The next or previous match of the search in hand (§11): from the index
    /// where it can answer, by one scan where it cannot.
    private func step(_ direction: SearchDirection, in pane: PaneViewModel) {
        prepare(pane)
        let anchor = searchAnchor(in: pane, direction: direction,
                                  matchLength: pane.highlightedMatchSet?.matchLength ?? 1)
        // The index answers at once wherever it can: the press lands before it
        // returns, and a run of ⌘G never queues behind itself.
        if let step = pane.finder.indexedStep(direction, from: anchor) {
            land(on: step.range, wrapped: step.wrapped, direction: direction, in: pane)
            return
        }
        Task { [weak self] in
            let outcome = await pane.finder.step(direction, from: anchor)
            guard let self, pane.isOpen else { return }
            switch outcome {
            case .indexed(let step):
                self.land(on: step.range, wrapped: step.wrapped, direction: direction, in: pane)
            case .scanned(let range, let wrapped):
                self.land(on: range, wrapped: wrapped, direction: direction, in: pane)
            case .notFound:
                self.showFindMessage(L("Not found."))
            case .nothing, .cancelled:
                break
            }
        }
    }

    /// Puts the user on a match a step found, and says so when it wrapped.
    private func land(on range: Range<UInt64>, wrapped: Bool, direction: SearchDirection,
                      in pane: PaneViewModel) {
        show(match: range, in: pane)
        // Said after the move, not instead of it: the plate is the answer and
        // this is the footnote (§11).
        if wrapped { host?.showWrapNotice(direction: direction) }
        handOffFocus(from: pane)
    }

    /// Puts the user on a match: selected, revealed, and under the plate — the
    /// answer looks the same whether or not the index behind it exists yet
    /// (§11).
    private func show(match range: Range<UInt64>, in pane: PaneViewModel) {
        host?.recordJump(in: pane, byTool: false, top: nil)
        pane.select(range: range)
        // The search keeps its match: selecting it is the reader arriving
        // there, not leaving it.
        pane.highlightMatches(onMatch: range)
        let view = host?.filePaneView(for: pane)
        // A match already on screen moves the highlight, not the page; one off
        // screen is centred (§10.4).
        // Glided to, so the rows show which way the match lay.
        HexView.gliding { view?.revealSelectionCenteredIfNeeded() }
        // The pop answers the key press — including when a lone match wraps
        // onto itself. Asked for *after* the reveal; while the rows still
        // glide, the hex view holds it until they stand on the match.
        view?.bounceFindIndicator()
    }

    /// A search launched from the bar leaves focus in the pattern field so a
    /// subsequent Enter re-searches; a ⌘G hands it back to where it was; with
    /// the bar hidden it goes to the dump.
    private func handOffFocus(from pane: PaneViewModel) {
        if let responder = returnsFocusTo {
            returnsFocusTo = nil
            bar.window?.makeFirstResponder(responder)
        } else if !isShown {
            host?.filePaneView(for: pane)?.focusHexView()
        } else {
            bar.focusPatternField()
        }
    }

    private func showFindMessage(_ message: String) {
        NSSound.beep()
        if let pane = searchedPane() { host?.filePaneView(for: pane)?.showTransientMessage(message) }
    }

    // MARK: - The results panel

    /// The bar's results button (§11): shows or hides the searched pane's
    /// results panel. When the field holds a pattern nothing has looked for
    /// yet, the search starts here and the panel opens on it.
    private func toggleSearchResults(_ request: FindBarView.Request) {
        guard let pane = searchedPane(), pane.isOpen,
              let paneView = host?.filePaneView(for: pane) else { return }
        if paneView.searchResultsPanelVisible {
            paneView.hideSearchResults()
            sync()
            return
        }
        guard let attempts = attempts(for: request) else { return }
        // The same rule as a press of ‹ ›: a named encoding is what to list,
        // even where another one's index is the one already in hand (§11).
        if steppable(attempts, of: request)
            .contains(where: { pane.hasMatches(for: $0.pattern, folding: $0.folding) }) {
            presentSearchResults(for: pane)
            return
        }
        guard attempts.count > 1 else {
            // One thing to look for needs no scan to pick it: the index itself
            // finds every occurrence, and the panel fills as it does.
            host?.notices.dismiss()
            prepare(pane)
            // A new search all the same: counted with the one encoding it
            // can be in.
            countNewSearch(request, attempts)?(attempts[0].encoding)
            pane.finder.index(attempts[0].query)
            bar.adopt(encoding: attempts[0].encoding)
            presentSearchResults(for: pane)
            return
        }
        // Which encoding to list is the same question Smart Search answers for
        // a jump, so it is answered the same way (§11).
        pass(attempts, direction: .forward, goal: .listTheMatches, in: pane,
             settled: countNewSearch(request, attempts))
    }

    /// Opens the pane's results panel on its current set (§11). It opens
    /// whatever the search has to say: one still running fills as the index
    /// does, and one that found nothing says so where the rows would be.
    private func presentSearchResults(for pane: PaneViewModel) {
        guard let paneView = host?.filePaneView(for: pane), pane.matchSet != nil else { return }
        if !paneView.searchResultsPanelVisible { Analytics.shared.record(.searchResults(action: .shown)) }
        paneView.showSearchResults()
        sync()
    }

    // MARK: - Searching the code (#41)

    /// A press of Return, ‹ › or ⌘G over a code pane: a step through the
    /// search in hand, or a new search of the text on screen — the C of the
    /// function, or the description while it is open.
    private func runCodeSearch(_ query: TextQuery, direction: SearchDirection, in code: CodePaneView) {
        guard !query.text.isEmpty else { return }
        // One pattern for the function and for every function (#41).
        navigatorQuery.text = query.text
        host?.notices.dismiss()
        code.prepareForFind()
        let finder = code.finder
        let anchor = code.findAnchor(direction)
        if finder.hasMatches(for: query), finder.passInFlight == nil {
            if let step = finder.indexedStep(direction, from: anchor) {
                land(onCode: step.range, wrapped: step.wrapped, direction: direction, in: code)
                return
            }
            Task { [weak self, weak code] in
                let outcome = await finder.step(direction, from: anchor)
                guard let self, let code else { return }
                switch outcome {
                case .indexed(let step):
                    self.land(onCode: step.range, wrapped: step.wrapped, direction: direction, in: code)
                case .scanned(let range, let wrapped):
                    self.land(onCode: range, wrapped: wrapped, direction: direction, in: code)
                case .notFound:
                    NSSound.beep()
                    code.dropSelectedFindMatch()
                    self.handOffFocus(fromCode: code)
                case .nothing, .cancelled:
                    break
                }
            }
            return
        }
        finder.onFoundSomething = { [weak self] _ in self?.bar.query.recordFoundCodeSearch() }
        finder.start([query], from: anchor, direction: direction) { [weak self, weak code] outcome in
            guard let self, let code else { return }
            switch outcome {
            case .found(_, _, let range, let wrapped):
                self.bar.query.recordFoundCodeSearch()
                self.land(onCode: range, wrapped: wrapped, direction: direction, in: code)
            case .nothing:
                // The count says Not Found; the beep says the press was heard.
                NSSound.beep()
                code.dropSelectedFindMatch()
                self.sync()
                self.handOffFocus(fromCode: code)
            case .cancelled, .alreadyRunning:
                break
            }
        }
    }

    /// Puts the reader on a match in the code, and says so when it wrapped —
    /// as in the dump.
    private func land(onCode range: Range<UInt64>, wrapped: Bool, direction: SearchDirection,
                      in code: CodePaneView) {
        code.showFindMatch(range)
        sync()
        if wrapped { host?.showWrapNotice(direction: direction) }
        handOffFocus(fromCode: code)
    }

    /// A search from the bar leaves the keyboard in the field; a ⌘G hands it
    /// back to where it was.
    private func handOffFocus(fromCode code: CodePaneView) {
        if let responder = returnsFocusTo {
            returnsFocusTo = nil
            bar.window?.makeFirstResponder(responder)
        } else if isShown {
            bar.focusPatternField()
        } else {
            code.focusFoundText()
        }
    }

    /// ⌘E over a code pane: the text selected in the C or the description
    /// becomes the pattern. False when the code has nothing selected.
    func stageCodeSelection() -> Bool {
        guard let code = searchedCode(), let text = code.findSelection else { return false }
        bar.stage(SelectionFindPattern(text: text, encoding: .utf8))
        return true
    }

    // MARK: - Searching every function (#41)

    /// The Search tab's query controls: the code bar's field, case rule,
    /// whole-word rule and recent queries, in the navigator.
    private(set) lazy var navigatorQuery: PatternQueryControls = {
        let controls = PatternQueryControls()
        controls.profile = .code
        controls.onSubmit = { [weak self] in self?.searchAllFunctions(recording: true) }
        controls.onPicked = { [weak self] in self?.searchAllFunctions(recording: false) }
        controls.onError = { _ in NSSound.beep() }
        return controls
    }()

    /// The row the Search tab shows the controls in.
    private lazy var navigatorQueryRow: NSView = {
        let controls = navigatorQuery
        let row = NSStackView(views: controls.views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        for control in controls.views where control !== controls.patternField {
            control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            control.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        }
        controls.patternField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        controls.patternField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        controls.patternField.placeholderString = L("Find")
        controls.reloadStandingChoices()
        return row
    }()

    /// The code pane whose Search tab holds the controls.
    private weak var searchTabPane: CodePaneView?

    /// Gives the code pane the surface shows the Search tab's controls — one
    /// set per surface, moved to a pane that replaced the last.
    private func attachCodeSearch() {
        guard let code = searchedCode(), code !== searchTabPane else { return }
        code.setSearchQueryView(navigatorQueryRow)
        code.onSearchAllFinished = { [weak self] _, found in
            if found { self?.navigatorQuery.recordFoundCodeSearch() }
        }
        // A screen that comes back with its Search tab — moved, or from the
        // workspace — shows the search the tab lists, before this or after.
        code.onSearchRestored = { [weak self] query in self?.showInSearchTabField(query) }
        if code.showsSearchTab, let query = code.searchedAll { showInSearchTabField(query) }
        searchTabPane = code
    }

    private func showInSearchTabField(_ query: TextQuery) {
        navigatorQuery.text = query.text
        navigatorQuery.caseRule = query.caseSensitive
        navigatorQuery.wholeWordRule = query.wholeWord
    }

    /// Return in the Search tab's field, or a recent query picked.
    private func searchAllFunctions(recording: Bool) {
        guard let code = searchedCode(),
              case .text(let text, let caseSensitive, let wholeWord) = navigatorQuery.searchRequest()
        else { return }
        // The find string: the bar over the code, and every other field on
        // screen, take it from there (`FindPasteboard`).
        navigatorQuery.noteSearchStarted(recording: recording)
        code.searchAllFunctions(TextQuery(text: text, caseSensitive: caseSensitive, wholeWord: wholeWord))
    }

    /// ⌘⇧F: the Search tab in front, its field holding the pattern — the
    /// selected C, else the find string when it is new to the field (a search
    /// elsewhere, ⌘E, another app), else what the open bar over the code
    /// holds, else what it held, else the last code search — ready to type
    /// over.
    func showSearchInFunctions(window: NSWindow?) {
        guard let code = searchedCode() else { return }
        attachCodeSearch()
        // A search of the module starts from the field: usages on show give way.
        code.endUsages()
        code.showSearchTab(true)
        if let selected = code.findSelection, !selected.contains("\n"), !code.selectionIsFindMatch {
            navigatorQuery.text = selected
        } else if navigatorQuery.adoptFindPasteboard() {
            // A search elsewhere, ⌘E, or another app.
        } else if isShown, !bar.query.text.isEmpty {
            navigatorQuery.text = bar.query.text
        } else if navigatorQuery.text.isEmpty {
            navigatorQuery.text = FindPasteboard.string ?? CodeFindHistoryStore.mostRecent?.pattern ?? ""
        }
        window?.makeFirstResponder(navigatorQuery.patternField)
        navigatorQuery.patternField.currentEditor()?.selectAll(nil)
    }
}
