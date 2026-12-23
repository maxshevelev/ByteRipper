import AppPalette
import Carbon.HIToolbox
import KeyBindings
import XCTest
@testable import ByteRipper

/// The shortcut profiles on the menu bar, the guard that keeps a text field's
/// own keys, and the Shortcuts tab that edits them
/// (`Design/KEYBOARD_SHORTCUTS.md`).
@MainActor
final class KeyboardShortcutsTests: XCTestCase {
    override func setUp() {
        super.setUp()
        KeyboardShortcuts.resetToDefaults()
        ShortcutsSettingsViewController.replaceAnswerForTesting = nil
    }

    override func tearDown() {
        KeyboardShortcuts.resetToDefaults()
        ShortcutsSettingsViewController.replaceAnswerForTesting = nil
        super.tearDown()
    }

    private func item(_ menu: NSMenu, _ command: String) throws -> NSMenuItem {
        func walk(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.identifier?.rawValue == command { return item }
                if let found = item.submenu.flatMap(walk) { return found }
            }
            return nil
        }
        return try XCTUnwrap(walk(menu), command)
    }

    private func key(_ menu: NSMenu, _ command: String) throws -> String {
        let item = try item(menu, command)
        guard !item.keyEquivalent.isEmpty else { return "" }
        let flags = item.keyEquivalentModifierMask
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        return text + item.keyEquivalent
    }

    // MARK: - The menu bar

    /// Every item of the bar that does something is a command with a name of
    /// its own, so a profile can reach it — apart from the rows the Open
    /// Recent lists fill at run time.
    func testEveryCommandOfTheBarHasAnIdentifier() {
        let bar = MainMenu.build(appTarget: NSObject())
        var unnamed: [String] = []
        func walk(_ menu: NSMenu) {
            for item in menu.items where !item.isSeparatorItem {
                if item.action != nil, item.submenu == nil, item.identifier.map({ MenuCommand.isCommandID($0.rawValue) }) != true {
                    unnamed.append(item.title)
                }
                if let submenu = item.submenu { walk(submenu) }
            }
        }
        walk(bar)
        XCTAssertEqual(unnamed, [])
        let ids = MenuCommand.list(in: bar).map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "no two items share a command")
    }

    func testDefaultKeepsTheKeysTheMenuAlwaysHad() throws {
        let bar = MainMenu.build(appTarget: NSObject())
        XCTAssertEqual(try key(bar, MenuCommandID.findNext), "⌘g")
        XCTAssertEqual(try key(bar, MenuCommandID.findPrevious), "⌘G")
        XCTAssertEqual(try key(bar, MenuCommandID.goTo), "⌘l")
        XCTAssertEqual(try key(bar, MenuCommandID.paneLayout), "⌥⌘l")
        XCTAssertEqual(try key(bar, MenuCommandID.paste), "⌘v")
        XCTAssertEqual(try key(bar, MenuCommandID.pasteInsert), "")
        XCTAssertEqual(try key(bar, MenuCommandID.fullScreen), "⌃⌘f")
        XCTAssertEqual(try key(bar, MenuCommandID.settings), "⌘,")
        XCTAssertEqual(try key(bar, MenuCommandID.helpBook), "⌘?")
        XCTAssertEqual(try item(bar, MenuCommandID.nextDifference).keyEquivalent,
                       String(UnicodeScalar(UInt32(NSRightArrowFunctionKey))!))
    }

    func testHxDMovesTheKeysOfTheMenuBar() throws {
        let bar = MainMenu.build(appTarget: NSObject())
        KeyboardShortcuts.set(choice: .profile(.hxd))
        KeyboardShortcuts.apply(to: bar)

        XCTAssertEqual(try item(bar, MenuCommandID.findNext).keyEquivalent,
                       String(UnicodeScalar(UInt32(NSF3FunctionKey))!))
        XCTAssertEqual(try item(bar, MenuCommandID.findNext).keyEquivalentModifierMask, [])
        XCTAssertEqual(try item(bar, MenuCommandID.findPrevious).keyEquivalentModifierMask, .shift)
        XCTAssertEqual(try key(bar, MenuCommandID.goTo), "⌘g")
        XCTAssertEqual(try key(bar, MenuCommandID.pasteInsert), "⌘v")
        XCTAssertEqual(try key(bar, MenuCommandID.paste), "⌘b")
        XCTAssertEqual(try key(bar, MenuCommandID.selectBlock), "⌘e")
        XCTAssertEqual(try key(bar, MenuCommandID.useSelectionForFind), "")
        XCTAssertEqual(try item(bar, MenuCommandID.deleteBytes).keyEquivalent,
                       String(UnicodeScalar(UInt32(NSDeleteFunctionKey))!))
    }

    /// A shortcut two commands share is on the first of them only, so the
    /// key has one meaning while the conflict stands.
    func testAConflictGivesTheKeyToTheFirstCommandOnly() throws {
        var custom = CustomShortcuts(base: .standard)
        custom.set(KeyShortcut(storage: "primary+g"), for: MenuCommandID.goTo, toolIdentifiers: [])
        KeyboardShortcuts.set(custom: custom)
        KeyboardShortcuts.set(choice: .custom)

        let bar = MainMenu.build(appTarget: NSObject())
        XCTAssertEqual(try key(bar, MenuCommandID.findNext), "⌘g")
        XCTAssertEqual(try key(bar, MenuCommandID.goTo), "", "Go To is after Find Next in the Edit menu")
        XCTAssertNil(KeyboardShortcuts.shortcut(for: MenuCommandID.goTo))
    }

    func testTheCommandListNamesCommandsByTheirOwnNames() throws {
        let commands = KeyboardShortcuts.commands
        let bookmark = try XCTUnwrap(commands.first { $0.id == MenuCommandID.toggleBookmark })
        XCTAssertEqual(bookmark.path, "Edit ▸ Add Bookmark")
        let wordSize = try XCTUnwrap(commands.first { $0.id == MenuCommandID.wordSize(2) })
        XCTAssertTrue(wordSize.title.hasPrefix("Word Size ▸ "), wordSize.title)
        XCTAssertEqual(commands.first?.menu, "ByteRipper")
    }

    func testThePaneHeaderMenuShowsTheProfilesKeys() throws {
        var custom = CustomShortcuts(base: .standard)
        custom.set(KeyShortcut(storage: "primary+k"), for: MenuCommandID.newFile, toolIdentifiers: [])
        custom.set(nil, for: MenuCommandID.save, toolIdentifiers: [])
        KeyboardShortcuts.set(custom: custom)
        KeyboardShortcuts.set(choice: .custom)
        let controller = MainViewController()
        let window = makeTestWindow()
        window.contentViewController = controller

        let menu = controller.menus.makePaneMenu(for: controller.windowModel.pane1)

        XCTAssertEqual(menu.items.first { $0.title == "New File" }?.keyEquivalent, "k")
        XCTAssertEqual(menu.items.first { $0.title == "Save" }?.keyEquivalent, "")
        XCTAssertEqual(menu.items.first { $0.title == "Save As…" }?.keyEquivalent, "S")
    }

    // MARK: - Text keeps its keys

    private func makeTextWindow(_ text: String) -> (NSWindow, NSTextView) {
        let window = makeTestWindow(width: 300, height: 100)
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        window.contentView = textView
        textView.string = text
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        return (window, textView)
    }

    private func keyEvent(_ characters: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = [],
                          in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                       timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                       characters: characters, charactersIgnoringModifiers: characters,
                                       isARepeat: false, keyCode: keyCode))
    }

    func testUnderHxDATextFieldStillPastesOnCommandV() throws {
        let saved = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let saved { NSPasteboard.general.setString(saved, forType: .string) }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("XYZ", forType: .string)
        let (window, textView) = makeTextWindow("ab")
        defer { window.close() }
        textView.setSelectedRange(NSRange(location: 1, length: 0))
        let commandV = try keyEvent("v", keyCode: 9, flags: .command, in: window)

        XCTAssertFalse(ShortcutTextGuard.handle(commandV, in: window), "Default: the menu's own Paste does it")

        KeyboardShortcuts.set(choice: .profile(.hxd))
        XCTAssertTrue(ShortcutTextGuard.handle(commandV, in: window))
        XCTAssertEqual(textView.string, "aXYZb", "pasted as text, not sent to Paste Insert")
    }

    func testUnderHxDForwardDeleteStaysWithTheText() throws {
        let (window, textView) = makeTextWindow("abc")
        defer { window.close() }
        textView.setSelectedRange(NSRange(location: 1, length: 0))
        let delete = String(UnicodeScalar(UInt32(NSDeleteFunctionKey))!)
        let event = try keyEvent(delete, keyCode: 117, flags: .function, in: window)

        XCTAssertFalse(ShortcutTextGuard.handle(event, in: window), "Default gives ⌦ to no command")

        KeyboardShortcuts.set(choice: .profile(.hxd))
        XCTAssertTrue(ShortcutTextGuard.handle(event, in: window))
        XCTAssertEqual(textView.string, "ac")
    }

    /// A list that removes a row on ⌦ keeps the key under HxD: ⌦ reaches
    /// Delete Bytes… only from the dump.
    func testUnderHxDForwardDeleteStaysWithAViewThatIsNotTheDump() throws {
        final class KeyView: NSView {
            var keys: [NSEvent] = []
            override var acceptsFirstResponder: Bool { true }
            override func keyDown(with event: NSEvent) { keys.append(event) }
        }
        KeyboardShortcuts.set(choice: .profile(.hxd))
        let window = makeTestWindow()
        let list = KeyView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView = list
        window.makeFirstResponder(list)
        let delete = String(UnicodeScalar(UInt32(NSDeleteFunctionKey))!)
        let event = try keyEvent(delete, keyCode: 117, flags: .function, in: window)

        XCTAssertTrue(ShortcutTextGuard.handle(event, in: window))
        XCTAssertEqual(list.keys.count, 1)

        // Nothing focused: the window is first responder, and ⌦ still does
        // not reach Delete Bytes….
        window.makeFirstResponder(nil)
        XCTAssertTrue(window.firstResponder === window)
        XCTAssertTrue(ShortcutTextGuard.handle(event, in: window))

        let controller = MainViewController()
        window.contentViewController = controller
        let url = try tempFile([1, 2, 3])
        defer { controller.windowModel.pane1.close(); try? FileManager.default.removeItem(at: url) }
        try controller.windowModel.pane1.open(url: url)
        controller.apply(mode: .singleFile)
        window.layoutIfNeeded()
        let hex = try XCTUnwrap(descendants(of: window.contentView!, HexView.self).first)
        XCTAssertTrue(window.makeFirstResponder(hex))
        XCTAssertFalse(ShortcutTextGuard.handle(event, in: window), "from the dump ⌦ goes to the menu")
    }

    /// F3 is not a key text uses: from the find bar it finds the next match.
    func testFunctionKeysStillReachTheMenuFromText() throws {
        KeyboardShortcuts.set(choice: .profile(.hxd))
        let (window, _) = makeTextWindow("abc")
        defer { window.close() }
        let f3 = String(UnicodeScalar(UInt32(NSF3FunctionKey))!)
        XCTAssertFalse(ShortcutTextGuard.handle(try keyEvent(f3, keyCode: 99, flags: .function, in: window), in: window))
    }

    /// A menu answers a bare F3 and a bare ⌦ — keys AppKit flags `.function`
    /// — as HxD's Find Again and Delete; the flag is not a modifier to it.
    func testAMenuAnswersBareFunctionKeys() throws {
        final class Target: NSObject {
            var fired: [String] = []
            @objc func act(_ sender: NSMenuItem) { fired.append(sender.identifier?.rawValue ?? "") }
        }
        KeyboardShortcuts.set(choice: .profile(.hxd))
        let target = Target()
        let menu = NSMenu()
        for command in [MenuCommandID.findNext, MenuCommandID.findPrevious, MenuCommandID.deleteBytes] {
            let item = MainMenu.command(menu.addItem(withTitle: command, action: #selector(Target.act(_:)),
                                                     keyEquivalent: ""), command)
            item.target = target
        }
        KeyboardShortcuts.apply(to: menu, order: [])
        let window = makeTestWindow()
        let f3 = String(UnicodeScalar(UInt32(NSF3FunctionKey))!)
        let delete = String(UnicodeScalar(UInt32(NSDeleteFunctionKey))!)

        XCTAssertTrue(menu.performKeyEquivalent(with: try keyEvent(f3, keyCode: 99, flags: .function, in: window)))
        XCTAssertTrue(menu.performKeyEquivalent(with: try keyEvent(f3, keyCode: 99, flags: [.function, .shift],
                                                                   in: window)))
        XCTAssertTrue(menu.performKeyEquivalent(with: try keyEvent(delete, keyCode: 117, flags: .function, in: window)))
        XCTAssertEqual(target.fired, [MenuCommandID.findNext, MenuCommandID.findPrevious, MenuCommandID.deleteBytes])
    }

    /// What the whole feature rests on, through `NSApp.sendEvent` as a real
    /// key press goes: a bare F3 on the menu bar is answered by the menu
    /// before the focused view's `keyDown` sees it.
    func testTheMenuBarAnswersABareKeyBeforeTheFocusedView() throws {
        final class Target: NSObject {
            var fired = 0
            @objc func act(_ sender: Any?) { fired += 1 }
        }
        final class KeyView: NSView {
            var keys = 0
            override var acceptsFirstResponder: Bool { true }
            override func keyDown(with event: NSEvent) { keys += 1 }
        }
        let saved = NSApp.mainMenu
        defer { NSApp.mainMenu = saved }
        let target = Target()
        let bar = NSMenu()
        let top = bar.addItem(withTitle: "Test", action: nil, keyEquivalent: "")
        top.submenu = NSMenu(title: "Test")
        let item = top.submenu!.addItem(withTitle: "Find Again", action: #selector(Target.act(_:)),
                                        keyEquivalent: String(UnicodeScalar(UInt32(NSF3FunctionKey))!))
        item.keyEquivalentModifierMask = []
        item.target = target
        NSApp.mainMenu = bar

        let window = makeTestWindow()
        defer { window.close() }
        let view = KeyView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView = view
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        guard NSApp.keyWindow === window else { throw XCTSkip("the test window did not become key") }

        let f3 = String(UnicodeScalar(UInt32(NSF3FunctionKey))!)
        NSApp.sendEvent(try keyEvent(f3, keyCode: 99, flags: .function, in: window))

        XCTAssertEqual(target.fired, 1, "the menu took the key")
        XCTAssertEqual(view.keys, 0, "the focused view never saw it")
    }

    func testAKeyEventReadsAsAShortcut() {
        XCTAssertEqual(KeyboardShortcuts.shortcut(keyCode: 5, characters: "G", flags: [.command, .shift]),
                       KeyShortcut(storage: "shift+primary+g"))
        XCTAssertEqual(KeyboardShortcuts.shortcut(keyCode: 44, characters: "?", flags: [.command, .shift]),
                       KeyShortcut(storage: "primary+?"))
        let f3 = String(UnicodeScalar(UInt32(NSF3FunctionKey))!)
        XCTAssertEqual(KeyboardShortcuts.shortcut(keyCode: 99, characters: f3, flags: [.shift, .function]),
                       KeyShortcut(storage: "shift+F3"))
        XCTAssertNil(KeyboardShortcuts.shortcut(keyCode: 36, characters: "\r", flags: .command), "Return")
        XCTAssertNil(KeyboardShortcuts.shortcut(keyCode: 49, characters: " ", flags: .command), "Space")
    }

    // MARK: - The Shortcuts tab

    private func makeTab() throws -> (SettingsWindowController, ShortcutsSettingsViewController) {
        let settings = SettingsWindowController()
        settings.showShortcuts(nil)
        let tab = settings.shortcuts
        _ = tab.view
        tab.viewWillAppear()
        return (settings, tab)
    }

    func testChoosingAProfileAppliesIt() throws {
        let (settings, tab) = try makeTab()
        defer { settings.close() }
        XCTAssertEqual(tab.shownChoice, .profile(.standard))

        tab.choose(.profile(.hxd))

        XCTAssertEqual(KeyboardShortcuts.choice, .profile(.hxd))
        XCTAssertEqual(KeyboardShortcuts.shortcut(for: MenuCommandID.goTo), KeyShortcut(storage: "primary+g"))
        XCTAssertEqual(tab.shownShortcut(for: MenuCommandID.findNext), "F3")
    }

    /// Typing a shortcut on a shipped profile changes a copy of it, and a
    /// conflict is allowed, marked and offered for fixing.
    func testEditingMakesACustomCopyAndMarksTheConflict() throws {
        let (settings, tab) = try makeTab()
        defer { settings.close() }
        tab.choose(.profile(.hxd))

        tab.beginRecording(MenuCommandID.find)
        tab.record(KeyShortcut(storage: "F3")!, for: MenuCommandID.find)

        XCTAssertEqual(KeyboardShortcuts.choice, .custom)
        XCTAssertEqual(KeyboardShortcuts.storedCustom?.base, .hxd)
        XCTAssertEqual(tab.shownChoice, .custom)
        XCTAssertTrue(tab.isNextConflictOffered)
        XCTAssertTrue(tab.statusText.contains("Edit ▸ Find Next"), tab.statusText)
        XCTAssertEqual(tab.shownShortcut(for: MenuCommandID.find), "⚠ F3")
        XCTAssertEqual(tab.shownShortcut(for: MenuCommandID.findNext), "⚠ F3")
        XCTAssertEqual(KeyboardShortcuts.shortcut(for: MenuCommandID.find), KeyShortcut(storage: "F3"),
                       "Find comes first in the menu, so it answers")
        XCTAssertNil(KeyboardShortcuts.shortcut(for: MenuCommandID.findNext))

        tab.pressNextConflict()
        let selected = try XCTUnwrap(tab.selectedCommandForTesting)
        XCTAssertTrue([MenuCommandID.find, MenuCommandID.findNext].contains(selected))

        // Fixing it: Find gets its own key again.
        tab.record(KeyShortcut(storage: "primary+f")!, for: MenuCommandID.find)
        XCTAssertFalse(tab.isNextConflictOffered)
        XCTAssertEqual(tab.shownShortcut(for: MenuCommandID.findNext), "F3")
        XCTAssertEqual(KeyboardShortcuts.storedCustom?.changes.isEmpty, true,
                       "back to HxD's own key is no change at all")
    }

    /// A tone gives way to the selection's text colour on a selected row,
    /// instead of red on accent blue.
    func testACellReadsOnASelectedRow() {
        let cell = ShortcutCellView()
        let field = NSTextField(labelWithString: "⚠ F3")
        cell.addSubview(field)
        cell.textField = field
        cell.tone = .conflict
        XCTAssertEqual(field.textColor, SemanticColors.bad)
        cell.backgroundStyle = .emphasized
        XCTAssertEqual(field.textColor, .alternateSelectedControlTextColor)
        cell.backgroundStyle = .normal
        XCTAssertEqual(field.textColor, SemanticColors.bad)
    }

    /// The field to type in replaces the text, and keeps its own colours on
    /// the selected row.
    func testTheRecorderFieldReplacesTheText() {
        let cell = ShortcutCellView()
        let field = NSTextField(labelWithString: "⌘F")
        cell.addSubview(field)
        cell.textField = field
        cell.showsRecorder = true
        let recorder = try? XCTUnwrap(cell.recorder)
        XCTAssertEqual(recorder?.isHidden, false)
        XCTAssertTrue(field.isHidden)
        cell.backgroundStyle = .emphasized
        XCTAssertEqual(recorder?.placeholder.textColor, .placeholderTextColor)
        cell.showsRecorder = false
        XCTAssertEqual(recorder?.isHidden, true)
        XCTAssertFalse(field.isHidden)
    }

    /// Only a double-click on the shortcut itself opens the field.
    func testADoubleClickOnTheShortcutOpensTheField() throws {
        let (settings, tab) = try makeTab()
        defer { settings.close() }
        let outline = tab.outlineForTesting
        let row = try XCTUnwrap(tab.rowForTesting(MenuCommandID.find))

        tab.handleDoubleClick(row: row, column: 0)
        XCTAssertNil(tab.recordingCommand, "the command's name only selects")

        tab.handleDoubleClick(row: row, column: 1)
        XCTAssertEqual(tab.recordingCommand, MenuCommandID.find)
        XCTAssertEqual(tab.selectedCommandForTesting, MenuCommandID.find)
        XCTAssertTrue(tab.isRecorderShown(for: MenuCommandID.find))
        XCTAssertEqual(outline.selectedRow, row)
    }

    /// ⌫ on a selected command removes its shortcut without opening the field.
    func testBackspaceOnASelectedCommandRemovesItsShortcut() throws {
        let (settings, tab) = try makeTab()
        defer { settings.close() }
        let outline = tab.outlineForTesting
        let row = try XCTUnwrap(tab.rowForTesting(MenuCommandID.find))
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: UInt16(kVK_Delete)))
        outline.keyDown(with: event)
        XCTAssertNil(KeyboardShortcuts.shortcut(for: MenuCommandID.find))
        XCTAssertEqual(KeyboardShortcuts.choice, .custom)
        XCTAssertNil(tab.recordingCommand)
    }

    /// A right-click offers New Shortcut… and Remove Shortcut.
    func testTheRowMenu() throws {
        let (settings, tab) = try makeTab()
        defer { settings.close() }
        let items = tab.rowMenuItems(for: MenuCommandID.find)
        XCTAssertEqual(items.map(\.title), ["New Shortcut…", "Remove Shortcut"])
        XCTAssertEqual(items.map(\.enabled), [true, true])

        tab.pickRowMenuItem("New Shortcut…", for: MenuCommandID.find)
        XCTAssertEqual(tab.recordingCommand, MenuCommandID.find)

        tab.pickRowMenuItem("Remove Shortcut", for: MenuCommandID.find)
        XCTAssertNil(tab.recordingCommand)
        XCTAssertNil(KeyboardShortcuts.shortcut(for: MenuCommandID.find))
        XCTAssertEqual(tab.rowMenuItems(for: MenuCommandID.find).map(\.enabled), [true, false],
                       "nothing left to remove")
    }

    /// Giving a command a shortcut leaves the list where it was.
    func testTheListKeepsItsPlaceAfterAChange() throws {
        let (settings, tab) = try makeTab()
        defer { settings.close() }
        tab.view.layoutSubtreeIfNeeded()
        let outline = tab.outlineForTesting
        let clip = try XCTUnwrap(outline.enclosingScrollView?.contentView)
        let row = try XCTUnwrap(tab.rowForTesting(MenuCommandID.goTo))
        outline.scroll(NSPoint(x: 0, y: outline.rect(ofRow: row).minY - 60))
        let before = clip.bounds.origin.y
        XCTAssertGreaterThan(before, 0)

        tab.beginRecording(MenuCommandID.goTo)
        tab.record(KeyShortcut(storage: "primary+k")!, for: MenuCommandID.goTo)

        XCTAssertEqual(KeyboardShortcuts.shortcut(for: MenuCommandID.goTo), KeyShortcut(storage: "primary+k"))
        XCTAssertEqual(clip.bounds.origin.y, before, accuracy: 0.5)
    }

    /// A menu's group cannot be collapsed, so no triangle is drawn over its name.
    func testGroupsHaveNoDisclosureTriangle() {
        let outline = ShortcutOutlineView()
        XCTAssertEqual(outline.frameOfOutlineCell(atRow: 0), .zero)
    }

    func testAKeyThatTypesIsRefused() throws {
        let (settings, tab) = try makeTab()
        defer { settings.close() }
        tab.beginRecording(MenuCommandID.find)
        tab.record(KeyShortcut(storage: "a")!, for: MenuCommandID.find)
        XCTAssertEqual(KeyboardShortcuts.choice, .profile(.standard), "nothing changed")
        XCTAssertTrue(tab.statusText.contains("needs ⌘ or ⌃"), tab.statusText)

        tab.record(KeyShortcut(storage: "primary+left")!, for: MenuCommandID.find)
        XCTAssertTrue(tab.statusText.contains("moves the caret"), tab.statusText)
        XCTAssertEqual(KeyboardShortcuts.choice, .profile(.standard))
    }

    /// The custom profile is always based on the shipped profile chosen before
    /// it, and keeps what its owner changed — whether Custom is picked from
    /// the menu or a shortcut is edited on the shipped profile.
    func testTheCustomProfileIsBasedOnTheChosenShippedOne() throws {
        var custom = CustomShortcuts(base: .standard)
        custom.set(KeyShortcut(storage: "primary+k"), for: MenuCommandID.find, toolIdentifiers: [])
        KeyboardShortcuts.set(custom: custom)
        let (settings, tab) = try makeTab()
        defer { settings.close() }

        tab.choose(.profile(.hxd))
        tab.choose(.custom)

        XCTAssertEqual(KeyboardShortcuts.storedCustom?.base, .hxd)
        XCTAssertEqual(KeyboardShortcuts.shortcut(for: MenuCommandID.find), KeyShortcut(storage: "primary+k"),
                       "the owner's change is kept")
        XCTAssertEqual(KeyboardShortcuts.shortcut(for: MenuCommandID.findNext), KeyShortcut(storage: "F3"))

        // Editing on Default moves it onto Default, the change still kept.
        tab.choose(.profile(.standard))
        tab.record(KeyShortcut(storage: "primary+j")!, for: MenuCommandID.goTo)
        XCTAssertEqual(KeyboardShortcuts.choice, .custom)
        XCTAssertEqual(KeyboardShortcuts.storedCustom?.base, .standard)
        XCTAssertEqual(KeyboardShortcuts.storedCustom?.changes.keys.sorted(),
                       [MenuCommandID.find, MenuCommandID.goTo])
        XCTAssertEqual(KeyboardShortcuts.shortcut(for: MenuCommandID.findNext), KeyShortcut(storage: "primary+g"))
    }

    /// Reset Custom To is the one thing that discards changes, so it asks —
    /// and a no leaves everything as it was, and says so.
    func testResetAsksBeforeDiscardingChanges() throws {
        var custom = CustomShortcuts(base: .standard)
        custom.set(KeyShortcut(storage: "primary+k"), for: MenuCommandID.find, toolIdentifiers: [])
        KeyboardShortcuts.set(custom: custom)
        KeyboardShortcuts.set(choice: .custom)
        let (settings, tab) = try makeTab()
        defer { settings.close() }

        ShortcutsSettingsViewController.replaceAnswerForTesting = .alertSecondButtonReturn
        tab.resetCustom(to: .hxd)
        XCTAssertEqual(KeyboardShortcuts.storedCustom, custom)
        XCTAssertTrue(tab.statusText.hasPrefix("Nothing changed"), tab.statusText)

        ShortcutsSettingsViewController.replaceAnswerForTesting = .alertFirstButtonReturn
        tab.resetCustom(to: .hxd)
        XCTAssertEqual(KeyboardShortcuts.storedCustom, CustomShortcuts(base: .hxd))
    }

    /// Even a custom profile with no changes is reset only after a yes.
    func testResetAsksEvenWithNothingChanged() throws {
        KeyboardShortcuts.set(custom: CustomShortcuts(base: .standard))
        KeyboardShortcuts.set(choice: .custom)
        let (settings, tab) = try makeTab()
        defer { settings.close() }
        ShortcutsSettingsViewController.replaceAnswerForTesting = .alertSecondButtonReturn
        tab.resetCustom(to: .hxd)
        XCTAssertEqual(KeyboardShortcuts.storedCustom?.base, .standard, "a no changes nothing")
        XCTAssertTrue(tab.statusText.hasPrefix("Nothing changed"), tab.statusText)
    }

    /// Reset Custom To is shown with the custom profile only.
    func testResetIsHiddenWithAReadyMadeProfile() throws {
        let (settings, tab) = try makeTab()
        defer { settings.close() }
        XCTAssertFalse(tab.isResetOffered, "Default")
        tab.choose(.profile(.hxd))
        XCTAssertFalse(tab.isResetOffered, "HxD")
        tab.choose(.custom)
        XCTAssertTrue(tab.isResetOffered)
    }

    /// The filter matches the command's name only, never its shortcut.
    func testTheFilterFindsByNameOnly() throws {
        let (settings, tab) = try makeTab()
        defer { settings.close() }
        tab.filter("find next")
        XCTAssertEqual(tab.shownCommands, [MenuCommandID.findNext])
        tab.filter("⌥⌘L")
        XCTAssertEqual(tab.shownCommands, [], "a shortcut finds nothing")
        tab.filter("")
        XCTAssertEqual(tab.shownCommands.count, KeyboardShortcuts.commands.count)
    }
}
