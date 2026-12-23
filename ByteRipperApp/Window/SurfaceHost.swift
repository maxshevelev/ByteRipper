import Cocoa
import ByteRipperCore
import CodeAnalysis
import CodeView
import Find
import PartCodec
import ToolModuleKit
import UEFIImage

/// What a content surface — its tool panel, its Find bar, its map and the code
/// screen on it — asks of whoever put it on screen
/// (`Design/FRAGMENT_PANELS_PLAN.md`, DK2, DK3).
///
/// The tab with the two file panes is one such host. It is a protocol so that a
/// surface cannot tell which kind of tab it is in: a surface that knew the dump
/// tab by name could be shown in no other.
///
/// It is a view controller because a tool-module's panel is made a child of it
/// and a blocking sheet is presented from it.
@MainActor protocol SurfaceHost: NSViewController, MinimapHost {
    // MARK: The host's own panes

    /// The file panes a surface that holds no part reads and offers to switch
    /// between: File A and File B, or none in a tab that has no file.
    var filePanes: [PaneViewModel] { get }
    /// The one of them that takes the commands.
    var activeFilePaneModel: PaneViewModel? { get }
    /// Files dropped on the tool panel reading `pane`, one of `filePanes`,
    /// replace what it holds. A part is never asked about: it takes no drops.
    func openFiles(_ urls: [URL], replacing pane: PaneViewModel)
    /// A file drag came over the tool panel, or left it.
    func fileDragPresenceChanged(_ presence: FileDragPresence)

    // MARK: What is on screen

    func filePaneView(for pane: PaneViewModel) -> FilePaneView?
    var notices: TransientNoticePresenter { get }
    func showNotice(symbol: String, lines: [String])
    func showWrapNotice(direction: SearchDirection)
    /// The last alert said, for a test to read.
    var lastAlert: AlertRecord? { get set }
    func askToKeepPattern(_ entry: SearchPatternEntry)

    /// The popovers and forms about a pane's bookmarks and segments.
    var dialogs: PaneDialogs { get }
    /// Go To's jump in the host's own file panes: both of them in a comparison.
    func goToInFilePanes(offset: UInt64)

    // MARK: The panes' menus

    var menus: PaneMenus { get }
    /// The surface `pane` is shown on: a panel's, or the tab's own.
    func surface(of pane: PaneViewModel) -> DocumentSurface?
    /// `pane` closed, or the panel it is in, after the questions a close asks.
    func close(_ pane: PaneViewModel)
    /// Open in New Tab: `pane`, or the panel it is in, to a tab of its own.
    func canMoveToNewTab(_ pane: PaneViewModel) -> Bool
    func moveToNewTab(_ pane: PaneViewModel)

    // MARK: Joining (§22)

    /// The keyboard to `pane`, and the commands with it when it is the tab's own.
    func activate(_ pane: PaneViewModel)
    /// What an unsaved copy or join of `source` is called; nil keeps its name.
    func unsavedName(for source: PaneViewModel) -> String?
    /// Test seams: the open panel and the unsaved-changes question.
    var joinOpenPanel: ((NSOpenPanel) -> URL?)? { get }
    var joinConfirm: ((NSAlert) -> NSApplication.ModalResponse)? { get }

    // MARK: Back and Forward (§10.6)

    var history: TabHistory { get }
    /// The code pane that has the keyboard, or the one in front.
    func focusedCodePane() -> CodePaneView?
    /// The tool-module reading `pane`.
    func tools(reading pane: PaneViewModel) -> ToolController
    /// Whether `pane` is still in this tab, in front or not.
    func isShowing(_ pane: PaneViewModel) -> Bool
    /// The panes a jump in `pane` moves with it: the other one of a comparison.
    func panesMoving(with pane: PaneViewModel) -> [PaneViewModel]
    /// The panel holding `pane` raised, or, for the tab's own pane, whatever
    /// stands over it put away.
    func bringForward(_ pane: PaneViewModel)
    /// Back or Forward has put a place back.
    func placeWasPutBack()

    /// What a toolbar item shows or allows has changed.
    func revalidateToolbar()

    // MARK: The tool panel

    func toolZonesChanged(of surface: DocumentSurface?)
    func showZoneStartForTool(_ offset: UInt64, in pane: PaneViewModel)
    /// The window move that goes with the tab's own tool panel changing width.
    func toolPanelWindowResize(delta: CGFloat) -> ((CGFloat) -> Void)?
    func revealForTool(_ range: Range<UInt64>, in pane: PaneViewModel, select: Bool)
    func requestFileForTool(kinds: [String], message: String?) -> ToolFile?
    func exportFileForTool(_ bytes: [UInt8], suggestedName: String) -> Bool

    // MARK: Opening out of a pane

    /// A part of `pane` as a panel of its own; see the dump tab's for what each
    /// argument asks. The task is the decoding still running, if any is.
    @discardableResult
    func openPart(named name: String, from pane: PaneViewModel, source: Range<UInt64>,
                  layout: UEFIRootLayout, codec: any PartCodec, tool: String?,
                  selecting selection: Range<UInt64>?, focusing focus: UInt64?) -> Task<Void, Never>?
    @discardableResult
    func openCode(named name: String, from pane: PaneViewModel, source: Range<UInt64>,
                  manifest: AnalysisManifest, artifact: CodeArtifact, codec: any PartCodec,
                  dependencies: DependencyOutline?, at location: CodeLocation?) -> FragmentDock.PanelID?

    // MARK: Update in Parent

    /// Whoever has `pane` on screen, a part of a part included; nil when no
    /// tab has.
    func hostShowing(_ pane: PaneViewModel) -> (any SurfaceHost)?
    func revealUpdateDestination(from pane: PaneViewModel, to parent: PaneViewModel)
    /// Answers an update's question in the person's place, for a test.
    var updateConfirm: ((NSAlert) -> NSApplication.ModalResponse)? { get }

    // MARK: Annotations

    func annotateCode(of pane: PaneViewModel, at location: CodeLocation, suggesting name: String)
}

extension SurfaceHost {
    func minimapSegmentMenu(on surface: DocumentSurface, mapIndex: Int,
                            pieceIndex: Int, point: NSPoint) -> NSMenu? {
        menus.makeMinimapSegmentMenu(on: surface, mapIndex: mapIndex, pieceIndex: pieceIndex, point: point)
    }

    func minimapZoneMenu(on surface: DocumentSurface, mapIndex: Int, zoneID: Zone.ID) -> NSMenu? {
        menus.makeMinimapZoneMenu(on: surface, mapIndex: mapIndex, zoneID: zoneID)
    }

    /// The view is about to leave where it is in `pane`: the place goes into
    /// the tab's history.
    func recordJump(in pane: PaneViewModel, byTool: Bool = false, top: UInt64? = nil) {
        history.recordJump(in: pane, byTool: byTool, top: top)
    }

    /// The Annotations window shown after a step out of this tab — a note
    /// made on `pane`: the place left is where its Back returns to.
    func showNotesWindow(leaving pane: PaneViewModel) {
        guard pane.isOpen else {
            NotesWindowController.instance.show(tabbedWith: view.window)
            return
        }
        NotesWindowController.instance.cameForward(from: self, leaving: history.navigationPlace(of: pane))
    }
}

extension MainViewController: SurfaceHost {
    var filePanes: [PaneViewModel] { [windowModel.pane1, windowModel.pane2] }
    var activeFilePaneModel: PaneViewModel? { windowModel.activePane }

    func hostShowing(_ pane: PaneViewModel) -> (any SurfaceHost)? {
        Self.controller(holding: pane, among: openDocuments?.controllers ?? [])
    }

    func openFiles(_ urls: [URL], replacing pane: PaneViewModel) {
        guard fragmentPanel(of: pane) == nil else { return }
        openFiles(into: paneIndex(of: pane), urls: urls)
    }
}
