import Foundation
import Workspace

/// What a restore could not open, carried in every workspace written after
/// it (`Workspace.unopened`), so one tab that did not come back does not
/// take anything out of the saved workspace: the next launch tries it again,
/// until the person forgets it.
///
/// A pane id means something only inside one snapshot, and every snapshot
/// names the open panes anew. So the carried panes get ids of their own,
/// `u1`, `u2`, … — never one an open pane gets — and a carried part whose
/// parent did open names that pane as the snapshot names it; once that
/// pane is closed, it names nothing, and the next launch opens the part
/// from its own bytes if it has them.
@MainActor final class WorkspaceCarry {
    private(set) var tabs: [TabState]
    /// The open pane a carried part's parent came back as, by the id the
    /// part names it by.
    private var parents: [String: WeakPane] = [:]

    private struct WeakPane {
        weak var pane: PaneViewModel?
    }

    /// The id a parent that is no longer open is named by: no pane has it.
    static let gone = "gone"

    /// `unopened` as the restorer left it; `restored`, the panes that did
    /// open, by the ids the same workspace gave them.
    init(unopened: [TabState], restored: [String: PaneViewModel]) {
        var renamed: [String: String] = [:]
        for pane in unopened.flatMap(\.allPanes) {
            if let id = pane.id, renamed[id] == nil { renamed[id] = "u\(renamed.count + 1)" }
        }
        func carried(_ pane: PaneState) -> PaneState {
            var pane = pane
            pane.id = pane.id.flatMap { renamed[$0] }
            if case var .part(origin) = pane.document, let own = renamed[origin.parent] {
                origin.parent = own
                pane.document = .part(origin)
            }
            return pane
        }
        tabs = unopened.map { tab in
            var tab = tab
            tab.panes = tab.panes.map { $0.map(carried) }
            for index in tab.fragments.indices { tab.fragments[index].pane = carried(tab.fragments[index].pane) }
            return tab
        }
        for pane in tabs.flatMap(\.allPanes) {
            guard case let .part(origin) = pane.document, !origin.parent.hasPrefix("u"),
                  let parent = restored[origin.parent] else { continue }
            parents[origin.parent] = WeakPane(pane: parent)
        }
    }

    var isEmpty: Bool { tabs.isEmpty }

    /// The carried tabs as one snapshot writes them: a part whose parent did
    /// open names it by `ids`, the snapshot's naming.
    func states(ids: WorkspacePaneIDs) -> [TabState] {
        func named(_ pane: PaneState) -> PaneState {
            guard case var .part(origin) = pane.document, !origin.parent.hasPrefix("u"),
                  origin.parent != Self.gone else { return pane }
            var pane = pane
            origin.parent = parents[origin.parent]?.pane.map { ids.id(for: $0) } ?? Self.gone
            pane.document = .part(origin)
            return pane
        }
        return tabs.map { tab in
            var tab = tab
            tab.panes = tab.panes.map { $0.map(named) }
            for index in tab.fragments.indices { tab.fragments[index].pane = named(tab.fragments[index].pane) }
            return tab
        }
    }

    /// The kept files the carried documents are read from: no snapshot may
    /// remove them while they are carried.
    var keptFiles: Set<String> { Set(tabs.flatMap(\.keptFiles)) }
}
