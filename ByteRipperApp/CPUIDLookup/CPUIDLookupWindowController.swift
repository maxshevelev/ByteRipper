import Cocoa
import IntelCPUID
import Localization

/// Window ▸ Intel CPUID Lookup: the processor tables of
/// `github.com/maxshevelev/IntelCPUID`, searched by CPUID, model, S-SPEC,
/// code name or stepping — what the repository's lookup page does, at the
/// bench and without a browser.
///
/// The window reads the one copy of the tables the app holds
/// (`ProcessorTables.current`), filled by the one repository the FIT panel
/// reads too: opening either asks it to check for a newer table (at most once
/// a day), and a table that lands is shown by both. With no network the copy
/// kept from the last good read is searched.
///
/// It belongs to no document: one window, made the first time it is asked
/// for, shown as a tab beside the dumps and closed and opened again like the
/// Agent tab (`AppTabWindow`).
// help: window.cpuid-lookup
@MainActor
final class CPUIDLookupWindowController: NSWindowController, NSWindowDelegate {
    let lookupController = CPUIDLookupViewController()
    /// The tab's toolbar's delegate, kept here: the toolbar holds it weakly.
    private var toolbarDelegate: AppTabToolbar?
    /// Where the size the window last had standing alone is kept.
    static let ownSizeKey = "CPUIDLookupWindowOwnSize"
    private var agentObserver: NSObjectProtocol?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: true)
        window.title = L("Intel CPUID Lookup")
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 560, height: 380)
        window.contentViewController = lookupController
        window.setContentSize(NSSize(width: 920, height: 640))
        window.center()
        window.setFrameAutosaveName("CPUIDLookupWindow")
        super.init(window: window)
        toolbarDelegate = AppTabWindow.prepare(window, toolbarIdentifier: "CPUIDLookupToolbar")
        toolbarDelegate?.keepOwnSize(of: window, key: Self.ownSizeKey,
                                     firstSize: window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 920, height: 640)).size)
        window.delegate = self
        AppTabDropZone.install(in: window)
        AppTabWindow.syncAgentItem(in: window)
        agentObserver = NotificationCenter.default.addObserver(
            forName: AgentService.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { AppTabWindow.syncAgentItem(in: self?.window) }
        }
    }

    deinit {
        if let agentObserver { NotificationCenter.default.removeObserver(agentObserver) }
    }

    /// The picture the tab shows before its name.
    static let tabSymbol = "cpu"

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Brings the window up — forward where it is, or as a tab beside
    /// `anchor` when closed — with the search field ready for typing, and asks
    /// the repository whether the table changed.
    func present(tabbedWith anchor: NSWindow?) {
        guard let window else { return }
        AppTabWindow.show(window, tabbedWith: anchor, symbol: Self.tabSymbol, title: L("Intel CPUID Lookup"))
        lookupController.focusSearch()
        lookupController.refreshTables()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window else { return }
        AppTabWindow.dress(window, symbol: Self.tabSymbol, title: L("Intel CPUID Lookup"))
    }

    /// File ▸ Close (⌘W).
    @objc func closeDocument() { window?.performClose(nil) }

    /// File ▸ Close Window (⇧⌘W): every tab of the window this one is in.
    @objc func closeWindow(_ sender: Any?) { AppTabWindow.closeEveryTab(with: window) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        AppTabWindow.shouldClose(sender)
    }

    func windowDidResignKey(_ notification: Notification) {
        lookupController.closeSuggestions()
    }

    func windowWillClose(_ notification: Notification) {
        lookupController.closeSuggestions()
        lookupController.rememberQuery()
    }
}
