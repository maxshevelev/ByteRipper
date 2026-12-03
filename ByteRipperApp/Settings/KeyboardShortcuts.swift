import Carbon.HIToolbox
import Cocoa
import KeyBindings
import Localization

/// The keyboard shortcuts the menu bar answers to (`Design/KEYBOARD_SHORTCUTS.md`):
/// which profile is chosen, the custom profile, and the bridge between the
/// pure `KeyBindings` model and AppKit's menus and key events.
///
/// Read live from `AppDefaults.store`, written through `set`, the way the
/// other settings are. A change is applied to the menu bar at once — every
/// window shares the one bar, so there is nothing per window to update — and
/// announced for the Settings tab and the menus built from the bar's keys.
@MainActor enum KeyboardShortcuts {
    static let choiceKey = "KeyboardShortcutProfile"
    static let customKey = "KeyboardShortcutsCustom"
    static let didChangeNotification = Notification.Name("KeyboardShortcutsDidChange")

    /// The profile the menus answer to. Default until someone picks another.
    static var choice: ShortcutChoice {
        guard let stored = AppDefaults.store.string(forKey: choiceKey),
              let choice = ShortcutChoice(storage: stored) else { return .profile(.standard) }
        // Custom chosen with nothing stored is a file someone edited by hand:
        // the default is the honest reading of it.
        if choice == .custom, storedCustom == nil { return .profile(.standard) }
        return choice
    }

    /// The custom profile as stored; nil until someone first edits one.
    static var storedCustom: CustomShortcuts? {
        AppDefaults.store.data(forKey: customKey).flatMap(CustomShortcuts.init(encoded:))
    }

    static func set(choice: ShortcutChoice) {
        AppDefaults.store.set(choice.storageString, forKey: choiceKey)
        didChange()
    }

    static func set(custom: CustomShortcuts) {
        AppDefaults.store.set(custom.encoded(), forKey: customKey)
        didChange()
    }

    /// Back to Default with no custom profile (used by tests).
    static func resetToDefaults() {
        AppDefaults.store.removeObject(forKey: choiceKey)
        AppDefaults.store.removeObject(forKey: customKey)
        didChange()
    }

    /// The Tools menu's tool-modules, in its order: they take ⌘1…⌘9.
    ///
    /// A closure, not `\.identifier`: a key path through an existential
    /// metatype crashes the compiler (Swift 6.4.2, SILGen).
    static var toolIdentifiers: [String] { ToolRegistry.modules.map { $0.identifier } }

    /// Every shortcut of a profile, conflicts included.
    static func bindings(for choice: ShortcutChoice) -> [String: KeyShortcut] {
        switch choice {
        case .profile(let profile):
            return ShortcutCatalog.bindings(for: profile, toolIdentifiers: toolIdentifiers)
        case .custom:
            return (storedCustom ?? CustomShortcuts(base: .standard)).bindings(toolIdentifiers: toolIdentifiers)
        }
    }

    /// The chosen profile's shortcuts, conflicts included.
    ///
    /// Kept until the next change: the Settings tab asks for them once per
    /// cell, and the text guard once per keystroke in any field, and reading
    /// them means decoding the custom profile from the defaults.
    static var bindings: [String: KeyShortcut] {
        if let cachedBindings { return cachedBindings }
        let computed = bindings(for: choice)
        cachedBindings = computed
        return computed
    }

    /// The shortcuts the menu bar actually carries: the chosen profile's,
    /// with each conflict left to the first of its commands in the menu.
    static var effectiveBindings: [String: KeyShortcut] {
        if let cachedEffectiveBindings { return cachedEffectiveBindings }
        let computed = ShortcutConflicts.resolved(bindings, order: menuOrder)
        cachedEffectiveBindings = computed
        return computed
    }

    private static var cachedBindings: [String: KeyShortcut]?
    private static var cachedEffectiveBindings: [String: KeyShortcut]?

    private static func forgetBindings() {
        cachedBindings = nil
        cachedEffectiveBindings = nil
    }

    /// What a command answers to now, as the menu bar has it. For the menus
    /// and the sentences that repeat a menu command's key — a pane header's
    /// File items, the bookmarks form's hint, the line after an Update in
    /// Parent — so they say what the bar says.
    static func shortcut(for command: String) -> KeyShortcut? {
        effectiveBindings[command]
    }

    /// The shortcut as the menus draw it, or nil.
    static func displayString(for command: String) -> String? {
        shortcut(for: command)?.displayString(on: .mac)
    }

    /// How a sentence tells the reader to give `command`: its shortcut, or —
    /// when the profile gives it none — where it is in the menus,
    /// "Edit ▸ Undo".
    static func gesture(for command: String) -> String {
        displayString(for: command) ?? commands.first { $0.id == command }?.path ?? command
    }

    /// Puts `command`'s shortcut on an item of a menu other than the bar —
    /// one that repeats a command of the bar and answers through its own
    /// action.
    static func showShortcut(of command: String, on item: NSMenuItem) {
        put(shortcut(for: command), on: item)
    }

    /// Sets `item`'s key equivalent to `shortcut`, or clears it.
    ///
    /// A letter with ⇧ is written as AppKit writes it, the capital standing
    /// for the Shift ("N" for ⇧⌘N), so an item reads the same whether its key
    /// came from a profile or was written by hand.
    static func put(_ shortcut: KeyShortcut?, on item: NSMenuItem) {
        guard let shortcut else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
            return
        }
        var key = menuKeyEquivalent(for: shortcut)
        var flags = eventModifiers(for: shortcut.modifiers)
        if case .character(let character) = shortcut.key, character.isLetter, flags.contains(.shift) {
            key = key.uppercased()
            flags.remove(.shift)
        }
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = flags
    }

    private static func didChange() {
        forgetBindings()
        if let menu = NSApp?.mainMenu { apply(to: menu) }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    // MARK: - The menu bar

    /// Every command of the menu bar, in its order: what conflicts are settled
    /// by and what the Settings tab lists.
    ///
    /// Read off a menu bar built for the purpose rather than off the one on
    /// screen. The one on screen renames some of its items as it is validated
    /// — Show Minimap becomes Hide Minimap, Add Bookmark becomes Delete
    /// Bookmark, Merge names its segments — and the list must call a command
    /// by its own name.
    static var commands: [MenuCommand] {
        if let cachedCommands { return cachedCommands }
        let commands = MenuCommand.list(in: MainMenu.build(appTarget: NSObject(), appliesShortcuts: false))
        cachedCommands = commands
        return commands
    }

    private static var cachedCommands: [MenuCommand]?

    /// Forgets the list, for a test that changes what the Tools menu holds.
    static func forgetCommands() {
        cachedCommands = nil
        forgetBindings()
    }

    static var menuOrder: [String] { commands.map(\.id) }

    /// Puts the chosen profile on every command item of `menu` and its
    /// submenus — those that carry a `menu.` identifier — and takes it off
    /// the commands it gives nothing. A shortcut two commands share goes to
    /// the first of them in `order` only, so a key never has two meanings.
    static func apply(to menu: NSMenu, order: [String]? = nil) {
        let resolved = ShortcutConflicts.resolved(bindings, order: order ?? menuOrder)
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if let id = item.identifier?.rawValue, MenuCommand.isCommandID(id) {
                    put(resolved[id], on: item)
                }
                if let submenu = item.submenu { walk(submenu) }
            }
        }
        walk(menu)
    }

    // MARK: - AppKit's spelling

    /// The key equivalent a menu item carries for `shortcut`'s key.
    static func menuKeyEquivalent(for shortcut: KeyShortcut) -> String {
        switch shortcut.key {
        case .character(let character): return String(character)
        case .function(let number): return String(UnicodeScalar(UInt32(NSF1FunctionKey - 1 + number))!)
        case .forwardDelete: return String(UnicodeScalar(UInt32(NSDeleteFunctionKey))!)
        case .left: return String(UnicodeScalar(UInt32(NSLeftArrowFunctionKey))!)
        case .right: return String(UnicodeScalar(UInt32(NSRightArrowFunctionKey))!)
        case .up: return String(UnicodeScalar(UInt32(NSUpArrowFunctionKey))!)
        case .down: return String(UnicodeScalar(UInt32(NSDownArrowFunctionKey))!)
        }
    }

    static func eventModifiers(for modifiers: KeyModifiers) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.primary) { flags.insert(.command) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        return flags
    }

    static func modifiers(for flags: NSEvent.ModifierFlags) -> KeyModifiers {
        var modifiers: KeyModifiers = []
        if flags.contains(.command) { modifiers.insert(.primary) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        return modifiers
    }

    /// The shortcut a key-down event is, or nil for a key no shortcut can be
    /// made of (Return, Tab, Space, Escape, a modifier alone).
    static func shortcut(from event: NSEvent) -> KeyShortcut? {
        guard event.type == .keyDown else { return nil }
        return shortcut(keyCode: event.keyCode,
                        characters: event.charactersIgnoringModifiers ?? "",
                        flags: event.modifierFlags)
    }

    static func shortcut(keyCode: UInt16, characters: String, flags: NSEvent.ModifierFlags) -> KeyShortcut? {
        let modifiers = modifiers(for: flags)
        guard let scalar = characters.unicodeScalars.first else { return nil }
        switch Int(scalar.value) {
        case NSF1FunctionKey...(NSF1FunctionKey + KeyShortcut.functionKeys.upperBound - 1):
            return KeyShortcut(.function(Int(scalar.value) - NSF1FunctionKey + 1), modifiers)
        case NSDeleteFunctionKey: return KeyShortcut(.forwardDelete, modifiers)
        case NSLeftArrowFunctionKey: return KeyShortcut(.left, modifiers)
        case NSRightArrowFunctionKey: return KeyShortcut(.right, modifiers)
        case NSUpArrowFunctionKey: return KeyShortcut(.up, modifiers)
        case NSDownArrowFunctionKey: return KeyShortcut(.down, modifiers)
        default: break
        }
        // A printable character, and not one of the keys that type white
        // space or edit (Space, Tab, Return, ⌫, Escape).
        guard scalar.value > 0x20, scalar.value != 0x7F, scalar.value < 0xF700 else { return nil }
        // With a Russian or Greek layout on, the key types a letter of that
        // alphabet; a menu's ⌘ shortcuts answer to the Latin letter of the
        // same key, so the shortcut is written with that one.
        let character = scalar.isASCII
            ? Character(scalar)
            : (asciiCharacter(keyCode: keyCode, shift: flags.contains(.shift)) ?? Character(scalar))
        return KeyShortcut(.character(character), modifiers)
    }

    /// What `keyCode` types in the ASCII-capable keyboard layout the system
    /// would use for ⌘ shortcuts — the Latin letter a Cyrillic key stands
    /// for in a menu.
    private static func asciiCharacter(keyCode: UInt16, shift: Bool) -> Character? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layoutData.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown),
                                  shift ? UInt32(shiftKey >> 8) & 0xFF : 0,
                                  UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                  &deadKeys, characters.count, &length, &characters)
        }
        guard status == noErr, length == 1, let scalar = UnicodeScalar(characters[0]), scalar.isASCII,
              scalar.value > 0x20 else { return nil }
        return Character(scalar)
    }
}

/// One command of the menu bar, as the Settings tab lists it.
@MainActor struct MenuCommand: Equatable {
    let id: String
    /// The command's own name — "Word Size ▸ 2 Bytes" for an item of a
    /// submenu, so a row says which choice it is.
    let title: String
    /// The menu it is in: File, Edit, … — and the app's name for the app menu.
    let menu: String

    /// What the user reads for it in a sentence: "Edit ▸ Find Next".
    var path: String { menu + " ▸ " + title }

    static func isCommandID(_ id: String) -> Bool { id.hasPrefix("menu.") }

    /// Every command item of a menu bar, in order.
    static func list(in bar: NSMenu) -> [MenuCommand] {
        var result: [MenuCommand] = []
        for top in bar.items {
            guard let submenu = top.submenu else { continue }
            let menuTitle = submenu.title.isEmpty ? MainMenu.appName : submenu.title
            func walk(_ menu: NSMenu, prefix: String) {
                for item in menu.items {
                    if let id = item.identifier?.rawValue, isCommandID(id) {
                        result.append(MenuCommand(id: id, title: prefix + item.title, menu: menuTitle))
                    }
                    if let child = item.submenu { walk(child, prefix: prefix + item.title + " ▸ ") }
                }
            }
            walk(submenu, prefix: "")
        }
        return result
    }
}

/// Keeps the focused view's own keys working whatever the profile
/// (`Design/KEYBOARD_SHORTCUTS.md`, "Text and lists keep their keys").
///
/// AppKit offers every key-down, a bare one included, to the menu bar before
/// the view with the focus sees it. That is what lets a profile take ⌘V for
/// Paste Insert, or ⌦ for Delete Bytes, in the dump — and what would also take
/// them from the find bar, a form's field, a note, and the lists that remove a
/// row on ⌦ (the bookmarks form's, the Segments form's). So:
///
/// - while text has the focus, ⌘X, ⌘C, ⌘V, ⌘A, ⌘Z and ⇧⌘Z do to the text
///   what they do in every Mac app, whichever command the profile gives them;
/// - ⌦ — bare, or with ⇧ or ⌥ — reaches a command only from the dump; with
///   anything else focused it goes to that view.
///
/// Function keys still reach the menu from anywhere: HxD's F3 finds the next
/// match from inside the find bar, as it does in HxD.
@MainActor enum ShortcutTextGuard {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event) ? nil : event
        }
    }

    /// The text editing commands and the keys every Mac app gives them.
    static let textCommands: [(command: String, shortcut: KeyShortcut, action: Selector)] = [
        (MenuCommandID.cut, KeyShortcut(.character("x"), .primary), #selector(NSText.cut(_:))),
        (MenuCommandID.copy, KeyShortcut(.character("c"), .primary), #selector(NSText.copy(_:))),
        (MenuCommandID.paste, KeyShortcut(.character("v"), .primary), #selector(NSText.paste(_:))),
        (MenuCommandID.selectAll, KeyShortcut(.character("a"), .primary), #selector(NSText.selectAll(_:))),
        (MenuCommandID.undo, KeyShortcut(.character("z"), .primary), Selector(("undo:"))),
        (MenuCommandID.redo, KeyShortcut(.character("z"), [.primary, .shift]), Selector(("redo:"))),
    ]

    /// Handles `event` for the view with the focus when the profile would
    /// otherwise send it elsewhere; true when it did.
    static func handle(_ event: NSEvent, in keyWindow: NSWindow? = nil) -> Bool {
        guard let window = keyWindow ?? NSApp.keyWindow, let responder = window.firstResponder,
              let shortcut = KeyboardShortcuts.shortcut(from: event) else { return false }
        let bindings = KeyboardShortcuts.effectiveBindings
        if let text = responder as? NSTextView, text.isSelectable,
           let entry = textCommands.first(where: { $0.shortcut == shortcut }) {
            // The profile left the key where it was: the menu sends the text
            // its command, as it always did.
            guard bindings[entry.command] != shortcut else { return false }
            // Up the chain from the text, as the menu's item would have gone.
            return text.tryToPerform(entry.action, with: window)
        }
        // Anything that is not the dump keeps ⌦ — the window itself too, when
        // nothing in it has the focus: there the key does nothing, rather
        // than delete bytes in a dump that was not focused.
        guard shortcut.key == .forwardDelete, shortcut.modifiers.isDisjoint(with: [.primary, .control]),
              !(responder is HexView), bindings.values.contains(shortcut) else { return false }
        responder.keyDown(with: event)
        return true
    }
}
