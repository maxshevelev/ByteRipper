import Cocoa
import Localization

/// Window ▸ Analysis Server, and a click on the server's cloud: the
/// connection's state and the catalogue of what the server has reviewed
/// (`Design/CATALOG.md`, C12).
///
/// It belongs to no document: one window, made the first time it is asked
/// for, shown as a tab beside the dumps like the Intel CPUID Lookup
/// (`AppTabWindow`). The workspace keeps it as it keeps the Agent tab.
@MainActor
final class AnalysisServerWindowController: NSWindowController, NSWindowDelegate {
    let serverController = AnalysisServerViewController()
    /// The tab's toolbar's delegate, kept here: the toolbar holds it weakly.
    private var toolbarDelegate: AppTabToolbar?
    static let ownSizeKey = "AnalysisServerWindowOwnSize"
    private var agentObserver: NSObjectProtocol?

    init() {
        let size = NSSize(width: 920, height: 640)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: true)
        window.title = L("Analysis Server")
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 560, height: 380)
        window.contentViewController = serverController
        window.setContentSize(size)
        window.center()
        window.setFrameAutosaveName("AnalysisServerWindow")
        super.init(window: window)
        toolbarDelegate = AppTabWindow.prepare(window, toolbarIdentifier: "AnalysisServerToolbar",
                                               historyTarget: serverController, paneTarget: serverController)
        toolbarDelegate?.keepOwnSize(of: window, key: Self.ownSizeKey,
                                     firstSize: window.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size)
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

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The picture the tab shows before its name.
    static let tabSymbol = "icloud"

    /// Brings the window up — forward where it is, or as a tab beside
    /// `anchor` when closed — and reads the catalogue as it is now.
    func present(tabbedWith anchor: NSWindow?) {
        guard let window else { return }
        AppTabWindow.show(window, tabbedWith: anchor, symbol: Self.tabSymbol, title: L("Analysis Server"))
        serverController.refresh()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window else { return }
        AppTabWindow.dress(window, symbol: Self.tabSymbol, title: L("Analysis Server"))
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        AppTabWindow.shouldClose(sender) && serverController.mayClose(sender)
    }

    func windowWillClose(_ notification: Notification) { serverController.tabIsClosing() }
}
