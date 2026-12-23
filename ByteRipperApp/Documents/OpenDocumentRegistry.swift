import AppKit
import Foundation
import ByteRipperCore

/// Which window has a given file open (§4.1 rule 6).
///
/// The rule — the same file may not be open twice — used to be one window's own
/// business, answered by looking at its other pane. It is not fussiness: two
/// live documents over one file are two dirty states, two change watchers, and
/// a piece table whose base file moves under it the moment the other document
/// saves. That is the family of corruption `StorageSaver` now refuses outright.
///
/// Once there can be more than one window the question stops being a window's
/// and becomes the application's, so it is asked here instead.
///
/// **Nothing is stored about the files.** The answer is computed from the panes
/// themselves at the moment it is asked, so it cannot fall out of step with what
/// is actually open — which the two-pane check never could either. The only
/// state is the list of live controllers, and it is held weakly: a window that
/// goes away drops out on its own, and a stale entry can only ever be an empty
/// one.
@MainActor
final class OpenDocumentRegistry {
    private struct Entry {
        weak var controller: MainViewController?
    }

    private struct DockEntry {
        weak var dock: FragmentPanels?
    }

    private var entries: [Entry] = []
    private var docks: [DockEntry] = []

    /// Adds a window's controller, and its dock. Registering one twice is a no-op, so a caller
    /// need not track whether it has already done so.
    func register(_ controller: MainViewController) {
        compact()
        guard !entries.contains(where: { $0.controller === controller }) else { return }
        entries.append(Entry(controller: controller))
        register(controller.fragments)
    }

    /// The window and pane holding the file at `url`, or nil when nothing does.
    /// `excluding` names the pane the caller is about to open into — the target
    /// of an open is never its own obstacle, and a file already in that very
    /// pane is a reload (§4.1 rule 5), not a refusal.
    func location(of url: URL,
                  excluding: (controller: MainViewController, paneIndex: Int)?)
    -> (controller: MainViewController, paneIndex: Int)? {
        compact()
        let identity = FileIdentity(url: url)
        for entry in entries {
            guard let controller = entry.controller else { continue }
            let skip = excluding?.controller === controller ? excluding?.paneIndex : nil
            if let paneIndex = controller.paneIndex(holding: identity, excluding: skip) {
                return (controller, paneIndex)
            }
        }
        return nil
    }

    /// The window and pane index of the pane carrying `dragID`, or nil when no
    /// window has it any more — which is the answer when the pane was closed, or
    /// its window shut, while a drag of it was in flight.
    ///
    /// Nothing is stored here either: the panes are asked at the moment of the
    /// question, so a stale drag resolves to nothing by construction rather than
    /// by a check somebody has to remember to write.
    func location(ofPaneWith dragID: UUID)
    -> (controller: MainViewController, paneIndex: Int)? {
        compact()
        for entry in entries {
            guard let controller = entry.controller else { continue }
            if let paneIndex = controller.paneIndex(withDragID: dragID) {
                return (controller, paneIndex)
            }
        }
        return nil
    }

    /// Adds a tab's dock: a tab that holds no files has one too, so a panel is
    /// looked for among the docks, not among the windows with files
    /// (`Design/FRAGMENT_PANELS_PLAN.md`, DK12). Twice is a no-op.
    func register(_ dock: FragmentPanels) {
        docks.removeAll { $0.dock == nil }
        guard !docks.contains(where: { $0.dock === dock }) else { return }
        docks.append(DockEntry(dock: dock))
    }

    /// The dock and the panel in it carrying `dragID`, or nil when no dock has
    /// it — a panel closed, or its window shut, while a drag of it was in
    /// flight. Asked the same way and for the same reason as the pane lookup
    /// above: the panels answer at the moment of the question.
    func location(ofFragmentWith dragID: UUID)
    -> (dock: FragmentPanels, panel: FragmentDock.PanelID)? {
        for entry in docks {
            if let dock = entry.dock, let panel = dock.panel(withDragID: dragID) {
                return (dock, panel)
            }
        }
        return nil
    }

    /// The tab showing `pane` — in a dock's panel or as one of its own files:
    /// among the registry's, then among every window the app has, since a
    /// window made outside the registry holds panes too.
    static func host(showing pane: PaneViewModel, in registry: OpenDocumentRegistry?) -> (any PanelDockTab)? {
        let docks = registry?.docks.compactMap { $0.dock?.tab } ?? []
        let windows = NSApp.windows.compactMap { $0.contentViewController as? any PanelDockTab }
        return (docks + windows).first { $0.isShowing(pane) }
    }

    /// Every window still open. Used where something is the whole app's
    /// business rather than one window's — a pane drag, which any window can
    /// receive.
    var controllers: [MainViewController] {
        compact()
        return entries.compactMap(\.controller)
    }

    var everyDock: [FragmentPanels] { docks.compactMap(\.dock) }

    private func compact() {
        entries.removeAll { $0.controller == nil }
    }
}
