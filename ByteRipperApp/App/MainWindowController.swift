import AppPalette
import Cocoa
import HelpUI
import Localization

final class MainWindowController: NSWindowController {
    /// Shared by every window the app makes, so any two of them can be tabs of
    /// each other. AppKit refuses to tab windows whose identifiers differ.
    static let tabbingIdentifier = "dev.maxik.ByteRipper.main"

    let mainViewController: MainViewController

    /// The window toolbar's Prev/Next Difference group (two default items in
    /// one joined block, pinned to the toolbar's right edge). Held so the
    /// delegate can hand it out.
    private(set) var diffNavigationGroup: NSToolbarItemGroup?

    /// The toolbar's Back / Forward pair (§10.6), Finder's chevrons, between
    /// the Tools pull-down and Go To.
    private(set) var historyNavigationGroup: NSToolbarItemGroup?

    /// The toolbar's minimap toggle button (the "sidebar.right" item at the
    /// far right, past a standard space). Held so the delegate can hand it out.
    private(set) var minimapToggleItem: NSToolbarItem?

    /// The toolbar's "Files are identical" badge — a green checkmark plus a
    /// label, shown in place of the Prev/Next Difference block when the
    /// comparison index has no differences. A custom view: the toolbar is
    /// icon-only, so a standard item would not render the text. Held so the
    /// delegate can hand it out.
    private(set) var filesIdenticalItem: NSToolbarItem?

    /// The toolbar's document commands (§24.1) and its one stateful control
    /// (§24.2), plus the pane-layout toggle. Built on first request and cached
    /// the way the difference block is: the delegate must hand out one fixed
    /// instance per identifier, and a test reads the live control back through
    /// these handles.
    private(set) var goToItem: NSToolbarItem?
    private(set) var findItem: NSToolbarItem?
    private(set) var segmentsItem: NSToolbarItem?
    /// The Annotations button, and the count of the agent's notes nobody has
    /// looked at on its corner (`syncNotesBadge`).
    private(set) var notesItem: NSToolbarItem?
    let notesBadge = NotesCountBadge()
    private(set) var wordSizeItem: NSToolbarItem?
    private(set) var paneLayoutItem: NSToolbarItem?
    private(set) var helpItem: NSToolbarItem?
    /// The Agent button: in the toolbar only while the agent service is on
    /// (`MainViewController.syncAgentToolbarItem`).
    private(set) var agentWindowItem: NSToolbarItem?
    /// The analysis server's state: in the toolbar only while the analyses
    /// are kept on a server (`NSToolbar.syncAnalysisServerItem`).
    private(set) var analysisServerItem: NSToolbarItem?
    /// The red dot that blinks on it while an agent is at work.
    let agentBadge = AgentActivityBadge()
    /// The Tools pull-down (Design/TOOL_MODULES_PLAN.md): the wrench, and the
    /// name of the tool-module the tab is on.
    private(set) var toolsItem: NSToolbarItem?

    /// The name this window's frame is saved under, or nil for a window that
    /// does not save one.
    ///
    /// Only one window can own a given autosave name — a second window writing
    /// to the same key would fight the first over one saved frame — so the
    /// window the app opens at launch keeps `"MainWindow"` and every later
    /// window is cascaded off its predecessor instead (§3.1).
    private let frameAutosaveName: String?

    /// Whether the window found a frame saved under its autosave name — the
    /// launch window returning to where it was left. Any other window is
    /// placed by the cascade.
    private var restoresFrame = false

    init(frameAutosaveName: String? = "MainWindow") {
        self.frameAutosaveName = frameAutosaveName
        let controller = MainViewController()
        // The launch width fits one pane's hex grid at the saved word size
        // (§3.1); the height is the standard default. The frame
        // is autosaved, so a subsequent launch restores the user's latest size
        // and position — but `showWindow` re-fits the width to the settings.
        let window = AppWindow(
            contentRect: NSRect(x: 0, y: 0, width: MainViewController.launchContentWidth(), height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        // The window is named after what it holds, and it opens holding
        // nothing; from here on the view controller keeps the name current.
        window.title = controller.windowTitle
        // The app name in the title bar is redundant — the toolbar occupies the
        // whole title bar — so hide the title text. The title stays set for the
        // Window menu, Mission Control, etc. (§10.3).
        window.titleVisibility = .hidden
        // Every window the app makes carries the same tabbing identifier, which
        // is what lets one be added to another as a tab, and what makes ⌘T and
        // the tab bar's + button offer to do it.
        window.tabbingIdentifier = Self.tabbingIdentifier
        // Except under test: a dozen classes build a window, and with automatic
        // tabbing on they would silently merge into one window's tab group,
        // changing what `frame`, key-window and close mean for every one of
        // them. A test that wants two windows tabbed joins them itself.
        if MainViewController.isRunningTests {
            window.tabbingMode = .disallowed
        }
        window.contentViewController = controller
        window.delegate = controller
        mainViewController = controller
        super.init(window: window)
        // After `super.init(window:)`, never before it: taking ownership of a
        // window clears the name it was carrying, so a name set in the lines
        // above is silently dropped and nothing is ever autosaved.
        if let frameAutosaveName {
            window.setFrameAutosaveName(frameAutosaveName)
            restoresFrame = window.setFrameUsingName(frameAutosaveName)
        }
        buildToolbar()
        // The toolbar exists only now, so the mode's effect on it has to be
        // applied once here: the difference block is in the default items and
        // the window opens with no file (§10.3).
        controller.syncDiffNavigationToolbarItem()
        // The release notes come from github.com after the window is up.
        controller.onEmptyStateHeightChange = { [weak self] in self?.refitToEmptyState() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The tab bar's + button.
    ///
    /// AppKit looks for this along the *window's* responder chain, which ends at
    /// the window controller — the app delegate is past the end of it, so
    /// implementing it there alone left the + button with nothing to call.
    override func newWindowForTab(_ sender: Any?) {
        _ = mainViewController.makeSiblingTab?()
    }

    /// The launch width: the fit for one pane's hex grid at the saved word size
    /// (§3.1), capped at the screen's visible width so the window never opens
    /// wider than its screen.
    private var launchWidth: CGFloat {
        min(MainViewController.launchContentWidth(),
            (window?.screen ?? NSScreen.main)?.visibleFrame.width ?? MainViewController.launchContentWidth())
    }

    /// The tallest a window may open: its screen's visible height. The
    /// landing screen decides the height, and a screen too short for it gets
    /// all the height there is rather than a fraction of it.
    private var maxLaunchHeight: CGFloat {
        (window?.screen ?? NSScreen.main)?.visibleFrame.height.rounded(.down) ?? .greatestFiniteMagnitude
    }

    /// The launch height: the one at which the landing screen fits at the
    /// window's present width, with the same air above and below it
    /// (`EmptyStateView.fittingWindowHeight`), capped at `maxLaunchHeight`.
    /// The window opens empty, so the landing screen is what it is sized for.
    private var launchHeight: CGFloat {
        min(mainViewController.emptyStateFittingWindowHeight() ?? 720, maxLaunchHeight)
    }

    /// The height the window was last fitted to the landing screen. While the
    /// window still has it, nobody has resized the window since, and a change
    /// in what the screen shows may fit it again.
    private var fittedHeight: CGFloat?

    /// Sizes the window once it is on screen.
    ///
    /// A window comes up with a degenerate frame — measured at 1×84 — whether or
    /// not it has an autosaved one, so the repair below is not about the saved
    /// frame at all: it is the branch that has been giving every window its
    /// size all along. An autosaved frame adds two more ways to arrive
    /// unusable (saved during a headless launch, or on a monitor disconnected
    /// since), and the same repair covers them. The corrected frame is then
    /// saved on close, replacing the bad one.
    ///
    /// A frame that *is* usable keeps its position and its top edge. The size
    /// is the launch size either way: the width re-fits one pane's hex grid at
    /// the saved word size, so a new word size shows up on the next launch
    /// (§3.1), and the height fits the landing screen at that width. The pane
    /// arrangement does not enter into it — the window opens empty.
    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        // The count of unseen notes goes on the button once the toolbar has
        // drawn it.
        DispatchQueue.main.async { [weak self] in self?.syncNotesBadge() }
        guard let window else { return }
        // A window that has joined another as a tab wears that window's frame.
        // Sizing or placing it here would resize the whole tab group, and the
        // tab has no size of its own to want.
        if let group = window.tabGroup, group.windows.count > 1 { return }
        // Only the launch window restores a frame. A later one, and a launch
        // window whose frame is unusable, steps down and right off the window
        // in front, as a Mac document window does. `NSWindowController` would
        // cascade only a window loaded from a nib, never one made in code, so
        // the step is taken here, at the size the window is fitted to.
        if !restoresFrame || window.frame.width < 200 || window.frame.height < 200
            || !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) {
            // The width first: the landing screen's bottom row is laid out by
            // it, and the height is measured from that layout.
            window.setFrame(NSRect(origin: window.frame.origin,
                                   size: NSSize(width: launchWidth, height: maxLaunchHeight)), display: false)
            cascade(NSSize(width: launchWidth, height: launchHeight))
            fittedHeight = window.frame.height
            return
        }
        var frame = window.frame
        frame.size.width = launchWidth
        window.setFrame(frame, display: false)
        setHeight(launchHeight, keepingTopOf: frame)
    }

    /// A window opened for files the Dock or the Finder handed over: sized as
    /// Window ▸ Zoom sizes it — the width to the hex grids and the panels
    /// beside them, the height to the dump — within its screen's visible
    /// area, which leaves out the menu bar and the Dock. Its top-left corner
    /// stays where the cascade put it, unless the new size would carry the
    /// window past the visible area.
    func fitToFiles() {
        guard let window, let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        if let group = window.tabGroup, group.windows.count > 1 { return }
        window.contentView?.layoutSubtreeIfNeeded()
        let size = mainViewController.windowWillUseStandardFrame(window, defaultFrame: window.frame).size
        place(size, topLeft: NSPoint(x: window.frame.minX, y: window.frame.maxY), in: visible)
    }

    /// The app's windows, front to back, as the window server orders them.
    /// A test names the order itself: which window a background test host
    /// finds in front is the system's choice, not the app's logic.
    static var windowsFrontToBack: () -> [NSWindow] = { NSApp.orderedWindows }

    /// The dump window in front of this one, which a new window steps off.
    private var windowInFront: NSWindow? {
        Self.windowsFrontToBack().first { other in
            other !== window && other.isVisible && !other.isMiniaturized
                && other.windowController is MainWindowController
        }
    }

    /// Gives the window `size` and puts its top-left one cascade step down and
    /// right of the window in front — the step `cascadeTopLeft(from:)` takes,
    /// the one every Mac document window takes. With no window in front, the
    /// step is taken from the top-left corner of the visible area.
    private func cascade(_ size: NSSize) {
        guard let window else { return }
        let front = windowInFront
        guard let visible = (front?.screen ?? window.screen ?? NSScreen.main)?.visibleFrame else { return }
        window.setFrame(NSRect(origin: window.frame.origin, size: capped(size, to: visible)), display: false)
        let from = front.map { NSPoint(x: $0.frame.minX, y: $0.frame.maxY) }
            ?? NSPoint(x: visible.minX, y: visible.maxY)
        // Placed at that point, the window answers with the point one step on.
        let topLeft = window.cascadeTopLeft(from: from)
        place(size, topLeft: topLeft, in: visible)
    }

    /// `size`, no larger than `visible`.
    private func capped(_ size: NSSize, to visible: NSRect) -> NSSize {
        NSSize(width: min(size.width, visible.width).rounded(.down),
               height: min(size.height, visible.height).rounded(.down))
    }

    /// Gives the window `size` with its top-left at `topLeft`, within the
    /// visible area, which leaves out the menu bar and the Dock. A window that
    /// would reach past the area's right edge starts again at its left, and
    /// one that would reach below its bottom — under a Dock there — starts
    /// again at its top, as AppKit's own cascade does.
    private func place(_ size: NSSize, topLeft: NSPoint, in visible: NSRect) {
        guard let window else { return }
        let size = capped(size, to: visible)
        var topLeft = topLeft
        if topLeft.x + size.width > visible.maxX || topLeft.x < visible.minX { topLeft.x = visible.minX }
        if topLeft.y - size.height < visible.minY || topLeft.y > visible.maxY { topLeft.y = visible.maxY }
        window.setFrame(NSRect(x: topLeft.x.rounded(), y: (topLeft.y - size.height).rounded(),
                               width: size.width, height: size.height), display: true)
    }

    /// Fits the window to the landing screen again when what the screen shows
    /// has changed and the window is still at the height it was fitted to.
    /// A window someone has resized keeps their size.
    private func refitToEmptyState() {
        guard let window, let fittedHeight, abs(window.frame.height - fittedHeight) < 1 else { return }
        if let group = window.tabGroup, group.windows.count > 1 { return }
        let height = launchHeight
        guard abs(height - window.frame.height) >= 1 else { return }
        setHeight(height, keepingTopOf: window.frame)
    }

    /// Gives `frame` the height, its top edge staying put, and keeps it on the
    /// visible screen — the fitted width may be wider than the restored one,
    /// and the height taller.
    private func setHeight(_ height: CGFloat, keepingTopOf frame: NSRect) {
        guard let window else { return }
        var frame = frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        if let visible = window.screen?.visibleFrame {
            frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.width)
            frame.origin.y = max(min(frame.origin.y, visible.maxY - frame.height), visible.minY)
        }
        window.setFrame(frame, display: true)
        fittedHeight = window.frame.height
    }

    // MARK: - Toolbar

    /// Builds the window toolbar (§10.3 navigation). The Prev/Next Difference
    /// block sits pinned to the right edge — a flexible space fills everything
    /// to its left (§10.3).
    private func buildToolbar() {
        // A per-window identifier, not a shared "MainToolbar": AppKit
        // implicitly synchronises toolbars that share an identifier, so
        // inserting or removing an item in one window propagates to every other
        // window's toolbar. Those siblings hold a different item list, and the
        // index that travels with the mutation is out of bounds for it —
        //   Invalid parameter not satisfying: index>=0 && index<[_currentItems count]
        // raised from -[NSToolbar _itemAtIndex:] (§10.3, the arrows/badge swap).
        // Nothing is lost by making it unique: the layout is fixed in code and
        // `autosavesConfiguration` is off, so there is no configuration to share.
        let toolbar = NSToolbar(identifier: "MainToolbar-\(UUID().uuidString)")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        // Fixed item layout — never autosave a reordered/customized copy of the
        // default identifiers below, so the flexible-space-first order that
        // pins the diff block to the right edge can't be displaced by a saved
        // configuration.
        toolbar.autosavesConfiguration = false
        window?.toolbar = toolbar
        window?.toolbarStyle = .unified
    }

    /// The Prev/Next Difference toolbar group: two default toolbar items (the
    /// system backward/forward icons for previous/next) joined in one expanded
    /// block, targeting `mainViewController` directly. Unlike the menu bar, a
    /// toolbar belongs to one window, so its items can address that window's
    /// controller and skip the responder chain (§10.3).
    static func makeDiffNavigationGroup(target: AnyObject?) -> NSToolbarItemGroup {
        func navItem(_ identifier: NSToolbarItem.Identifier, _ symbol: String,
                     _ label: String, _ phrase: String, _ action: Selector) -> NSToolbarItem {
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.label = label
            item.target = target
            item.action = action
            // These two had no tooltip at all while every other toolbar button
            // had one — the drift `ControlHelp` exists to end. The name stays
            // the short word the toolbar shows.
            ControlHelp.describe(item, name: label, tooltip: phrase)
            return item
        }
        let group = NSToolbarItemGroup(itemIdentifier: .diffNavigation)
        group.subitems = [
            navItem(.previousDifference, "backward", L("Prev Diff"),
                    L("Go to the previous difference between the files"),
                    #selector(MainViewController.previousDifference)),
            navItem(.nextDifference, "forward", L("Next Diff"),
                    L("Go to the next difference between the files"),
                    #selector(MainViewController.nextDifference)),
        ]
        group.controlRepresentation = .expanded
        return group
    }

    /// Back and Forward through the tab's navigation history (§10.6): the
    /// chevrons Finder has for the same two commands, joined in one block.
    // help: toolbar.history
    /// Back and Forward, sent to `target`: the tab's controller here, the
    /// Annotations window's own in its toolbar (`NotesWindowController`).
    static func makeHistoryNavigationGroup(target: AnyObject?) -> NSToolbarItemGroup {
        func navItem(_ identifier: NSToolbarItem.Identifier, _ symbol: String,
                     _ label: String, _ phrase: String, _ action: Selector) -> NSToolbarItem {
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.label = label
            item.target = target
            item.action = action
            ControlHelp.describe(item, name: label, tooltip: phrase)
            return item
        }
        let group = NSToolbarItemGroup(itemIdentifier: .historyNavigation)
        group.subitems = [
            navItem(.navigateBack, "chevron.left", L("Back"),
                    L("Go back to where the last jump left"),
                    #selector(MainViewController.navigateBack)),
            navItem(.navigateForward, "chevron.right", L("Forward"),
                    L("Go forward to where Back left"),
                    #selector(MainViewController.navigateForward)),
        ]
        group.label = L("Back/Forward")
        group.paletteLabel = L("Back/Forward")
        group.controlRepresentation = .expanded
        return group
    }

    /// The "Files are identical" badge item: a green checkmark and a label in a
    /// view that sizes to its content. The toolbar is icon-only, so the text
    /// must live in a custom view — a standard item's label would not render.
    private func makeFilesIdenticalItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .filesIdentical)
        item.label = L("Files are identical")
        item.paletteLabel = L("Files are identical")
        item.view = makeFilesIdenticalBadgeView()
        return item
    }

    /// The badge's view: a green `checkmark.circle.fill` beside a
    /// "Files are identical" label, laid out horizontally and sized to fit so
    /// the toolbar lays the item out at its natural width.
    private func makeFilesIdenticalBadgeView() -> NSView {
        let container = NSView()

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.image = NSImage(systemSymbolName: "checkmark.circle.fill",
                             accessibilityDescription: L("Files are identical"))
        icon.contentTintColor = SemanticColors.good
        icon.imageScaling = .scaleProportionallyUpOrDown

        let label = NSTextField(labelWithString: L("Files are identical"))
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        label.textColor = .labelColor

        container.addSubview(icon)
        container.addSubview(label)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            // The container is as tall as the label and as wide as icon + gap +
            // label — fully determined, so the toolbar sizes the item to it.
            container.heightAnchor.constraint(equalTo: label.heightAnchor),
        ])
        container.setAccessibilityLabel(L("Files are identical"))
        return container
    }

    /// A plain icon button in the toolbar: an image, a tooltip, and the routing
    /// the menu items use — straight at `mainViewController`, which resolves the
    /// active pane and answers validation (§24.1).
    static func makeCommandItem(_ identifier: NSToolbarItem.Identifier,
                                symbol: String,
                                label: String,
                                toolTip: String,
                                action: Selector,
                                target: AnyObject?) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.label = label
        item.paletteLabel = label
        ControlHelp.describe(item, name: label, tooltip: toolTip)
        item.target = target
        item.action = action
        return item
    }

    /// The word-size control: a menu button naming the size in force — "2
    /// Bytes", not a bare digit, so the number is readable as a word size
    /// without a label the icon-only toolbar would not draw (§24.2). A menu
    /// rather than four visible segments because four segments were the widest
    /// thing in the toolbar for a setting that is chosen and then left alone.
    static func makeWordSizeItem(target: AnyObject?) -> NSToolbarItem {
        let item = ControlToolbarItem(itemIdentifier: .wordSize)
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.bezelStyle = .toolbar
        for size in WordSize.allCases {
            button.addItem(withTitle: size.title)
            // The tag carries the size, so the action reads it from the button
            // the same way it reads it from a menu item (§6).
            button.lastItem?.tag = size.rawValue
        }
        button.selectItem(withTag: WordSize.current.rawValue)
        button.target = target
        button.action = #selector(MainViewController.setWordSize(_:))
        button.sizeToFit()
        button.setAccessibilityLabel(L("Word Size"))
        item.view = button
        item.label = L("Word Size")
        item.paletteLabel = L("Word Size")
        ControlHelp.describe(item, L("Bytes per word in the hex grid"))
        item.target = target
        item.action = #selector(MainViewController.setWordSize(_:))
        return item
    }

    /// The Tools pull-down: the wrench, and beside it the name of the
    /// tool-module this tab is on — "Tools" until one is picked
    /// (`Design/TOOL_MODULES_PLAN.md`).
    ///
    /// A view-backed pull-down for the reason the word-size control is one: the
    /// toolbar is icon-only, so it draws no label, and a wrench alone would say
    /// that tool-modules exist without saying which one is running. The name is
    /// the whole point of the item — the panel below can be scrolled away or
    /// closed while a session is still bound to a pane.
    ///
    /// The menu is `MainMenu.makeToolsMenu()`, the same builder the menu bar
    /// uses, so the two can never offer different lists. A pull-down shows its
    /// FIRST item rather than a selection, so a title row is inserted at the
    /// top and the rest are the choices; the title is refreshed in validation,
    /// where the checkmarks are set too.
    static func makeToolsItem(target: AnyObject?) -> NSToolbarItem {
        let item = ControlToolbarItem(itemIdentifier: .tools)
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.bezelStyle = .toolbar
        let menu = MainMenu.makeToolsMenu()
        for row in menu.items { row.target = target }
        let title = NSMenuItem(title: MainWindowController.noToolTitle, action: nil, keyEquivalent: "")
        title.image = NSImage(systemSymbolName: "wrench.and.screwdriver",
                              accessibilityDescription: L("Tools"))
        menu.insertItem(title, at: 0)
        button.menu = menu
        button.sizeToFit()
        button.setAccessibilityLabel(L("Tools"))
        item.view = button
        item.label = L("Tools")
        item.paletteLabel = L("Tools")
        ControlHelp.describe(item, L("The tool-module this tab is working with"))
        item.target = target
        item.action = #selector(MainViewController.activateTool(_:))
        return item
    }

    /// What the pull-down says when no tool-module is running: its own name.
    ///
    /// The item always says what it holds — the name of the tool-module in
    /// force, or "Tools" while there is none. A wrench on its own is a picture
    /// the reader has to recognise before they can use it, and this is the one
    /// item in the toolbar whose whole job is naming what the tab is working
    /// with; going blank at rest is exactly when it is least obvious.
    /// Computed, not stored: a `static let` would freeze the word at first
    /// touch, and the language is settled before the toolbar is built.
    static var noToolTitle: String { L("Tools") }

    /// The pane-layout toggle (§24.3). The icon and the tooltip name the
    /// arrangement the click will produce, and both are refreshed on every
    /// validation pass — the values here are only the ones it starts with.
    static func makePaneLayoutItem(target: AnyObject?) -> NSToolbarItem {
        makeCommandItem(
            .paneLayout,
            symbol: LayoutSettings.isVertical ? "square.split.1x2" : "square.split.2x1",
            label: L("Pane Layout"),
            toolTip: LayoutSettings.isVertical ? L("Stack the panes") : L("Place the panes side by side"),
            action: #selector(MainViewController.togglePaneLayout),
            target: target
        )
    }

    /// The Help pull-down: a question mark, and under it the same doors the
    /// Help menu opens.
    ///
    /// A pull-down rather than a plain button because the book has more than
    /// one starting point and picking the right one is most of the value. The
    /// menu is `MainMenu.makeHelpMenu()`, the same builder the menu bar uses,
    /// so the toolbar can never offer a shorter list; a fresh instance each
    /// time, because one `NSMenu` cannot hang in two places at once.
    ///
    /// `NSMenuToolbarItem` rather than the view-backed pull-down the Tools item
    /// uses (§24.2). Tools is a view because it has to show the NAME of the
    /// tool-module in force; this one has only an icon to show, and an
    /// `NSPopUpButton` with an empty title is as wide as one with a word in it
    /// — wide enough to push the minimap toggle into the overflow menu at the
    /// width the window opens at (measured, `testTheWholeToolbarFitsTheLaunchWidth`).
    ///
    /// No target and no action: this is the one item with nothing to validate,
    /// since the book is there whatever the window holds.
    /// Window ▸ Agent: opens the Agent window, or brings it forward when it
    /// is open already. The icon is the Agent tab's in Settings, filled while
    /// an agent is connected (`MainViewController.syncAgentToolbarItem`).
    // help: toolbar.agent
    /// Also the Annotations window's (`NotesWindowController`).
    static func makeAgentWindowItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .agentWindow)
        item.image = NSImage(systemSymbolName: AgentService.symbolName(connected: false),
                             accessibilityDescription: L("Agent"))
        item.label = L("Agent")
        item.paletteLabel = L("Agent")
        ControlHelp.describe(item, L("Show the Agent window"))
        item.target = NSApp.delegate
        item.action = #selector(AppDelegate.showAgentWindow(_:))
        return item
    }

    /// The Annotations button, right after Segments: the Annotations window,
    /// as a tab of this window when it is closed. A plain item, drawn by the
    /// toolbar as Segments and Find are — a button in a view of its own is
    /// drawn smaller than they are.
    // help: toolbar.notes
    /// In an app tab (`AppTabWindow`) it goes to the app, which has no
    /// navigation history to step through.
    static func makeNotesItem(target: AnyObject?) -> NSToolbarItem {
        let inTab = target is MainViewController
        return makeCommandItem(.notes, symbol: NotesSymbol.name, label: L("Annotations"),
                               toolTip: L("Show the Annotations window"),
                               action: inTab ? #selector(MainViewController.showNotesWindow(_:))
                                   : #selector(AppDelegate.showNotesWindow(_:)),
                               target: inTab ? target : NSApp.delegate)
    }

    /// The count of the agent's notes nobody has looked at, on the corner of
    /// the Annotations button, in the agent's notes' colour — whose they are.
    /// A plain item carries no badge before macOS 26, and then only in the
    /// system's red, so the count is laid on the button the toolbar drew for
    /// the item; found again each time, since the toolbar may draw it anew.
    func syncNotesBadge() {
        let count = AgentAnnotationTools.current?.unseen.count ?? 0
        notesBadge.count = count
        notesBadge.isHidden = count == 0
        guard let button = notesToolbarButton() else {
            notesBadge.removeFromSuperview()
            return
        }
        if notesBadge.superview !== button { button.addSubview(notesBadge) }
        let size = notesBadge.intrinsicContentSize
        notesBadge.frame = NSRect(x: button.bounds.maxX - size.width + 2,
                                  y: button.isFlipped ? -2 : button.bounds.maxY - size.height + 2,
                                  width: size.width, height: size.height)
    }

    /// The button the toolbar drew for the Annotations item.
    private func notesToolbarButton() -> NSButton? {
        guard let image = notesItem?.image, let frame = window?.contentView?.superview else { return nil }
        func find(_ view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.image === image
                || (button.image?.accessibilityDescription == image.accessibilityDescription
                    && button.action == #selector(MainViewController.showNotesWindow(_:))) {
                return button
            }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        return find(frame)
    }

    /// Also the Annotations window's (`NotesWindowController`).
    // help: toolbar.help
    static func makeHelpItem() -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: .help)
        item.image = NSImage(systemSymbolName: "questionmark.circle",
                             accessibilityDescription: L("Help", context: "menu"))
        item.menu = MainMenu.makeHelpMenu(target: NSApp.delegate)
        item.label = L("Help", context: "menu")
        item.paletteLabel = L("Help", context: "menu")
        ControlHelp.describe(item, L("Where to start reading the help book"))
        return item
    }

}

// MARK: - Toolbar

extension NSToolbarItem.Identifier {
    /// The Prev/Next Difference group in the window toolbar.
    static let diffNavigation = NSToolbarItem.Identifier("DiffNavigation")
    /// Previous Difference — the left subitem of the diff group.
    static let previousDifference = NSToolbarItem.Identifier("PreviousDifference")
    /// Next Difference — the right subitem of the diff group.
    static let nextDifference = NSToolbarItem.Identifier("NextDifference")
    /// The Back / Forward pair (§10.6).
    static let historyNavigation = NSToolbarItem.Identifier("HistoryNavigation")
    static let navigateBack = NSToolbarItem.Identifier("NavigateBack")
    static let navigateForward = NSToolbarItem.Identifier("NavigateForward")
    /// The "Files are identical" badge, shown in place of the diff group when
    /// the comparison index has no differences.
    static let filesIdentical = NSToolbarItem.Identifier("FilesIdentical")
    /// The minimap show/hide toggle button at the toolbar's far right (§19).
    static let toggleMinimap = NSToolbarItem.Identifier("ToggleMinimap")
    /// Go To: the offset-and-bookmarks form (§10.1, §20.5).
    static let goTo = NSToolbarItem.Identifier("GoTo")
    /// Find: the byte-pattern search bar (§8).
    static let find = NSToolbarItem.Identifier("Find")
    /// Segments: the partition's form (§21.4).
    static let segments = NSToolbarItem.Identifier("Segments")
    static let notes = NSToolbarItem.Identifier("Notes")
    /// The 1 / 2 / 4 / 8 word-size radio (§6).
    static let wordSize = NSToolbarItem.Identifier("WordSize")
    /// The side-by-side ⇄ stacked pane-arrangement toggle (§3.3).
    static let paneLayout = NSToolbarItem.Identifier("PaneLayout")
    /// The Tools pull-down (Design/TOOL_MODULES_PLAN.md).
    static let tools = NSToolbarItem.Identifier("Tools")
    /// The Help pull-down, beside the pane-arrangement toggle.
    static let help = NSToolbarItem.Identifier("Help")
    /// Window ▸ Agent as a button, while the agent service is switched on.
    static let agentWindow = NSToolbarItem.Identifier("AgentWindow")
}

/// A toolbar item whose content is a control of our own. AppKit's own
/// `validate()` does nothing for a view-backed item — validation is left to the
/// subclass — so this one asks the target the way a plain item would, and passes
/// the answer on to the control (§24.2).
extension MainWindowController {
    static func makeGoToItem(target: AnyObject?) -> NSToolbarItem {
        makeCommandItem(.goTo, symbol: "dot.scope", label: L("Go To"),
                        toolTip: L("Go to an offset or a bookmark"),
                        action: #selector(MainViewController.goToPosition), target: target)
    }

    static func makeFindItem(target: AnyObject?) -> NSToolbarItem {
        makeCommandItem(.find, symbol: "magnifyingglass", label: L("Find"),
                        toolTip: L("Find bytes or text"),
                        action: #selector(MainViewController.toggleFindBar), target: target)
    }

    static func makeSegmentsItem(target: AnyObject?) -> NSToolbarItem {
        makeCommandItem(.segments, symbol: "square.stack.3d.up", label: L("Segments"),
                        toolTip: L("The file's cuts and pieces"),
                        action: #selector(MainViewController.showSegments), target: target)
    }

    static func makeMinimapItem(target: AnyObject?) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .toggleMinimap)
        item.image = NSImage(systemSymbolName: "sidebar.right",
                             accessibilityDescription: L("Toggle Minimap"))
        item.label = L("Minimap")
        item.paletteLabel = L("Minimap")
        ControlHelp.describe(item, L("Show or hide the minimap"))
        item.target = target
        item.action = #selector(MainViewController.toggleMinimap)
        return item
    }

    /// The toolbar's items, left to right, as every tab of a window has them:
    /// a dump's, and the app tabs' too (`AppTabWindow`), so the bar keeps its
    /// shape whichever tab is in front.
    static let defaultItemIdentifiers: [NSToolbarItem.Identifier] = [
        .tools, .space, .historyNavigation, .space,
        .goTo, .find, .segments, .notes, .space, .wordSize,
        .flexibleSpace, .diffNavigation, .space, .help, .space, .paneLayout, .space, .toggleMinimap,
    ]

    /// A fresh item for `identifier`, sent to `target`: what a dump's toolbar
    /// caches, and what an app tab's toolbar shows. `nil` for an identifier
    /// that is not a toolbar item of the dumps'.
    static func makeItem(_ identifier: NSToolbarItem.Identifier, target: AnyObject?) -> NSToolbarItem? {
        switch identifier {
        case .diffNavigation: return makeDiffNavigationGroup(target: target)
        case .historyNavigation: return makeHistoryNavigationGroup(target: target)
        case .goTo: return makeGoToItem(target: target)
        case .find: return makeFindItem(target: target)
        case .segments: return makeSegmentsItem(target: target)
        case .notes: return makeNotesItem(target: target)
        case .tools: return makeToolsItem(target: target)
        case .wordSize: return makeWordSizeItem(target: target)
        case .paneLayout: return makePaneLayoutItem(target: target)
        case .help: return makeHelpItem()
        case .analysisServer: return NSToolbar.makeAnalysisServerItem()
        case .agentWindow: return makeAgentWindowItem()
        case .toggleMinimap: return makeMinimapItem(target: target)
        default: return nil
        }
    }
}

final class ControlToolbarItem: NSToolbarItem {
    override func validate() {
        guard let validator = target as? NSToolbarItemValidation else { return }
        let enabled = validator.validateToolbarItem(self)
        isEnabled = enabled
        (view as? NSControl)?.isEnabled = enabled
    }
}

extension MainWindowController: NSToolbarDelegate {
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // The flexible space must be listed as allowed too, or AppKit drops it
        // from the default items and the diff block ends up on the LEFT edge.
        [.flexibleSpace, .space,
         .tools, .historyNavigation, .goTo, .find, .segments, .notes, .wordSize,
         .diffNavigation, .filesIdentical, .help, .analysisServer, .agentWindow, .paneLayout, .toggleMinimap]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // Two groups, and the flexible space between them pins the right-hand
        // one to the toolbar's edge (§24). Left: what acts on the dump in the
        // active pane, then — past a space — the one control that carries a
        // state, the word size. Right: the difference plaque, the help book,
        // the pane arrangement, the minimap. Every gap is a system space item,
        // not a custom empty view: AppKit draws a single background platter
        // around adjacent items, and a view-backed spacer joins its
        // neighbour's platter — a wide capsule with the icon shoved against
        // its edge.
        // Tools comes first, on the edge its panel opens from, and a fixed
        // space separates it from the commands: it is the one control here
        // that changes what the window CONTAINS rather than what it does to
        // the dump.
        // Back and Forward come next, on their own between two spaces: they
        // move through where the user has been, not through the dump.
        // Annotations follows Segments: the window of what was found in the
        // dumps.
        Self.defaultItemIdentifiers
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case .diffNavigation:
            // Build it on first request, then keep returning the same instance
            // so the toolbar's default items resolve to one fixed group.
            if diffNavigationGroup == nil {
                diffNavigationGroup = Self.makeDiffNavigationGroup(target: mainViewController)
            }
            return diffNavigationGroup
        case .historyNavigation:
            if historyNavigationGroup == nil {
                historyNavigationGroup = Self.makeHistoryNavigationGroup(target: mainViewController)
            }
            return historyNavigationGroup
        case .filesIdentical:
            // Built on first request and cached, like the diff group: the swap
            // logic re-inserts the same instance each time it is wanted.
            if filesIdenticalItem == nil {
                filesIdenticalItem = makeFilesIdenticalItem()
            }
            return filesIdenticalItem
        case .goTo:
            if goToItem == nil {
                goToItem = Self.makeGoToItem(target: mainViewController)
            }
            return goToItem
        case .find:
            if findItem == nil {
                // The button is a switch, not the menu's command: pressing it
                // again closes the bar, the way Done does.
                findItem = Self.makeFindItem(target: mainViewController)
            }
            return findItem
        case .segments:
            if segmentsItem == nil {
                segmentsItem = Self.makeSegmentsItem(target: mainViewController)
            }
            return segmentsItem
        case .notes:
            if notesItem == nil {
                notesItem = Self.makeNotesItem(target: mainViewController)
            }
            return notesItem
        case .tools:
            if toolsItem == nil {
                toolsItem = Self.makeToolsItem(target: mainViewController)
            }
            return toolsItem
        case .wordSize:
            if wordSizeItem == nil {
                wordSizeItem = Self.makeWordSizeItem(target: mainViewController)
            }
            return wordSizeItem
        case .paneLayout:
            if paneLayoutItem == nil {
                paneLayoutItem = Self.makePaneLayoutItem(target: mainViewController)
            }
            return paneLayoutItem
        case .help:
            if helpItem == nil {
                helpItem = Self.makeHelpItem()
            }
            return helpItem
        case .analysisServer:
            if analysisServerItem == nil {
                analysisServerItem = NSToolbar.makeAnalysisServerItem()
            }
            return analysisServerItem
        case .agentWindow:
            if agentWindowItem == nil {
                agentWindowItem = Self.makeAgentWindowItem()
            }
            return agentWindowItem
        case .toggleMinimap:
            if minimapToggleItem == nil {
                minimapToggleItem = Self.makeMinimapItem(target: mainViewController)
            }
            return minimapToggleItem
        default:
            return nil
        }
    }
}
