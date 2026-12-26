import Cocoa
import Localization

/// The one drop zone of a tab that holds no dump — Agent, Annotations, Intel
/// CPUID Lookup, Analysis Server — and of any tab while a dock panel is up: while a file is over the tab the zone covers
/// all of it, and the drop opens the file in a new tab, which becomes the
/// active one. Two files open side by side, as on every New Tab zone
/// (`MainViewController.openInNewTab`, §4.3).
///
/// The dock's own is there only while a panel is up (`takesFiles`): the panes
/// under the panel are out of reach, so a file has nowhere else to go.
///
/// It lies over the tab's whole content and takes files alone: a pane being
/// dragged goes past it to the strip and the panels below, and so does the
/// mouse, always. A folder on its own shows no zone, because no tab opens one.
// help: window.file-drop
final class AppTabDropZone: NSView {
    /// Fired with the files let go on the zone.
    var onDropFiles: ([URL]) -> Void
    private let target = DropTargetView(title: L("Open in New Tab"))

    /// Whether the zone is there at all for a drag. Off, a file goes to the
    /// zones below: AppKit asks only views registered for what is dragged.
    var takesFiles = true {
        didSet {
            guard takesFiles != oldValue else { return }
            if takesFiles {
                registerForDraggedTypes([.fileURL, .fileNames])
            } else {
                unregisterDraggedTypes()
                setShown(false)
            }
        }
    }

    /// Puts the zone over all that `window` shows. Called once its content is
    /// in place: a view added to the content after it would lie above it.
    @discardableResult
    static func install(in window: NSWindow) -> AppTabDropZone? {
        guard let content = window.contentView else { return nil }
        let zone = AppTabDropZone { [weak window] urls in
            (NSApp.delegate as? AppDelegate)?.openDroppedFiles(urls, tabbedWith: window)
        }
        zone.frame = content.bounds
        zone.autoresizingMask = [.width, .height]
        content.addSubview(zone)
        return zone
    }

    init(onDropFiles: @escaping ([URL]) -> Void) {
        self.onDropFiles = onDropFiles
        super.init(frame: .zero)
        target.translatesAutoresizingMaskIntoConstraints = false
        addSubview(target)
        // Breakable at the far edges, as the strip's are: the zone starts at no
        // size, where the padding does not fit.
        let p = DropTargetView.edgePadding
        let trailing = target.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -p)
        let bottom = target.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -p)
        for edge in [trailing, bottom] { edge.priority = .defaultHigh }
        NSLayoutConstraint.activate([
            target.leadingAnchor.constraint(equalTo: leadingAnchor, constant: p),
            target.topAnchor.constraint(equalTo: topAnchor, constant: p),
            trailing, bottom
        ])
        registerForDraggedTypes([.fileURL, .fileNames])
        setShown(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Never takes the mouse: AppKit finds a drop's destination by frame, not
    /// through this.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// There is one zone and the pointer is in it: shown is lit.
    private func setShown(_ shown: Bool) {
        target.isHidden = !shown
        target.setHighlighted(shown)
    }

    var isShownForTesting: Bool { !target.isHidden }

    /// Whether any of `urls` is something a tab opens: a file or a project.
    private func takes(_ urls: [URL]) -> Bool {
        urls.contains { url in
            if url.isByteRipperProject { return true }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            return values?.isDirectory == false && values?.isPackage != true
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingPasteboard.draggedPaneID == nil,
              takes(sender.draggingPasteboard.droppedFileURLs) else { return [] }
        setShown(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { target.isHidden ? [] : .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { setShown(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { setShown(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setShown(false)
        let urls = sender.draggingPasteboard.droppedFileURLs
        guard takes(urls) else { return false }
        DropFocus.take(after: sender, in: window)
        onDropFiles(urls)
        return true
    }
}
