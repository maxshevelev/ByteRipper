import Cocoa
import CodeAnalysis
import Localization
import ByteRipperCore
import ToolModuleKit
import UEFIContentSource
import PartCodec
import UEFIImage
import UEFIToolUI
import FITTool
import MEFirmware

/// One open pane, as the tool-module bound to it is allowed to see it — the
/// app's side of `ToolHost` (`Design/TOOL_MODULES_PLAN.md`).
///
/// It holds the pane and the tab weakly and answers from them: everything a
/// tool-module reads is read at the moment it asks, so a session cannot serve
/// its panel from a copy of the file made when it started. When the pane goes,
/// every call fails rather than answering about a file that is no longer there.
@MainActor final class PaneToolHost: ToolHost {
    /// The pane this host is about — the one the session is bound to, which is
    /// not necessarily the active one.
    private(set) weak var pane: PaneViewModel?
    private weak var owner: (any SurfaceHost)?
    private weak var tools: ToolController?

    /// Where a snapshot puts whatever it has to spill. It belongs to the host
    /// and goes with it, so a parse that outlives its session still reads
    /// through a file nothing else will remove.
    private let scratch = TemporaryFileStore()

    /// `tools` is nil for a host that only reads — what an agent's query runs
    /// against with no session open (`AgentModuleTools`): it publishes no
    /// zones, because no panel is there to have drawn them.
    init(pane: PaneViewModel, owner: (any SurfaceHost)?, tools: ToolController?, isPart: Bool = false) {
        self.pane = pane
        self.owner = owner
        self.tools = tools
        self.isPart = isPart
    }

    /// The pane is a part panel's (`DocumentSurface.pinnedPane`).
    let isPart: Bool

    var fileName: String { pane?.status.fileName ?? "" }
    var contentSize: UInt64 { pane?.fileSize ?? 0 }
    /// The document, and how many times its bytes have changed.
    var contentVersion: AnyHashable? {
        guard let pane, let document = pane.document else { return nil }
        return AnyHashable([AnyHashable(ObjectIdentifier(document)), AnyHashable(pane.contentGeneration)])
    }
    var isReadOnly: Bool { pane?.status.isReadOnly ?? true }

    var caret: UInt64 { pane?.caretOffset ?? 0 }

    var selection: Range<UInt64>? {
        guard let selection = pane?.hexSelection(), !selection.isEmpty else { return nil }
        return selection.start..<selection.end
    }

    func read(_ range: Range<UInt64>) throws -> [UInt8] {
        guard let storage = pane?.byteStorage else { throw ToolHostError.noFile }
        guard range.lowerBound <= range.upperBound, range.upperBound <= storage.size else {
            throw ToolHostError.outsideTheFile
        }
        return try storage.read(at: range.lowerBound, length: Int(range.count))
    }

    /// The document's content frozen as it is now — including unsaved edits,
    /// which is the point: the panel has to describe the dump on screen and not
    /// the file on disk.
    ///
    /// This is what Duplicate already does (§23), and for the same reason: the
    /// snapshot copies no bytes, cannot be disturbed by later edits, and is
    /// readable from any thread. A parse of a 16 MiB image therefore runs off
    /// the main actor without holding anything still.
    func snapshot() throws -> any ToolContentReader {
        guard let storage = pane?.document?.storage else { throw ToolHostError.noFile }
        guard let overlay = storage as? EditOverlayStorage else {
            throw ToolHostError.noFile
        }
        return FrozenContent(storage: try overlay.contentSnapshot(scratch: scratch))
    }

    /// Writes the transaction as one named undo step.
    ///
    /// Everything that can be wrong with it is decided before a byte moves: the
    /// file must be there and writable, the transaction must validate (which is
    /// where two writes over one byte are caught), and every write must land
    /// inside the file. A tool-module that computed an offset wrong therefore
    /// gets an error rather than an image with a microcode written into the
    /// middle of something else — the failure §11 of the FIT document is a
    /// post-mortem of.
    ///
    /// Overwrite only, and deliberately: a dump's size is the flash chip's
    /// size. A tool-module that needs to insert or delete does it through the
    /// app's own shifting edits, under the warning they already carry.
    func apply(_ transaction: ToolTransaction) throws {
        guard let pane, pane.isOpen, let document = pane.document else {
            throw ToolHostError.noFile
        }
        guard !pane.status.isReadOnly else { throw ToolHostError.readOnly }
        let checked = try transaction.validated()
        let size = document.size
        for write in checked.writes where write.range.upperBound > size {
            throw ToolHostError.outsideTheFile
        }
        try pane.applyToolWrites(checked.writes.map { ($0.offset, $0.bytes) },
                                 named: checked.name)
    }

    func publish(_ zones: ZoneMap) {
        tools?.publish(zones, from: self)
    }

    func reveal(_ range: Range<UInt64>, select: Bool) {
        guard let pane, let owner else { return }
        owner.revealForTool(range, in: pane, select: select)
    }

    func showInStructure(at offset: UInt64) {
        guard let pane, let owner, let tools else { return }
        owner.recordJump(in: pane, byTool: true, top: nil, opening: UEFIToolModule.identifier)
        // Not animated: the large view takes its place from the window's size.
        tools.activate(UEFIToolModule.identifier, on: pane, animated: false)
        tools.session?.showItemDetails(at: offset)
    }

    func makePatternQuery() -> (any ToolPatternQuery)? {
        ToolPatternQueryControls(owner: owner)
    }

    func noteNavigationStep() {
        guard let pane, let owner else { return }
        owner.recordJump(in: pane, byTool: true, top: nil)
    }

    /// The window's own plate, the one a search result is reported in: a
    /// tool-module's confirmation is the same kind of report and is shown
    /// through the same presenter, so the two cannot come to look like
    /// different apps.
    ///
    /// It goes over the whole window rather than over the panel the button was
    /// in, which is the app's one convention for this — and the right one here,
    /// since what a copy put on the clipboard is about to be pasted somewhere
    /// else entirely.
    func showNotice(symbol: String, lines: [String]) {
        owner?.showNotice(symbol: symbol, lines: lines)
    }

    /// Asks the user for a file and hands back its bytes. The panel is the
    /// app's, because choosing a file is the app's chrome: a tool-module is
    /// never given a URL to hold, only the bytes it asked for.
    func requestFile(kinds: [String]) async -> ToolFile? {
        guard let owner else { return nil }
        return owner.requestFileForTool(kinds: kinds, message: String?.none)
    }

    func exportFile(_ bytes: [UInt8], suggestedName: String) async -> Bool {
        guard let owner else { return false }
        return owner.exportFileForTool(bytes, suggestedName: suggestedName)
    }

    func beginBlockingWork(title: String, onCancel: @escaping () -> Void) -> any ToolWork {
        guard let owner else { return PaneToolWork(operation: nil) }
        owner.view.window?.makeKeyAndOrderFront(nil)
        let work = PaneToolWork(operation: nil)
        // Cancel is the tool-module's to act on; it ends the sheet by finishing.
        let operation = BackgroundOperation(name: title, indeterminate: true, onCancel: onCancel)
        work.operation = operation
        BlockingOperationSheet.present(operation, title: title, from: owner)
        return work
    }

    func report(title: String, message: String, isProblem: Bool) {
        guard let owner else { return }
        owner.presentSheetAlert(title: title, message: message, on: owner.view.window,
                                outcome: isProblem ? .problem : .success)
    }

    var canAnnotate: Bool { AgentAnnotationTools.current != nil }

    /// Add Annotation… on a row of the tree: the same form as on a selection
    /// of the dump, on the node.
    // help: panel.uefi.annotate-node
    func annotateNode(_ id: String, named name: String) {
        guard let pane, let owner else { return }
        NoteForm.ask(L("Add Annotation"),
                     L("The annotation is drawn over the node's bytes and listed in the Annotations window."),
                     button: L("Add"), title: name, in: owner.view.window) { [weak self] title, note in
            Task { @MainActor in
                do {
                    _ = try await AgentAnnotationTools.current?.addNote(title: title, note: note, node: id, of: pane)
                    // Seen made, as on the bytes: the Annotations window, a
                    // step Back returns from to the tree's row.
                    owner.showNotesWindow(leaving: pane)
                } catch {
                    // What refuses a node is worded for an agent, in English:
                    // the person is told what to do instead, in their words.
                    self?.report(title: L("Could not add the annotation"),
                                 message: L("This node has no place in the file to annotate here. A node inside a compressed section of a part is annotated from the tree of the file the part came out of."),
                                 isProblem: true)
                }
            }
        }
    }

    /// A part of the file, through the window's one way of opening parts.
    func openPart(named name: String, linkedTo source: Range<UInt64>, codec: any PartCodec) {
        guard let pane, let owner else { return }
        owner.openPart(named: name, from: pane, source: source, layout: .image, codec: codec,
                       tool: nil, selecting: nil, focusing: nil)
    }
}

extension PaneToolHost: CodePartOpening {
    /// A module's bytes and its stored code, through the window's fragment
    /// machinery: the codec is read-only, and the code pane is the panel's
    /// additional view.
    func openCode(named name: String, linkedTo source: Range<UInt64>,
                  manifest: AnalysisManifest, artifact: CodeArtifact,
                  codec: any PartCodec,
                  dependencies: DependencyOutline?, at location: CodeLocation?) {
        guard let pane, let owner else { return }
        owner.openCode(named: name, from: pane, source: source,
                       manifest: manifest, artifact: artifact,
                       codec: codec, dependencies: dependencies, at: location)
    }
}

extension PaneToolHost: UEFIPartOpening {
    /// The same, told what a UEFI panel opened on the part reads it as — and
    /// opened with the tool that asked, its tree's first level open: a node
    /// taken out of the tree is opened to be read as one.
    func openPart(named name: String, linkedTo source: Range<UInt64>,
                  layout: UEFIRootLayout, codec: any PartCodec) {
        guard let pane, let owner else { return }
        owner.openPart(named: name, from: pane, source: source, layout: layout, codec: codec,
                       tool: tools?.activeIdentifier, selecting: nil, focusing: nil)
    }

    func openPart(named name: String, linkedTo source: Range<UInt64>,
                  layout: UEFIRootLayout, codec: any PartCodec, selecting selection: Range<UInt64>?) {
        guard let pane, let owner else { return }
        owner.openPart(named: name, from: pane, source: source, layout: layout, codec: codec,
                       tool: tools?.activeIdentifier, selecting: selection, focusing: nil)
    }

    func openPart(named name: String, linkedTo source: Range<UInt64>,
                  layout: UEFIRootLayout, codec: any PartCodec, focusing offset: UInt64) {
        guard let pane, let owner else { return }
        owner.openPart(named: name, from: pane, source: source, layout: layout, codec: codec,
                       tool: tools?.activeIdentifier, selecting: nil, focusing: offset)
    }
}

/// The seam a UEFI-aware tool-module (`UEFITool`, `MEATool`) reaches through
/// to get at the pane's one shared, lazily-built tree — built on first use
/// and, from then on, reused across every activation of every tool-module
/// that asks for it, not rebuilt per session the way `PaneToolHost` itself
/// is.
extension PaneToolHost: UEFITreeProviding {
    func uefiTree() -> LazyUEFITree? {
        guard let storage = pane?.document?.storage else { return nil }
        return pane?.uefiState.tree(
            makeSource: { LiveDocumentByteSource(storage: storage) },
            layout: pane?.origin?.layout ?? .image
        )
    }

    func openUEFIRows() -> Set<NodeID> {
        pane?.uefiState.openUEFIRows ?? []
    }

    func setOpenUEFIRows(_ rows: Set<NodeID>) {
        pane?.uefiState.openUEFIRows = rows
    }

    func takeOpensTopLevelUEFIRows() -> Bool {
        guard let state = pane?.uefiState, state.opensTopLevelUEFIRows else { return false }
        state.opensTopLevelUEFIRows = false
        return true
    }
}

/// The FIT panel's last table, kept with the file in the pane's persistent
/// `PaneUEFIState` like the tree is.
extension PaneToolHost: FITTableProviding {
    func cachedFITTable() -> CachedFITTable? {
        pane?.uefiState.cachedFITTable
    }

    func setCachedFITTable(_ table: CachedFITTable?) {
        pane?.uefiState.cachedFITTable = table
    }
}

/// Wraps the document's own editable storage — a thread-safe reference type
/// — as a `UEFIImage.ByteSource`, so the shared tree reads whatever is
/// currently in the file rather than a point-in-time snapshot. This is what
/// lets `LazyUEFITree.invalidate` be told only which memoized subtrees to
/// forget, never handed fresher bytes of its own.
struct LiveDocumentByteSource: ByteSource {
    let storage: any ByteRipperCore.ByteStorage
    var byteCount: UInt64 { storage.size }
    func bytes(in range: Range<UInt64>) -> [UInt8] {
        (try? storage.read(at: range.lowerBound, length: Int(range.count)))
            ?? [UInt8](repeating: 0, count: Int(range.count))
    }
}

/// `MEATool`'s own whole-region analysis cache, reached the same way as
/// `UEFITreeProviding` — through the pane's persistent `PaneUEFIState`
/// rather than this (per-session) host.
extension PaneToolHost: MEAAnalysisProviding {
    func cachedMEAnalysis() -> FirmwareAnalysis? {
        pane?.uefiState.cachedMEAnalysis()
    }

    func setCachedMEAnalysis(_ analysis: FirmwareAnalysis?, meRegion: Range<UInt64>?) {
        pane?.uefiState.setCachedMEAnalysis(analysis, meRegion: meRegion)
    }

    func meAnalysis(
        for meRegion: Range<UInt64>?,
        analysing: @escaping @MainActor () async -> Result<FirmwareAnalysis, Error>
    ) async -> Result<FirmwareAnalysis, Error> {
        guard let state = pane?.uefiState else { return await analysing() }
        return await state.meAnalysis(for: meRegion, analysing: analysing)
    }
}

/// Bytes that cannot change, from any thread: an immutable storage snapshot
/// behind the reader a tool-module was given.
private struct FrozenContent: ToolContentReader {
    let storage: any ByteStorage

    var size: UInt64 { storage.size }

    func read(at offset: UInt64, length: Int) throws -> [UInt8] {
        guard length >= 0, offset &+ UInt64(length) <= size else {
            throw ToolHostError.outsideTheFile
        }
        return try storage.read(at: offset, length: length)
    }
}

/// What the host refuses, and why. Each case is something a tool-module's
/// author can act on rather than a bare failure.
enum ToolHostError: Error, Equatable {
    /// The pane has no document — it was closed under the session.
    case noFile
    /// The range asked for is not inside the file.
    case outsideTheFile
    /// The file is open read-only.
    case readOnly
}

/// The handle a tool-module moves a blocking sheet with: the sheet is driven by
/// a `BackgroundOperation`, and closes when it finishes.
@MainActor final class PaneToolWork: ToolWork {
    var operation: BackgroundOperation?

    init(operation: BackgroundOperation?) { self.operation = operation }

    func rename(_ phase: String) { operation?.rename(phase) }

    func finish() { operation?.finish() }
}
