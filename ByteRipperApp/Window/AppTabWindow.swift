import Cocoa
import Localization

/// A window that belongs to the app rather than to a file — the Agent window,
/// the Intel CPUID Lookup — shown as a tab beside the dumps, as the
/// Annotations window is (`NotesWindowController`).
///
/// There is one of each kind. Asked for while closed, it joins the tab bar of
/// the window it was asked from, or stands alone when no dump window is open;
/// asked for while open, it is brought forward where it is, in whichever
/// window that is. Closing it closes only the tab: what it shows belongs to
/// the app and goes on without it.
@MainActor
enum AppTabWindow {
    /// Makes `window` able to join the dumps' tab bar, with the toolbar the
    /// dumps' tabs have, item for item, so the bar keeps its shape whichever
    /// tab is in front. What acts on a dump is there and disabled; the
    /// Annotations button, the help book, the Agent button and — sent to
    /// `historyTarget` — Back and Forward work. The answer is the toolbar's
    /// delegate, which the caller keeps: a toolbar does not.
    static func prepare(_ window: NSWindow, toolbarIdentifier: String,
                        historyTarget: AnyObject? = nil) -> AppTabToolbar {
        window.tabbingIdentifier = MainWindowController.tabbingIdentifier
        if MainViewController.isRunningTests { window.tabbingMode = .disallowed }
        window.titleVisibility = .hidden
        let delegate = AppTabToolbar(historyTarget: historyTarget)
        let toolbar = NSToolbar(identifier: toolbarIdentifier)
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.delegate = delegate
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        return delegate
    }

    /// The Agent button on `window`'s toolbar while the agent service is on,
    /// after the help book as on the dumps' toolbars, filled while an agent
    /// is connected.
    static func syncAgentItem(in window: NSWindow?) {
        guard let toolbar = window?.toolbar else { return }
        let wanted = AgentService.shared?.isEnabled == true
        let shown = toolbar.items.firstIndex { $0.itemIdentifier == .agentWindow }
        if wanted, shown == nil, let help = toolbar.items.firstIndex(where: { $0.itemIdentifier == .help }) {
            toolbar.insertItem(withItemIdentifier: .agentWindow, at: help + 1)
            toolbar.insertItem(withItemIdentifier: .space, at: help + 1)
        } else if !wanted, let shown {
            toolbar.removeItem(at: shown)
            if shown > 0, toolbar.items[shown - 1].itemIdentifier == .space { toolbar.removeItem(at: shown - 1) }
        }
        let connected = (AgentService.shared?.connectionCount ?? 0) > 0
        for item in toolbar.items where item.itemIdentifier == .agentWindow {
            item.image = NSImage(systemSymbolName: AgentService.symbolName(connected: connected),
                                 accessibilityDescription: L("Agent"))
        }
    }

    /// Whether `window` is open: on screen, or a tab behind another.
    static func isOpen(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return window.isVisible
            || (window.tabGroup?.windows.count ?? 0) > 1 && window.tabGroup?.windows.contains(window) == true
    }

    /// Shows `window`: brought forward where it is, or — closed — as a tab
    /// beside `anchor`, the window it was asked from.
    static func show(_ window: NSWindow, tabbedWith anchor: NSWindow?, symbol: String, title: String) {
        if !isOpen(window), let anchor, anchor !== window, anchor.isVisible {
            anchor.addTabbedWindow(window, ordered: .above)
        }
        window.makeKeyAndOrderFront(nil)
        dress(window, symbol: symbol, title: title)
    }

    /// Puts `window` back at `position` among the tabs of the window `group`
    /// is — or on its own when `group` is empty.
    static func restore(_ window: NSWindow, at position: Int, among group: [NSWindow]) {
        let position = min(max(position, 0), group.count)
        if position > 0 {
            group[position - 1].addTabbedWindow(window, ordered: .above)
        } else if let first = group.first {
            first.addTabbedWindow(window, ordered: .below)
        }
        window.orderFront(nil)
    }

    /// The tab's title with the window's picture before the name. Given before
    /// the window is in a tab group it is dropped when the window joins one
    /// (measured on the Annotations tab), so it is given each time the window
    /// is shown or made key — and again when the picture or the title
    /// changes.
    static func dress(_ window: NSWindow, symbol: String, title: String) {
        let text = NSMutableAttributedString()
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: NSFont.smallSystemFontSize, weight: .regular)) {
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = NSRect(x: 0, y: -2, width: image.size.width, height: image.size.height)
            text.append(NSAttributedString(attachment: attachment))
            text.append(NSAttributedString(string: " "))
        }
        text.append(NSAttributedString(string: title))
        text.addAttribute(.font, value: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                          range: NSRange(location: 0, length: text.length))
        window.tab.attributedTitle = text
    }

    /// The last of the app's windows, closing, is the app quitting — answered
    /// as ⌘Q is, so a project or a restored session keeps it open. Returns
    /// whether `window` may close.
    static func shouldClose(_ window: NSWindow) -> Bool {
        guard let app = NSApp.delegate as? AppDelegate, app.keepsWindowsAtQuit,
              !app.isSwitchingProjects, app.windowControllers.isEmpty,
              !app.openAppTabWindows.contains(where: { $0 !== window }) else { return true }
        NSApp.terminate(nil)
        return false
    }
}

/// The toolbar of an app tab: the dumps' items (`MainWindowController.makeItem`),
/// those that act on a dump sent to a target that refuses them, so they are
/// drawn disabled.
@MainActor
final class AppTabToolbar: NSObject, NSToolbarDelegate {
    /// Where Back and Forward go: the Annotations window's own history, or
    /// nowhere in a tab that has none.
    private weak var historyTarget: AnyObject?
    private let inactive = InactiveToolbarTarget()

    init(historyTarget: AnyObject?) {
        self.historyTarget = historyTarget
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .space] + MainWindowController.defaultItemIdentifiers + [.agentWindow]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        MainWindowController.defaultItemIdentifiers
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let target: AnyObject = itemIdentifier == .historyNavigation ? historyTarget ?? inactive : inactive
        let item = MainWindowController.makeItem(itemIdentifier, target: target)
        // What is the app's works in any tab, with nothing here to ask: the
        // help book has no action to validate, and these windows are not the
        // controller a dump's toolbar asks.
        if [.notes, .help, .agentWindow].contains(itemIdentifier) {
            item?.autovalidates = false
            item?.isEnabled = true
        }
        return item
    }
}

/// What an app tab's dump items are sent to: it answers none of their
/// actions and refuses every validation, so the items and the controls in
/// them are disabled.
final class InactiveToolbarTarget: NSObject, NSToolbarItemValidation, NSMenuItemValidation {
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool { false }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { false }
}

/// The app tabs a workspace brings back, by the `kind` it records them under.
@MainActor
enum AppTabKind: String, CaseIterable {
    case agent
    case cpuidLookup

    /// The picture before the tab's name; the Agent tab's follows its
    /// connections (`AgentWindowController.tabSymbol`).
    var symbol: String {
        switch self {
        case .agent: return AgentService.symbolName(connected: false)
        case .cpuidLookup: return CPUIDLookupWindowController.tabSymbol
        }
    }

    /// The tab's name; the Agent tab's says its connections too
    /// (`AgentWindowController.tabTitle`).
    var title: String {
        switch self {
        case .agent: return L("Agent")
        case .cpuidLookup: return L("Intel CPUID Lookup")
        }
    }

    /// The windows of the kinds that have been made, for the recorder.
    static var madeWindows: [(kind: String, window: NSWindow)] {
        guard let app = NSApp.delegate as? AppDelegate else { return [] }
        return [(agent.rawValue, app.agentWindowIfMade), (cpuidLookup.rawValue, app.cpuidLookupWindowIfMade)]
            .compactMap { kind, window in window.map { (kind, $0) } }
    }
}
