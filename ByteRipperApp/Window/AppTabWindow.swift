import Cocoa
import Localization

/// A window that belongs to the app rather than to a file — the Agent window,
/// the Intel CPUID Lookup — shown as a tab beside the dumps, as the
/// Annotations window is (`NotesWindowController`).
///
/// There is one of each kind. Asked for, it joins the tab bar of the window it
/// was asked from — moved there from wherever it stands — or stands alone when
/// no such window is open. Closing it closes only the tab: what it shows
/// belongs to the app and goes on without it.
@MainActor
enum AppTabWindow {
    /// Makes `window` able to join the dumps' tab bar, with the toolbar the
    /// dumps' tabs have, item for item, so the bar keeps its shape whichever
    /// tab is in front. What acts on a dump is there and disabled; the
    /// Annotations button, the help book, the Agent button and — sent to
    /// `historyTarget` — Back and Forward work, and in a tab with a dock what
    /// acts on a dump is sent to `paneTarget`, for the panel in front. The answer is the toolbar's
    /// delegate, which the caller keeps: a toolbar does not.
    static func prepare(_ window: NSWindow, toolbarIdentifier: String,
                        historyTarget: AnyObject? = nil, paneTarget: AnyObject? = nil) -> AppTabToolbar {
        window.tabbingIdentifier = MainWindowController.tabbingIdentifier
        if AppModal.isRunningTests { window.tabbingMode = .disallowed }
        window.titleVisibility = .hidden
        let delegate = AppTabToolbar(historyTarget: historyTarget, paneTarget: paneTarget)
        let toolbar = NSToolbar(identifier: toolbarIdentifier)
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.delegate = delegate
        toolbar.centeredItemIdentifiers = [.appTabTitle]
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        delegate.followServer(on: toolbar)
        return delegate
    }

    /// The Agent button on `window`'s toolbar while the agent service is on,
    /// after the help book as on the dumps' toolbars, filled while an agent
    /// is connected.
    static func syncAgentItem(in window: NSWindow?) {
        guard let toolbar = window?.toolbar else { return }
        toolbar.syncAnalysisServerItem()
        let wanted = AgentService.shared?.isEnabled == true
        let shown = toolbar.items.firstIndex { $0.itemIdentifier == .agentWindow }
        if wanted, shown == nil, let place = toolbar.agentItemIndex {
            toolbar.insertItem(withItemIdentifier: .agentWindow, at: place)
            toolbar.insertItem(withItemIdentifier: .space, at: place)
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

    /// Shows `window` as a tab of `anchor`, the window it was asked from:
    /// moved there from wherever it stands — closed, a window of its own, a
    /// tab of another window — and brought forward. Without an anchor it is
    /// brought forward where it is, or stands alone.
    static func show(_ window: NSWindow, tabbedWith anchor: NSWindow?, symbol: String, title: String) {
        let joins = anchor.map { $0 !== window && $0.isVisible } ?? false
        // Opened on its own, it has its own size, not the frame it was last
        // saved with — a tab group's, when it was a tab; given before it is
        // ordered in, so it does not appear at one size and jump to another.
        if !window.isVisible, !joins {
            (window.toolbar?.delegate as? AppTabToolbar)?.giveOwnSize(window)
        }
        if let anchor, joins, anchor.tabGroup?.windows.contains(window) != true {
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
        (window.toolbar?.delegate as? AppTabToolbar)?.show(symbol: symbol, title: title, in: window)
    }

    /// File ▸ Close Window over a tab that holds no dump: `window` and every
    /// tab beside it, each asked in the ordinary way.
    static func closeEveryTab(with window: NSWindow?) {
        guard let window else { return }
        for tab in window.tabGroup?.windows ?? [window] { tab.performClose(nil) }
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
/// drawn disabled; those only two dumps or a pane give a meaning to are left
/// out (`itemIdentifiers`).
@MainActor
final class AppTabToolbar: NSObject, NSToolbarDelegate {
    /// Where Back and Forward go: the Annotations window's own history, or
    /// nowhere in a tab that has none.
    private weak var historyTarget: AnyObject?
    /// Where the commands of a pane go: the tab whose panels they act on, or
    /// nowhere in a tab with no dock.
    private weak var paneTarget: AnyObject?
    private let inactive = InactiveToolbarTarget()

    /// The tab's picture and name, shown in the toolbar while the tab bar is
    /// hidden — the window holding this tab alone — since nothing else then
    /// says what the window is.
    private let titleLabel = NSTextField(labelWithString: "")
    private var titleItem: NSToolbarItem?
    /// The tab group whose tab bar is followed, and the observations of it.
    private weak var followedGroup: NSWindowTabGroup?
    private var observations: [NSKeyValueObservation] = []
    /// Whether the window was last seen sharing its tab group with others.
    private var wasAmongOthers = false
    /// Called when the tab is taken out of a window of several tabs into a
    /// window of its own — dragged out, or Move Tab to New Window — and not
    /// when the other tabs close around it.
    var detached: ((NSWindow) -> Void)?
    /// Where the size the window last had standing alone is kept, and the
    /// size it has before there is one (`keepOwnSize`).
    private var ownSizeKey: String?
    private var firstSize = NSSize.zero
    private var resizeObserver: NSObjectProtocol?
    private var serverObserver: NSObjectProtocol?

    /// Keeps the analysis server's sign on `toolbar`, as the dumps' have it.
    func followServer(on toolbar: NSToolbar) {
        serverObserver = NotificationCenter.default.addObserver(
            forName: CodeAnalysisLocation.didChange, object: nil, queue: .main
        ) { [weak toolbar] _ in
            MainActor.assumeIsolated { toolbar?.syncAnalysisServerItem() }
        }
        toolbar.syncAnalysisServerItem()
    }

    /// Keeps the size `window` has standing alone, as the person resizes it
    /// — never one a tab group gave it — under `key`, and gives it back when
    /// the tab is taken out into a window of its own, rather than leave it
    /// the size of the window it was a tab of. `firstSize` is the window's
    /// size before it has been resized alone.
    func keepOwnSize(of window: NSWindow, key: String, firstSize: NSSize) {
        ownSizeKey = key
        self.firstSize = firstSize
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window, let key = self.ownSizeKey,
                      (window.tabGroup?.windows.count ?? 1) <= 1 else { return }
                UserDefaults.standard.set(NSStringFromSize(window.frame.size), forKey: key)
            }
        }
        detached = { [weak self] window in self?.giveOwnSize(window) }
    }

    /// The size the window last had of its own, or the first one, given to
    /// the tab taken out into a window — its top left corner kept, within
    /// the screen.
    func giveOwnSize(_ window: NSWindow) {
        guard let key = ownSizeKey else { return }
        let size = UserDefaults.standard.string(forKey: key).map(NSSizeFromString)
            .flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } ?? firstSize
        var frame = window.frame
        frame.origin.y += frame.height - size.height
        frame.size = size
        if let room = (window.screen ?? NSScreen.main)?.visibleFrame {
            frame.size.width = min(frame.width, room.width)
            frame.size.height = min(frame.height, room.height)
            frame.origin.x = min(max(frame.minX, room.minX), room.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, room.minY), room.maxY - frame.height)
        }
        window.setFrame(frame, display: true)
    }

    deinit {
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        if let serverObserver { NotificationCenter.default.removeObserver(serverObserver) }
    }

    init(historyTarget: AnyObject?, paneTarget: AnyObject? = nil) {
        self.historyTarget = historyTarget
        self.paneTarget = paneTarget
        // One line, cut short with an ellipsis where the room ends: a second
        // line has no room in the toolbar, and wrapping lifted the first out
        // of its place.
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.usesSingleLineMode = true
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.wraps = false
        titleLabel.cell?.truncatesLastVisibleLine = true
        // The toolbar gives the label what room it has; the name stands in
        // the middle of it.
        titleLabel.alignment = .center
        // Below the fitting-size priority, so the toolbar may take the label
        // down to its least width rather than push a button out.
        titleLabel.setContentCompressionResistancePriority(.init(40), for: .horizontal)
        titleLabel.setContentHuggingPriority(.init(40), for: .horizontal)
        titleLabel.setAccessibilityRole(.staticText)
        // It gives way before a button does: a long name is cut short. Set
        // once: the item is made again each time the title comes back.
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            titleLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 24),
            titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
        ])
    }

    /// The window's picture and name for the toolbar's title, and the title
    /// put in or taken out as the tab bar is hidden or shown.
    func show(symbol: String, title: String, in window: NSWindow) {
        let text = NSMutableAttributedString()
        let font = NSFont.titleBarFont(ofSize: NSFont.systemFontSize)
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .regular)) {
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = NSRect(x: 0, y: font.descender, width: image.size.width, height: image.size.height)
            text.append(NSAttributedString(attachment: attachment))
            text.append(NSAttributedString(string: " "))
        }
        text.append(NSAttributedString(string: title))
        // An attributed string's own paragraph style is what the field obeys:
        // without one it wraps, whatever the field's line break mode says.
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .center
        text.addAttributes([.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph],
                           range: NSRange(location: 0, length: text.length))
        titleLabel.attributedStringValue = text
        titleLabel.setAccessibilityLabel(title)
        follow(window)
    }

    /// Whether the toolbar shows the title now, for tests.
    var showsTitle: Bool { titleItem.map { item in item.toolbar?.items.contains(item) == true } ?? false }
    /// The title's text, for tests.
    var titleText: String { titleLabel.stringValue }

    /// Puts the title in the toolbar while `window`'s tab bar is hidden, and
    /// takes it out while it is shown — following the tab group the window is
    /// in now, which changes when the tab is dragged to another window.
    private func follow(_ window: NSWindow) {
        let alone = (window.tabGroup?.windows.count ?? 1) <= 1
        // A tab taken out gets a group of its own; one whose neighbours
        // closed stays in the group it was in.
        // A tab closed leaves its group too, and is not moved out.
        let movedOut = followedGroup != nil && followedGroup !== window.tabGroup && wasAmongOthers && alone
            && window.isVisible
        wasAmongOthers = !alone
        if followedGroup !== window.tabGroup {
            followedGroup = window.tabGroup
            observations = []
            if let group = window.tabGroup {
                let resync: () -> Void = { [weak self, weak window] in
                    DispatchQueue.main.async { if let window { self?.follow(window) } }
                }
                observations = [
                    group.observe(\.isTabBarVisible) { _, _ in resync() },
                    group.observe(\.windows) { _, _ in resync() },
                ]
            }
        }
        if movedOut { detached?(window) }
        guard let toolbar = window.toolbar else { return }
        let wanted = !(window.tabGroup?.isTabBarVisible ?? false)
        let shown = toolbar.items.firstIndex { $0.itemIdentifier == .appTabTitle }
        if wanted, shown == nil,
           let gap = toolbar.items.firstIndex(where: { $0.itemIdentifier == .flexibleSpace }) {
            toolbar.insertItem(withItemIdentifier: .flexibleSpace, at: gap + 1)
            toolbar.insertItem(withItemIdentifier: .appTabTitle, at: gap + 1)
        } else if !wanted, let shown {
            toolbar.removeItem(at: shown)
            if shown < toolbar.items.count, toolbar.items[shown].itemIdentifier == .flexibleSpace {
                toolbar.removeItem(at: shown)
            }
        }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .space] + MainWindowController.defaultItemIdentifiers + [.analysisServer, .agentWindow, .appTabTitle]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.itemIdentifiers
    }

    /// The dumps' items less those that only ever mean something beside two
    /// dumps or in a pane — the differences, the pane arrangement, the
    /// minimap — and the spaces between them: the help book at the right.
    static let itemIdentifiers: [NSToolbarItem.Identifier] = {
        let dropped: Set<NSToolbarItem.Identifier> = [.diffNavigation, .paneLayout, .toggleMinimap]
        let ids = MainWindowController.defaultItemIdentifiers.filter { !dropped.contains($0) }
        // A space left at the end, before another, or after the flexible
        // space goes too.
        var kept: [NSToolbarItem.Identifier] = []
        for (index, id) in ids.enumerated() {
            let next = index + 1 < ids.count ? ids[index + 1] : nil
            if id == .space, next == nil || next == .space || next == .flexibleSpace || kept.last == .flexibleSpace {
                continue
            }
            kept.append(id)
        }
        return kept
    }()

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if itemIdentifier == .appTabTitle {
            let item = NSToolbarItem(itemIdentifier: .appTabTitle)
            item.view = titleLabel
            item.label = ""
            titleItem = item
            return item
        }
        let target: AnyObject
        switch itemIdentifier {
        case .historyNavigation: target = historyTarget ?? inactive
        case .goTo, .find, .segments, .tools, .toggleMinimap: target = paneTarget ?? inactive
        default: target = inactive
        }
        let item = MainWindowController.makeItem(itemIdentifier, target: target)
        // What is the app's works in any tab, with nothing here to ask: the
        // help book has no action to validate, and these windows are not the
        // controller a dump's toolbar asks.
        if [.notes, .help, .analysisServer, .agentWindow].contains(itemIdentifier) {
            item?.autovalidates = false
            item?.isEnabled = true
        }
        return item
    }
}

extension NSToolbarItem.Identifier {
    /// The window's picture and name, in an app tab's toolbar while its tab
    /// bar is hidden (`AppTabToolbar`).
    static let appTabTitle = NSToolbarItem.Identifier("AppTabTitle")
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
    case analysisServer

    /// The picture before the tab's name; the Agent tab's follows its
    /// connections (`AgentWindowController.tabSymbol`).
    var symbol: String {
        switch self {
        case .agent: return AgentService.symbolName(connected: false)
        case .cpuidLookup: return CPUIDLookupWindowController.tabSymbol
        case .analysisServer: return AnalysisServerWindowController.tabSymbol
        }
    }

    /// The tab's name; the Agent tab's says its connections too
    /// (`AgentWindowController.tabTitle`).
    var title: String {
        switch self {
        case .agent: return L("Agent")
        case .cpuidLookup: return L("Intel CPUID Lookup")
        case .analysisServer: return L("Analysis Server")
        }
    }

    /// The windows of the kinds that have been made, for the recorder.
    static var madeWindows: [(kind: String, window: NSWindow)] {
        guard let app = NSApp.delegate as? AppDelegate else { return [] }
        return [(agent.rawValue, app.agentWindowIfMade), (cpuidLookup.rawValue, app.cpuidLookupWindowIfMade),
                (analysisServer.rawValue, app.analysisServerWindowIfMade)]
            .compactMap { kind, window in window.map { (kind, $0) } }
    }
}
