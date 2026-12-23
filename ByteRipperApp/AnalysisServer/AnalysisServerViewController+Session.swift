import ByteRipperCore
import CodeAnalysis
import Foundation
import ToolModuleKit
import Workspace

/// The tab's panels in the session (`Design/FRAGMENT_PANELS_PLAN.md`, DK11):
/// each is written as its module's SHA-256, its code screen and its marks, and
/// its bytes are read again from the analysis store.
extension AnalysisServerViewController {
    /// The panels as they stand, in the dock's order, then those still waiting
    /// for the server. Nil for a tab with none.
    func sessionPanels() -> [CatalogPanelState]? {
        // A panel closed, or moved to a tab of its own, is not kept alive here.
        let docked = fragments.dock.panels.compactMap { fragments.pane($0) }
        shownAsBytes.removeAll { held in !docked.contains { $0 === held.pane } }
        var states: [CatalogPanelState] = []
        for id in fragments.dock.panels {
            guard let content = fragments.content(id), content.pane.origin == nil else { continue }
            let marks = (content.pane.bookmarks?.bookmarks ?? []).map { BookmarkState(row: $0.row, name: $0.name) }
            var state: CatalogPanelState
            if let code = content.code {
                guard let written = CodeScreenState(code) else { continue }
                state = CatalogPanelState(module: code.manifest.module.sha256.hex, code: written)
            } else if let held = shownAsBytes.first(where: { $0.pane === content.pane }) {
                state = held.state
            } else {
                continue
            }
            state.bookmarks = marks
            state.isRaised = fragments.expanded == id
            states.append(state)
        }
        let isUp = fragments.expanded != nil
        for waiting in waitingPanels where !states.contains(where: { $0.module == waiting.module }) {
            var state = waiting
            if isUp { state.isRaised = false }
            states.append(state)
        }
        return states.isEmpty ? nil : states
    }

    /// Brings the session's panels back. One at hand on this Mac comes back as
    /// it was, up or as a pill; one that is not waits for the server and then
    /// comes as a pill, not over what the reader is doing.
    func restorePanels(_ states: [CatalogPanelState]) {
        loadViewIfNeeded()
        waitingPanels += states.filter { state in !waitingPanels.contains { $0.module == state.module } }
        openWaitingPanels(asTheyWere: true)
    }

    /// Tries what is waiting, again whenever the server answers.
    func openWaitingPanels(asTheyWere: Bool = false) {
        guard !waitingPanels.isEmpty else { return }
        guard panelsReading == nil else {
            panelsAskedAgain = true
            return
        }
        panelsReading = Task { [weak self] in
            for state in self?.waitingPanels ?? [] {
                // Before the read: one that failed while still connecting
                // says nothing of what the server keeps.
                let answered = self?.storeHasAnswered ?? false
                let read = await Self.read(state)
                guard !Task.isCancelled, let self else { return }
                self.open(state, read: read, answered: answered && self.storeHasAnswered, asItWas: asTheyWere)
            }
            guard !Task.isCancelled, let self else { return }
            self.panelsReading = nil
            guard self.panelsAskedAgain else { return }
            self.panelsAskedAgain = false
            self.openWaitingPanels()
        }
    }

    /// The tab is closing: nothing is waited for any more.
    func dropWaitingPanels() {
        panelsReading?.cancel()
        panelsReading = nil
        panelsAskedAgain = false
        waitingPanels = []
        shownAsBytes = []
    }

    private enum PanelRead {
        case notAtHand
        /// `wasHere`: the bytes were on this Mac, not fetched just now.
        case read(bytes: Data, screen: Result<CodeScreen, CodeRestoreFailure>, wasHere: Bool)
    }

    private static func read(_ state: CatalogPanelState) async -> PanelRead {
        guard let module = SHA256Digest(hex: state.module) else { return .notAtHand }
        let root = CodeAnalysisStore.root
        let found = await Task.detached(priority: .userInitiated) { () -> (bytes: Data, wasHere: Bool)? in
            guard let store = try? ContentStore(root: root, create: false) else { return nil }
            let wasHere = store.hasObject(module)
            guard let bytes = try? store.object(module), SHA256Digest(data: bytes) == module else { return nil }
            return (bytes, wasHere)
        }.value
        guard let found else { return .notAtHand }
        return .read(bytes: found.bytes, screen: await state.code.screen(bytes: [UInt8](found.bytes)),
                     wasHere: found.wasHere)
    }

    private func open(_ state: CatalogPanelState, read: PanelRead, answered: Bool, asItWas: Bool) {
        guard waitingPanels.contains(where: { $0.module == state.module }) else { return }
        // Opened by the reader meanwhile: that panel is the one.
        if let module = SHA256Digest(hex: state.module), fragments.codePanel(module: module, over: nil) != nil {
            waitingPanels.removeAll { $0.module == state.module }
            return
        }
        guard case .read(let bytes, let result, let wasHere) = read else { return }
        let screen: CodeScreen?
        switch result {
        case .success(let read):
            screen = read
        case .failure(let failure):
            // Gone only when whoever keeps the analyses has answered.
            guard !failure.mayComeBack, answered else { return }
            screen = nil
        }
        waitingPanels.removeAll { $0.module == state.module }
        let marks = state.bookmarks.restorable(withinLargest: UInt64(bytes.count)).map {
            Bookmark(row: BookmarkStore.row(containing: $0.row), name: $0.name)
        }
        let raising = asItWas && wasHere && state.isRaised && fragments.expanded == nil
        guard let id = fragments.reopen(module: bytes, named: state.moduleName ?? state.module, screen: screen,
                                        marks: marks, raising: raising) else { return }
        if screen == nil, let pane = fragments.pane(id) { shownAsBytes.append((pane, state)) }
    }
}

private extension CatalogPanelState {
    /// The module's name, as the manifest the screen was drawn from has it.
    var moduleName: String? {
        let manifest = code.manifest.data(using: .utf8)
            .flatMap { try? JSONDecoder().decode(AnalysisManifest.self, from: $0) }
        return manifest.flatMap { $0.module.name.isEmpty ? nil : $0.module.name }
    }
}
