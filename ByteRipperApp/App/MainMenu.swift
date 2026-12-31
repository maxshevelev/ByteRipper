import Cocoa
import HelpBook
import KeyBindings
import Localization

/// The application's menu bar (§4, §5, §7, §10.3, §11, §12), built in code
/// rather than from a nib.
///
/// There is one menu bar per application no matter how many windows or tabs are
/// open, so it is built once at launch and belongs to no window. That is also
/// why nothing here carries a target — apart from ⌘, — and every command
/// instead travels the responder chain to the key window's
/// `MainViewController`. A menu addressed to one particular controller would go
/// on addressing it after the user switched to another tab.
@MainActor enum MainMenu {
    /// The app's name, which the app menu is titled with by the system rather
    /// than by a title of its own.
    static let appName = "ByteRipper"

    /// Gives `item` the command identifier its shortcut is looked up by
    /// (`KeyBindings.MenuCommandID`). An item's key equivalent is never
    /// written here: it is the chosen profile's, put on by
    /// `KeyboardShortcuts.apply(to:)` once the menu is built.
    @discardableResult
    static func command(_ item: NSMenuItem, _ id: String) -> NSMenuItem {
        item.identifier = NSUserInterfaceItemIdentifier(id)
        return item
    }

    /// Builds the whole bar. `appTarget` receives the commands that belong to
    /// the application rather than to a document — Settings… (⌘,), Window ▸
    /// Agent and every item of the Help menu — as an explicit target rather than through the
    /// responder chain, so they work while the hex view, which swallows
    /// unmodified keystrokes, is first responder, and while AppKit would
    /// otherwise answer for them (see `makeHelpMenu`).
    ///
    /// `appliesShortcuts` is false only for the bar `KeyboardShortcuts` builds
    /// to read the commands off, which needs their names and order and no keys.
    static func build(appTarget: AnyObject, appliesShortcuts: Bool = true) -> NSMenu {
        let mainMenu = NSMenu()

        // App menu
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        command(appMenu.addItem(
            withTitle: L("About ByteRipper"),
            action: #selector(AppDelegate.showAbout(_:)),
            keyEquivalent: ""
        ), MenuCommandID.about)
        // help: menu.app.check-for-update
        // Where a Mac application keeps it, under About; the same command
        // as the Windows edition's Check for Update….
        let updateItem = appMenu.addItem(
            withTitle: L("Check for Update…"),
            action: #selector(AppDelegate.checkForUpdate(_:)),
            keyEquivalent: ""
        )
        updateItem.target = appTarget
        command(updateItem, MenuCommandID.checkForUpdate)
        appMenu.addItem(.separator())
        // Standard macOS placement: Settings… between About and the Hide/Quit
        // group. Explicit target keeps ⌘, working even when the hex view (which
        // swallows unmodified keystrokes) is first responder.
        let settingsItem = appMenu.addItem(
            withTitle: L("Settings…"),
            action: #selector(AppDelegate.showSettings(_:)),
            keyEquivalent: ""
        )
        settingsItem.target = appTarget
        command(settingsItem, MenuCommandID.settings)
        appMenu.addItem(.separator())
        command(appMenu.addItem(withTitle: L("Hide ByteRipper"), action: #selector(NSApplication.hide(_:)), keyEquivalent: ""),
                MenuCommandID.hide)
        appMenu.addItem(.separator())
        command(appMenu.addItem(withTitle: L("Quit ByteRipper"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""),
                MenuCommandID.quit)
        appItem.submenu = appMenu

        // File menu (§4, §5).
        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        fileItem.submenu = makeFileMenu(appliesShortcuts: false)

        // Edit menu (§7, §11, §12)
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        editItem.submenu = makeEditMenu(appliesShortcuts: false)

        // View menu (§10.3 navigation, §3.3 layout)
        let viewItem = NSMenuItem()
        mainMenu.addItem(viewItem)
        viewItem.submenu = makeViewMenu(appliesShortcuts: false)

        // Tools menu (Design/TOOL_MODULES_PLAN.md): between View and Window,
        // where an instrument that acts on the open document belongs — after
        // the menus about looking at it, before the ones about the windows it
        // is looked at in.
        let toolsItem = NSMenuItem()
        mainMenu.addItem(toolsItem)
        toolsItem.submenu = makeToolsMenu(appliesShortcuts: false)

        // Window menu
        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: L("Window", context: "menu"))
        command(windowMenu.addItem(withTitle: L("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: ""),
                MenuCommandID.minimize)
        command(windowMenu.addItem(withTitle: L("Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""),
                MenuCommandID.zoomWindow)
        windowMenu.addItem(.separator())
        // help: menu.window.agent
        let agentItem = NSMenuItem(title: L("Agent"), action: #selector(AppDelegate.showAgentWindow(_:)),
                                   keyEquivalent: "")
        agentItem.target = appTarget
        windowMenu.addItem(command(agentItem, MenuCommandID.agent))
        // help: menu.window.notes
        let notesItem = NSMenuItem(title: L("Annotations"), action: #selector(AppDelegate.showNotesWindow(_:)),
                                   keyEquivalent: "")
        notesItem.target = appTarget
        windowMenu.addItem(command(notesItem, MenuCommandID.notes))
        // help: menu.window.cpuid-lookup
        let lookupItem = NSMenuItem(title: L("Intel CPUID Lookup"),
                                    action: #selector(AppDelegate.showCPUIDLookupWindow(_:)), keyEquivalent: "")
        lookupItem.target = appTarget
        windowMenu.addItem(command(lookupItem, MenuCommandID.cpuidLookup))
        // help: menu.window.analysis-server
        let serverItem = NSMenuItem(title: L("Analysis Server"),
                                    action: #selector(AppDelegate.showAnalysisServerWindow(_:)), keyEquivalent: "")
        serverItem.target = appTarget
        // Hidden without a token: a shortcut the person gave it is still
        // matched, so it works again as soon as a token is there.
        serverItem.allowsKeyEquivalentWhenHidden = true
        windowMenu.addItem(command(serverItem, MenuCommandID.analysisServer))
        windowItem.submenu = windowMenu

        // Help menu
        let helpItem = NSMenuItem()
        mainMenu.addItem(helpItem)
        helpItem.submenu = makeHelpMenu(target: appTarget, appliesShortcuts: false)

        if appliesShortcuts { KeyboardShortcuts.apply(to: mainMenu) }
        return mainMenu
    }

    /// Builds the app menu bar's Help submenu.
    ///
    /// The first item is what every Mac app puts there, on the key every Mac
    /// app puts it on. Under it are the three doors a bench actually walks
    /// through — what the app is for, the rules for not ruining a dump, and the
    /// glossaries the firmware panels' words are explained in — because the one
    /// thing a help menu can do better than a window is start the reader
    /// somewhere useful.
    ///
    /// Every item carries its destination in `representedObject` as the
    /// `HelpLink` itself, so one action serves the whole menu and nothing here
    /// matches on a title.
    ///
    /// **Explicit target, and a name of our own**, which is two guards against
    /// the same thing — an item of a menu titled "Help" being answered by
    /// AppKit instead of by us:
    ///
    /// - The action is `showHelpBook(_:)`, not `showHelp(_:)`. The latter is
    ///   `NSApplication`'s own action, and `NSApplication` is in the responder
    ///   chain ahead of its delegate, so every item wired to that name was
    ///   answered by AppKit looking for a help book the app does not have:
    ///   "Help isn't available for ByteRipper" (measured).
    /// - The target is the app delegate rather than the responder chain, for
    ///   the reason Settings… carries one: help belongs to no window and must
    ///   work with none open, and with a hex view — which swallows plain
    ///   keystrokes — as first responder.
    ///
    /// A glossary item opens its first entry, which is how the window's
    /// contents comes to be showing that glossary open — the sidebar expands
    /// whichever group holds the page it is told to show.
    static func makeHelpMenu(target: AnyObject? = nil, appliesShortcuts: Bool = true) -> NSMenu {
        let helpMenu = NSMenu(title: L("Help", context: "menu"))
        defer { if appliesShortcuts { KeyboardShortcuts.apply(to: helpMenu) } }

        func add(_ title: String, _ link: HelpLink, _ id: String) {
            let item = helpMenu.addItem(withTitle: title,
                                        action: #selector(AppDelegate.showHelpBook(_:)),
                                        keyEquivalent: "")
            item.representedObject = link
            item.target = target
            command(item, id)
        }

        // ⌘? is the platform's own help key: ⇧⌘/ , which AppKit spells as "?"
        // with Command alone.
        // help: menu.help.book
        add(L("ByteRipper Help"), .topic(.overview), MenuCommandID.helpBook)
        helpMenu.addItem(.separator())
        add(L("Getting Started"), .topic(.firstComparison), MenuCommandID.gettingStarted)
        add(L("Editing Constraints"), .topic(.benchSafety), MenuCommandID.editingConstraints)
        helpMenu.addItem(.separator())
        add(L("Glossary: UEFI Images"), .term(HelpTermID("flash-descriptor")), MenuCommandID.glossaryUEFI)
        add(L("Glossary: Intel ME"), .term(HelpTermID("fpt")), MenuCommandID.glossaryME)
        add(L("Where This Knowledge Comes From"), .topic(.provenance), MenuCommandID.provenance)
        return helpMenu
    }

    /// Builds the app menu bar's Tools submenu: None, then every tool-module
    /// the registry holds, in its order (`Design/TOOL_MODULES_PLAN.md`).
    ///
    /// One tool-module runs per tab, so these are radio items rather than
    /// toggles — the menu answers "which one", and None is how the panel is
    /// closed. The tool-module an item stands for travels in
    /// `representedObject` as its identifier, and None carries nothing, so the
    /// same action serves every row and the controller never matches on titles.
    ///
    /// Built from the registry when the bar is built, which is once per launch:
    /// what is installed cannot change while the app runs.
    static func makeToolsMenu(appliesShortcuts: Bool = true) -> NSMenu {
        let toolsMenu = NSMenu(title: L("Tools", context: "menu"))
        defer { if appliesShortcuts { KeyboardShortcuts.apply(to: toolsMenu) } }
        // help: menu.tools.none
        command(toolsMenu.addItem(withTitle: L("None"),
                                  action: #selector(SurfaceCommands.activateTool(_:)),
                                  keyEquivalent: ""), MenuCommandID.noTool)
        guard !ToolRegistry.modules.isEmpty else { return toolsMenu }
        toolsMenu.addItem(.separator())
        // ⌘1, ⌘2, … in the menu's order, by default; ⌘0 is None. Digits run
        // out at nine (`ShortcutCatalog.bindings`).
        for module in ToolRegistry.modules {
            let item = toolsMenu.addItem(withTitle: module.title,
                                         action: #selector(SurfaceCommands.activateTool(_:)),
                                         keyEquivalent: "")
            item.representedObject = module.identifier
            command(item, MenuCommandID.tool(module.identifier))
        }
        return toolsMenu
    }

    /// Builds the app menu bar's View submenu (§3.3 layout, §10.3 navigation,
    /// §19 the minimap). Standalone for the same reason File and Edit are: a
    /// test can read what the menu offers without installing a menu bar on the
    /// running process.
    static func makeViewMenu(appliesShortcuts: Bool = true) -> NSMenu {
        let viewMenu = NSMenu(title: L("View", context: "menu"))
        defer { if appliesShortcuts { KeyboardShortcuts.apply(to: viewMenu) } }
        func add(_ title: String, _ action: Selector, _ id: String) {
            command(viewMenu.addItem(withTitle: title, action: action, keyEquivalent: ""), id)
        }
        // help: menu.view.pane-layout
        add(L("Toggle Pane Layout"), #selector(MainViewController.togglePaneLayout), MenuCommandID.paneLayout)
        // help: menu.view.swap-panes
        add(L("Swap Panels"), #selector(MainViewController.swapPanes), MenuCommandID.swapPanes)
        // The minimap toggle also lives in the toolbar; the menu gives it a key
        // equivalent and a discoverable home. The title flips with the panel's
        // state, the way Show/Hide items do elsewhere on the platform.
        // help: menu.view.minimap
        add(L("Show Minimap"), #selector(SurfaceCommands.toggleMinimap), MenuCommandID.minimap)
        // Whole-file overview vs the detail window around the caret (§19.4). A
        // checked item, not a flipping title: both modes show a minimap, so the
        // check reads as "which one" rather than "on or off".
        // help: menu.view.minimap-overview
        add(L("Minimap Overview"), #selector(SurfaceCommands.toggleMinimapOverview), MenuCommandID.minimapOverview)
        viewMenu.addItem(.separator())
        // Back and Forward walk the places the tab's jumps left (§10.6), on
        // the keys a browser and Finder use for them.
        // help: menu.view.back
        add(L("Back"), #selector(SurfaceCommands.navigateBack), MenuCommandID.back)
        // help: menu.view.forward
        add(L("Forward"), #selector(SurfaceCommands.navigateForward), MenuCommandID.forward)
        viewMenu.addItem(.separator())
        // help: menu.view.next-difference
        add(L("Next Difference"), #selector(MainViewController.nextDifference), MenuCommandID.nextDifference)
        // help: menu.view.previous-difference
        add(L("Previous Difference"), #selector(MainViewController.previousDifference), MenuCommandID.previousDifference)
        // help: menu.view.next-same
        add(L("Next Same Block"), #selector(MainViewController.nextSameBlock), MenuCommandID.nextSame)
        // help: menu.view.previous-same
        add(L("Previous Same Block"), #selector(MainViewController.previousSameBlock), MenuCommandID.previousSame)

        // Word Size (§6): group the hex bytes into words of 1/2/4/8 bytes.
        viewMenu.addItem(.separator())
        // help: menu.view.word-size
        let wordSizeItem = NSMenuItem(title: L("Word Size"), action: nil, keyEquivalent: "")
        let wordSizeMenu = NSMenu(title: L("Word Size"))
        for size in WordSize.allCases {
            let item = wordSizeMenu.addItem(
                withTitle: size.title,
                action: #selector(MainViewController.setWordSize(_:)),
                keyEquivalent: ""
            )
            item.tag = size.rawValue
            command(item, MenuCommandID.wordSize(size.rawValue))
        }
        wordSizeItem.submenu = wordSizeMenu
        viewMenu.addItem(wordSizeItem)

        // Zoom (§3.2): the hex font size, one point at a time, on the shortcuts
        // every document app uses for it. It is the same app-wide setting the
        // Appearance tab holds — the menu is the fast way to it, not a second
        // preference — so the items go to the app delegate rather than to a
        // controller: a window cannot have a size of its own.
        viewMenu.addItem(.separator())
        // help: menu.view.zoom
        add(L("Zoom In"), #selector(AppDelegate.increaseHexFontSize(_:)), MenuCommandID.zoomIn)
        add(L("Zoom Out"), #selector(AppDelegate.decreaseHexFontSize(_:)), MenuCommandID.zoomOut)

        viewMenu.addItem(.separator())
        // help: menu.view.full-screen
        add(L("Enter Full Screen"), #selector(NSWindow.toggleFullScreen(_:)), MenuCommandID.fullScreen)
        return viewMenu
    }

    /// Builds the app menu bar's File submenu (§4, §5). No item carries a
    /// target: each command travels the responder chain to the key window's
    /// `MainViewController`, which resolves the active pane.
    static func makeFileMenu(appliesShortcuts: Bool = true) -> NSMenu {
        let fileMenu = NSMenu(title: L("File", context: "menu"))
        defer { if appliesShortcuts { KeyboardShortcuts.apply(to: fileMenu) } }
        func add(_ title: String, _ action: Selector, _ id: String) {
            command(fileMenu.addItem(withTitle: title, action: action, keyEquivalent: ""), id)
        }
        // New File: no dialog — a brand-new untitled in-memory document opens
        // into a pane; it is written to disk on the first Save / Save As.
        // help: menu.file.new
        add(L("New File"), #selector(MainViewController.newDocument), MenuCommandID.newFile)
        // New Window (⇧⌘N) is the app's, not a pane's: it is the one File
        // command that does not act on a document, so it is the one item here
        // the responder chain carries past every view controller to the app
        // delegate, which owns the windows.
        // help: menu.file.new-window
        add(L("New Window"), #selector(AppDelegate.newWindow(_:)), MenuCommandID.newWindow)
        // New Tab (⌘T) is the app's own item. Automatic tabbing supplies the tab
        // bar, Merge All Windows and Move Tab to New Window, and it calls
        // `newWindowForTab(_:)` for the bar's + button — but the command in the
        // menu, and the key that opens a tab without the bar showing, are ours
        // to put here.
        // help: menu.file.new-tab
        add(L("New Tab"), #selector(MainViewController.newTab(_:)), MenuCommandID.newTab)
        // help: menu.file.open
        add(L("Open…"), #selector(MainViewController.presentOpenPanel), MenuCommandID.open)
        // Open Recent: a submenu parent like "Word Size" — no action, no key
        // equivalent, its own submenu empty at build time. The list of opened
        // files keeps changing as files open, so the rows are rebuilt on every
        // display by the submenu's delegate (`OpenRecentMenuController`),
        // which `applicationDidFinishLaunching` wires on.
        let openRecent = NSMenuItem(title: L("Open Recent"), action: nil, keyEquivalent: "")
        openRecent.submenu = NSMenu(title: L("Open Recent"))
        fileMenu.addItem(openRecent)
        // The projects opened lately (`Design/WORKSPACE_PLAN.md`, "Projects"):
        // a list of their own beside the dumps', filled the same way, by a
        // delegate wired on at launch.
        // help: menu.file.open-recent-project
        let openRecentProject = NSMenuItem(title: L("Open Recent Project"), action: nil, keyEquivalent: "")
        openRecentProject.submenu = NSMenu(title: L("Open Recent Project"))
        fileMenu.addItem(openRecentProject)
        // help: menu.file.compare-with
        add(L("Compare with…"), #selector(MainViewController.presentCompareWithPanel), MenuCommandID.compareWith)
        fileMenu.addItem(.separator())
        // help: menu.file.save
        add(L("Save"), #selector(SurfaceCommands.saveDocument), MenuCommandID.save)
        // help: menu.file.save-as
        add(L("Save As…"), #selector(SurfaceCommands.saveDocumentAs), MenuCommandID.saveAs)
        // help: menu.file.revert
        add(L("Revert to Saved"), #selector(SurfaceCommands.revertDocument), MenuCommandID.revert)
        // Update in Parent (`Design/UEFI/UPDATE_IN_PARENT.md` §3): a tab opened
        // from a part of another document puts its bytes back there. With the
        // Saves, because it is the third place a document's changes can go.
        // help: menu.file.update-in-parent
        add(L("Update in Parent"), #selector(SurfaceCommands.updateInParent), MenuCommandID.updateInParent)
        // The project commands are the app's: a project is every window at
        // once, so they travel the responder chain to the app delegate.
        add(L("Save as Project…"), #selector(AppDelegate.saveAsProject(_:)), MenuCommandID.saveAsProject)
        add(L("Close Project"), #selector(AppDelegate.closeProject(_:)), MenuCommandID.closeProject)
        fileMenu.addItem(.separator())
        // The join commands (§22.1): bring a second file's bytes into the active
        // pane, at one end or the other. They act on the active pane, like the
        // rest of the File submenu. Insert (at the start) is grouped with the
        // edit commands above; Append (at the end) sits in its own block.
        // help: menu.file.insert-at-start
        add(L("Insert File at Start…"), #selector(MainViewController.insertFileAtStart), MenuCommandID.insertAtStart)
        // help: menu.file.append
        add(L("Append File…"), #selector(MainViewController.appendFile), MenuCommandID.append)
        fileMenu.addItem(.separator())
        // Duplicate (§23): the active pane's content, copied into the free pane
        // as an untitled document — how the dump as opened is kept beside a copy
        // being patched. Single-file mode only, and no key equivalent: ⌘D is
        // Toggle Bookmark (§20).
        // help: menu.file.duplicate
        add(L("Duplicate"), #selector(MainViewController.duplicateDocument), MenuCommandID.duplicate)
        fileMenu.addItem(.separator())
        // Close (⌘W) closes the active pane ("close document"); with no panes
        // open it falls back to closing the window (§3.5).
        // help: menu.file.close
        add(L("Close"), #selector(MainViewController.closeDocument), MenuCommandID.close)
        // ⌘W works down one step at a time — the active pane, then the tab once
        // no pane is left, then the window once no tab is. ⇧⌘W is the whole
        // window at once, every tab in it (`Design/TABS_PLAN.md`).
        // help: menu.file.close-window
        add(L("Close Window"), #selector(MainViewController.closeWindow(_:)), MenuCommandID.closeWindow)
        return fileMenu
    }

    /// Builds the app menu bar's Edit submenu (§7, §11, §12). Standalone so a
    /// test can pin the key-equivalent routing: ⌘V must reach the standard
    /// `paste:` action (responder chain), never paste-write.
    static func makeEditMenu(appliesShortcuts: Bool = true) -> NSMenu {
        let editMenu = NSMenu(title: L("Edit", context: "menu"))
        defer { if appliesShortcuts { KeyboardShortcuts.apply(to: editMenu) } }
        func add(_ title: String, _ action: Selector, _ id: String) {
            command(editMenu.addItem(withTitle: title, action: action, keyEquivalent: ""), id)
        }
        // Undo, Redo, Cut, Copy, Paste and Select All send the standard
        // actions, never the dump's own: the menu dispatches them down the
        // responder chain, so a text field being typed in — the find bar, a
        // form, a dialog — acts on its own text, and only a dump with the focus
        // acts on bytes (MainViewController answers them there).
        // help: menu.edit.undo
        add(L("Undo"), #selector(SurfaceCommands.undo(_:)), MenuCommandID.undo)
        // help: menu.edit.redo
        add(L("Redo"), #selector(SurfaceCommands.redo(_:)), MenuCommandID.redo)
        editMenu.addItem(.separator())
        // Text only: a dump answers no `cut:`, since cutting bytes would
        // shorten the file, so the item is dimmed there.
        // help: menu.edit.cut
        add(L("Cut"), #selector(NSText.cut(_:)), MenuCommandID.cut)
        // help: menu.edit.copy
        add(L("Copy"), #selector(NSText.copy(_:)), MenuCommandID.copy)
        // ⌘V is the standard Paste (§11): the menu item dispatches `paste:`
        // down the responder chain, so a focused text field's editor pastes
        // text, while a focused hex view routes to MainViewController.paste(_:)
        // and overwrites bytes (paste-write). Plain Paste already IS the
        // paste-write in the dump, so no separate "Paste Write" entry exists.
        // help: menu.edit.paste
        add(L("Paste"), #selector(NSText.paste(_:)), MenuCommandID.paste)
        // help: menu.edit.paste-insert
        add(L("Paste Insert…"), #selector(SurfaceCommands.pasteInsert), MenuCommandID.pasteInsert)
        // help: menu.edit.delete-bytes
        add(L("Delete Bytes…"), #selector(SurfaceCommands.deleteBytes), MenuCommandID.deleteBytes)
        // A checked toggle, not a one-shot command: it flips the typing mode for
        // both panes (see `toggleInsertMode`). Bound to ⌥⌘I — a mode switch the
        // user reaches often, so it earns a shortcut (Option keeps it clear of
        // the plain-⌘ single-letter command space).
        // help: menu.edit.insert-mode
        add(L("Insert Mode"), #selector(SurfaceCommands.toggleInsertMode), MenuCommandID.insertMode)
        editMenu.addItem(.separator())
        // Copy and Paste in one step, without the clipboard: the selection goes
        // to the same addresses in the other pane. ⌥ over the ⌘C it stands in for.
        // help: menu.edit.copy-to-other-pane
        add(L("Copy to Other Pane"), #selector(MainViewController.copyToOtherPane), MenuCommandID.copyToOtherPane)
        editMenu.addItem(.separator())
        // Select Block leads the selection block: it selects a named block from
        // the caret, alongside Fill and Select All.
        // help: menu.edit.select-block
        add(L("Select Block…"), #selector(SurfaceCommands.selectBlock), MenuCommandID.selectBlock)
        // help: menu.edit.fill
        add(L("Fill Selection with…"), #selector(SurfaceCommands.fillSelectionWithBytes), MenuCommandID.fill)
        // help: menu.edit.select-all
        // The standard action, not one of the dump's own: the menu sends it to
        // the first responder, so a text field being typed in selects its own
        // text, and only a dump with the focus selects every byte.
        add(L("Select All"), #selector(NSText.selectAll(_:)), MenuCommandID.selectAll)
        editMenu.addItem(.separator())
        // help: menu.edit.find
        add(L("Find"), #selector(SurfaceCommands.findPattern), MenuCommandID.find)
        // ⌘G and ⇧⌘G, where every Mac app has them: the next and the previous
        // match of the find string — the one ⌘E and every search put on the
        // system's find pasteboard, so a string searched for in another app,
        // or in the UEFI tree, is the one found here (§11).
        // help: menu.edit.find-next
        add(L("Find Next"), #selector(SurfaceCommands.findNextMatch), MenuCommandID.findNext)
        // help: menu.edit.find-previous
        add(L("Find Previous"), #selector(SurfaceCommands.findPreviousMatch), MenuCommandID.findPrevious)
        // ⌘E beside Find, where every Mac app puts it: it loads the pattern the
        // next Find will use and does nothing else — no bar, no search (§11).
        // help: menu.edit.use-selection
        add(L("Use Selection for Find"), #selector(SurfaceCommands.useSelectionForFind),
            MenuCommandID.useSelectionForFind)
        // ⇧⌘F, as editors have it, after the commands that search one place:
        // a search of every function of the code pane in front, in its
        // navigator's Search tab (#41).
        // help: menu.edit.find-in-functions
        add(L("Find in All Functions"), #selector(SurfaceCommands.findInFunctions),
            MenuCommandID.findInFunctions)
        // ⌘D marks (or unmarks) the caret's row — the gesture that has to cost
        // nothing on a bench (§20). It sits beside Go To: mark where you are,
        // then go to a position. One key does both, and the title says which:
        // Add Bookmark on a row with no mark, Delete Bookmark on one that has
        // (set as the menu is validated).
        // help: menu.edit.bookmark-toggle
        add(L("Add Bookmark"), #selector(SurfaceCommands.toggleBookmark), MenuCommandID.toggleBookmark)
        // ⇧⌘D edits the caret's row's mark — its address and its name. Making one
        // is ⌘D's job, which opens the same popover, so this command only ever
        // edits, and is greyed out on a row that carries no mark (§20.3).
        // help: menu.edit.bookmark-edit
        add(L("Edit Bookmark…"), #selector(SurfaceCommands.editBookmark), MenuCommandID.editBookmark)
        // help: menu.edit.go-to
        add(L("Go To Position…"), #selector(SurfaceCommands.goToPosition), MenuCommandID.goTo)
        // The segment pair (§21.3). No key equivalents: both are deliberate acts
        // reached from a menu, and the fast path is Split Here at «address» in the dump's own
        // context menu. Add Cut… opens the offset-and-description popover;
        // Merge merges the piece the caret sits in into a neighbour — it acts on
        // the caret's position, not on a cut point. Its title is renamed by
        // validation to name the piece and its neighbour ("Merge S1 into S0").
        editMenu.addItem(.separator())
        // help: menu.edit.add-cut
        add(L("Add Cut…"), #selector(SurfaceCommands.addCut), MenuCommandID.addCut)
        // help: menu.edit.merge
        add(L("Merge"), #selector(SurfaceCommands.removeSegment(_:)), MenuCommandID.merge)
        // Segments…: the partition's own form (§21.4) — the list the two
        // commands above edit, with a row editor and the Save All button.
        // ⌥⌘S opens it: ⌘S is Save and ⇧⌘S is Save As, so the form takes the
        // Option variant.
        // help: menu.edit.segments
        add(L("Segments…"), #selector(SurfaceCommands.showSegments), MenuCommandID.segments)
        return editMenu
    }
}
