import Cocoa
import AgentDocuments
import AgentKit
import ByteRipperCore
import ToolModuleKit

/// The open documents as the agent service sees them: which there are, what
/// each is called to an agent, and which one the reader is in
/// (`Design/AGENT_PLAN.md`, "The host's own tools").
///
/// Asked, never stored: every answer is read from the windows at the moment of
/// the question, the way `OpenDocumentRegistry` answers, so a file closed a
/// second ago cannot be described as open. The one thing kept is the short id
/// each document is given the first time an agent sees it — held weakly
/// against the document, so it goes when the document does, and a file opened
/// into the same pane later is a new document with a new id.
@MainActor
final class AgentDesk: AgentDocumentSet {
    /// Every tab with a dock, frontmost first: the dumps', and the Analysis
    /// Server's (`Design/FRAGMENT_PANELS_PLAN.md`, DK12).
    private let controllers: () -> [any PanelDockTab]
    /// The tab the reader is in.
    private let keyController: () -> (any PanelDockTab)?

    private let ids = NSMapTable<BinaryDocument, NSString>.weakToStrongObjects()
    /// A background document keeps its id when it is read again after a
    /// change on disk, which makes a new `BinaryDocument`: so its id is the
    /// entry's, not the document's. And when it was let go to stay inside the
    /// bounds: the agent still holds the id, and naming it reads the file
    /// again. By id, the file each let-go one was.
    private var released: [String: URL] = [:]
    private var nextID = 1

    /// The files an agent opened by path, with no window.
    let background = AgentBackgroundDocuments()

    init(controllers: @escaping () -> [any PanelDockTab],
         keyController: @escaping () -> (any PanelDockTab)?) {
        self.controllers = controllers
        self.keyController = keyController
        background.onRelease = { [unowned self] entry in
            if let id = entry.id { released[id] = entry.url }
        }
    }

    /// Every tab, frontmost first.
    var tabs: [any PanelDockTab] { controllers() }

    /// One open document: the pane it is in and the tab that holds the pane —
    /// none for a background document.
    struct Place: AgentDocument {
        let id: String
        let pane: PaneViewModel
        let controller: (any PanelDockTab)?
        /// "A" or "B" for one of the tab's own panes, "part" for a fragment
        /// panel, "background" for a file opened by path with no window.
        let slot: String
        /// What to call it to the person (`AgentDesk.label`): the file's
        /// name, told apart from another of the same name. Ids are for tools.
        var label = ""

        var isOnScreen: Bool { controller != nil }

        /// The tab as a dump's, for what only File A and File B have.
        @MainActor var dumpTab: MainViewController? { controller as? MainViewController }

        /// A host that reads and nothing else: no session is behind it, and
        /// a query must not draw zones or put up sheets on a panel that is
        /// not there.
        @MainActor func readHost() -> any ToolReadHost {
            PaneToolHost(pane: pane, owner: controller, tools: nil)
        }

        /// The tab, for a tool that shows something; a background document
        /// is refused with the way to put it on screen.
        func onScreen() throws -> any PanelDockTab {
            guard let controller else {
                throw AgentToolError("\(named) is open in the background, not on screen. "
                    + "Call `show` to open it in a tab first.")
            }
            return controller
        }
    }

    // MARK: - Ids

    /// The document's id, minted the first time it is asked for: `d1`, `d2`…
    /// Short, because a model writes it back on every call.
    func id(of document: BinaryDocument) -> String {
        if let id = ids.object(forKey: document) { return id as String }
        let id = mint()
        ids.setObject(id as NSString, forKey: document)
        return id
    }

    func id(of entry: AgentBackgroundDocuments.Entry) -> String {
        if let id = entry.id { return id }
        let id = mint()
        entry.id = id
        return id
    }

    private func mint() -> String {
        defer { nextID += 1 }
        return "d\(nextID)"
    }

    // MARK: - What is open

    /// Every open document in every tab, the tab the reader is in first.
    func places() -> [Place] {
        var result: [Place] = []
        var seen = Set<ObjectIdentifier>()
        var ordered = controllers()
        if let key = keyController(), let index = ordered.firstIndex(where: { $0 === key }) {
            ordered.insert(ordered.remove(at: index), at: 0)
        }
        for controller in ordered where seen.insert(ObjectIdentifier(controller)).inserted {
            if let model = (controller as? MainViewController)?.windowModel {
                for (pane, slot) in [(model.pane1, "A"), (model.pane2, "B")] {
                    if let document = pane.document {
                        result.append(Place(id: id(of: document), pane: pane, controller: controller, slot: slot))
                    }
                }
            }
            for panel in controller.fragments.dock.panels {
                if let pane = controller.fragments.pane(panel), let document = pane.document {
                    result.append(Place(id: id(of: document), pane: pane, controller: controller, slot: "part"))
                }
            }
        }
        for entry in background.entries where entry.pane.isOpen {
            result.append(Place(id: id(of: entry), pane: entry.pane, controller: nil, slot: "background"))
        }
        return Self.labelled(result)
    }

    /// Each place with what to call it to the person: the file's name — a
    /// part's own name — and, where another open document has the same name,
    /// what tells them apart: the folder, when they are different files; the
    /// pane, the tab or "not on screen", when they are one file open twice.
    static func labelled(_ places: [Place]) -> [Place] {
        let names = places.map { $0.pane.status.fileName }
        var tabs: [ObjectIdentifier: Int] = [:]
        for place in places {
            if let controller = place.controller, tabs[ObjectIdentifier(controller)] == nil {
                tabs[ObjectIdentifier(controller)] = tabs.count + 1
            }
        }
        return places.enumerated().map { index, place in
            var labelled = place
            let name = names[index]
            let twins = places.indices.filter { $0 != index && names[$0] == name }
            guard !twins.isEmpty else {
                labelled.label = name
                return labelled
            }
            let path = place.pane.isUntitled ? nil : place.pane.document?.url.path
            let samePath = twins.contains { other in
                !places[other].pane.isUntitled && places[other].pane.document?.url.path == path
            }
            if let path, !samePath {
                let folder = (path as NSString).deletingLastPathComponent
                labelled.label = "\((folder as NSString).lastPathComponent)/\(name)"
            } else if let controller = place.controller {
                let tab = tabs[ObjectIdentifier(controller)] ?? 1
                let inOneTab = twins.contains { places[$0].controller === controller }
                labelled.label = inOneTab ? "\(name), \(place.slot)" : "\(name), tab \(tab)"
            } else {
                labelled.label = "\(name), not on screen"
            }
            return labelled
        }
    }

    /// The on-screen place holding the file at `url`, if a tab has it open.
    func onScreenPlace(of url: URL) -> Place? {
        let identity = FileIdentity(url: url)
        return places().first { place in
            place.isOnScreen && !place.pane.isUntitled && place.pane.document?.identity == identity
        }
    }

    /// The tab in front: where a file the agent puts on screen opens beside.
    func keyTab() -> (any PanelDockTab)? {
        keyController() ?? controllers().first
    }

    /// The document the reader is in: the active pane of the frontmost tab —
    /// a fragment panel when one is up, as every command aimed at "the
    /// active pane" takes it. The Analysis Server's tab with no panel up has
    /// no document to be in, and is passed over for the tab behind it.
    func focused() -> Place? {
        let ordered = [keyController()].compactMap { $0 } + controllers()
        guard let controller = ordered.first(where: { $0 is MainViewController || $0.fragments.frontPane != nil }),
              let pane = (controller as? MainViewController)?.activePane ?? controller.fragments.frontPane,
              let document = pane.document else { return nil }
        return places().first { $0.pane === pane && $0.pane.document === document }
    }

    /// The document an agent named, or the focused one when it named none.
    func place(named id: String?) throws -> Place {
        if let id {
            guard let place = places().first(where: { $0.id == id }) ?? reopened(id) else {
                throw AgentDeskError.noSuchDocument(id)
            }
            // A background file changed on disk is read again before it is
            // answered about.
            if !place.isOnScreen { background.touch(place.pane) }
            return place
        }
        guard let place = focused() else { throw AgentDeskError.nothingOpen }
        return place
    }

    /// A background document let go to stay inside the bounds, read again
    /// under the id it had — or under the one it has now, when the agent
    /// opened the same path again meanwhile. Nil when it was never one, or
    /// the file can no longer be read.
    private func reopened(_ id: String) -> Place? {
        guard let url = released[id] else { return nil }
        if let place = onScreenPlace(of: url) { return place }
        guard let entry = try? background.open(url) else { return nil }
        if entry.id == nil { entry.id = id }
        if entry.id == id { released[id] = nil }
        return places().first { $0.pane === entry.pane }
    }

    // MARK: - The agent's document rule

    /// The panes, as the tools `AgentDocuments` serves see them.
    func documents() -> [any AgentDocument] { places() }

    /// The document an agent named, or the focused one when it named none —
    /// the app's rule, since the person is looking at one
    /// (`Design/SERVER_HEADLESS_PLAN.md` §4.1).
    func resolve(_ document: String?) throws -> any AgentDocument {
        do {
            return try place(named: document)
        } catch let error as AgentDeskError {
            throw AgentToolError(error.description)
        }
    }

    // MARK: - Moving the view

    /// Brings the tab holding `place` to the front of its window, raises its
    /// fragment panel when it is in one, and makes its pane the active one
    /// when it is one of a comparison's two — without taking the keyboard
    /// from whatever app the person is typing in. The agent shows; it does
    /// not grab. The one way every tool and a note's card bring a place
    /// forward.
    func bringForward(_ place: Place) {
        guard let controller = place.controller else { return }
        if let window = controller.view.window {
            if let group = window.tabGroup, group.selectedWindow !== window {
                group.selectedWindow = window
            }
            window.orderFront(nil)
        }
        if place.slot == "part", let panel = controller.fragments.panel(holding: place.pane),
           controller.fragments.expanded != panel {
            controller.fragments.expand(panel, animated: false)
        }
        // One of a comparison's two panes becomes the active one, so the keys,
        // the caret a difference is looked for from, and a tool opened next
        // all go to the file the agent is showing.
        if place.slot == "A" || place.slot == "B" {
            place.dumpTab?.activateOwnPane(place.pane)
        }
    }
}

/// Why a document could not be found, worded for the model reading it.
enum AgentDeskError: Error, CustomStringConvertible {
    case noSuchDocument(String)
    case nothingOpen

    var description: String {
        switch self {
        case .noSuchDocument(let id):
            return "No open document has the id \(id). Call `documents` for the ones that are open."
        case .nothingOpen:
            return "No file is open in ByteRipper."
        }
    }
}
