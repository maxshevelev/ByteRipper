import XCTest
@testable import KeyBindings

final class KeyShortcutTests: XCTestCase {
    func testStoredFormReadsBack() {
        for text in ["primary+s", "shift+primary+s", "shift+F3", "forward-delete", "option+primary+left",
                     "control+primary+f", "primary+plus", "primary+?", "primary+,", "F20"] {
            XCTAssertEqual(KeyShortcut(storage: text)?.storageString, text, text)
        }
    }

    func testStoredFormRefusesWhatIsNotAShortcut() {
        for text in ["", "primary+", "primary+shift", "F21", "F0", "meta+a", "primary+primary+a", "primary+ab", "primary+ ",
                     "shift+primary+/", "shift+primary+?"] {
            XCTAssertNil(KeyShortcut(storage: text), text)
        }
    }

    /// AppKit's "S" is ⇧S, and ⇧⌘/ is ⌘?: one chord, one shortcut.
    func testNormalFormMakesOneChordOneShortcut() {
        XCTAssertEqual(KeyShortcut(.character("S"), .primary), KeyShortcut(.character("s"), [.primary, .shift]))
        XCTAssertEqual(KeyShortcut(.character("?"), [.primary, .shift]), KeyShortcut(.character("?"), .primary))
        XCTAssertEqual(KeyShortcut(.function(3), .shift).modifiers, .shift, "Shift stays on a key that types nothing")
    }

    func testDisplayOnBothPlatforms() {
        let goTo = KeyShortcut(storage: "option+primary+l")!
        XCTAssertEqual(goTo.displayString(on: .mac), "⌥⌘L")
        XCTAssertEqual(goTo.displayString(on: .windows), "Ctrl+Alt+L")
        let findPrevious = KeyShortcut(storage: "shift+F3")!
        XCTAssertEqual(findPrevious.displayString(on: .mac), "⇧F3")
        XCTAssertEqual(findPrevious.displayString(on: .windows), "Shift+F3")
        XCTAssertEqual(KeyShortcut(storage: "forward-delete")!.displayString(on: .mac), "⌦")
        XCTAssertEqual(KeyShortcut(storage: "forward-delete")!.displayString(on: .windows), "Del")
        XCTAssertEqual(KeyShortcut(storage: "option+shift+primary+right")!.displayString(on: .mac), "⌥⇧⌘→")
        XCTAssertEqual(KeyShortcut(storage: "control+primary+f")!.displayString(on: .windows), "⌃+Ctrl+F",
                       "no Windows key stands for ⌃")
    }

    func testRules() {
        XCTAssertEqual(KeyShortcut(storage: "a")?.problem(), .needsCommandModifier)
        XCTAssertEqual(KeyShortcut(storage: "option+a")?.problem(), .needsCommandModifier)
        XCTAssertEqual(KeyShortcut(storage: "left")?.problem(), .needsCommandModifier)
        XCTAssertEqual(KeyShortcut(storage: "primary+left")?.problem(), .reservedForCaret)
        XCTAssertEqual(KeyShortcut(storage: "shift+primary+down")?.problem(), .reservedForCaret)
        XCTAssertNil(KeyShortcut(storage: "option+primary+left")?.problem())
        XCTAssertNil(KeyShortcut(storage: "F3")?.problem())
        XCTAssertNil(KeyShortcut(storage: "forward-delete")?.problem())
        XCTAssertNil(KeyShortcut(storage: "control+a")?.problem())
        XCTAssertEqual(KeyShortcut(storage: "control+primary+f")?.problem(on: .windows), .unavailableOnPlatform)
        XCTAssertNil(KeyShortcut(storage: "control+primary+f")?.problem(on: .mac))
    }
}

final class ShortcutProfileTests: XCTestCase {
    private let tools = ["uefi", "me", "fit"]

    func testShippedProfilesHaveNoConflictsAndKeepTheRules() {
        for profile in ShortcutProfileID.allCases {
            let bindings = ShortcutCatalog.bindings(for: profile, toolIdentifiers: tools)
            XCTAssertEqual(ShortcutConflicts.find(in: bindings, order: []), [], "\(profile)")
            for (command, shortcut) in bindings {
                XCTAssertNil(shortcut.problem(on: .mac), "\(profile) \(command) \(shortcut)")
            }
        }
    }

    func testToolsTakeTheDigits() {
        let bindings = ShortcutCatalog.bindings(for: .standard, toolIdentifiers: tools)
        XCTAssertEqual(bindings[MenuCommandID.noTool]?.storageString, "primary+0")
        XCTAssertEqual(bindings[MenuCommandID.tool("uefi")]?.storageString, "primary+1")
        XCTAssertEqual(bindings[MenuCommandID.tool("fit")]?.storageString, "primary+3")
        let many = (0..<12).map { "t\($0)" }
        let withMany = ShortcutCatalog.bindings(for: .standard, toolIdentifiers: many)
        XCTAssertEqual(withMany[MenuCommandID.tool("t8")]?.storageString, "primary+9")
        XCTAssertNil(withMany[MenuCommandID.tool("t9")], "digits run out at nine")
    }

    /// The keys in the HxD screenshots, Ctrl read as primary.
    func testHxDProfile() {
        let hxd = ShortcutCatalog.bindings(for: .hxd, toolIdentifiers: tools)
        let expected: [String: String] = [
            MenuCommandID.undo: "primary+z",
            MenuCommandID.cut: "primary+x",
            MenuCommandID.copy: "primary+c",
            MenuCommandID.pasteInsert: "primary+v",
            MenuCommandID.paste: "primary+b",
            MenuCommandID.deleteBytes: "forward-delete",
            MenuCommandID.selectBlock: "primary+e",
            MenuCommandID.selectAll: "primary+a",
            MenuCommandID.find: "primary+f",
            MenuCommandID.findNext: "F3",
            MenuCommandID.findPrevious: "shift+F3",
            MenuCommandID.goTo: "primary+g",
        ]
        for (command, shortcut) in expected {
            XCTAssertEqual(hxd[command]?.storageString, shortcut, command)
        }
        XCTAssertNil(hxd[MenuCommandID.useSelectionForFind])
        XCTAssertEqual(hxd[MenuCommandID.save]?.storageString, "primary+s", "the rest stays Default")
    }

    func testConflictsInMenuOrder() {
        var bindings = ShortcutCatalog.bindings(for: .standard, toolIdentifiers: [])
        bindings[MenuCommandID.goTo] = KeyShortcut(storage: "primary+g")
        let order = [MenuCommandID.findNext, MenuCommandID.goTo]
        let conflicts = ShortcutConflicts.find(in: bindings, order: order)
        XCTAssertEqual(conflicts.count, 1)
        XCTAssertEqual(conflicts.first?.commands, [MenuCommandID.findNext, MenuCommandID.goTo])
        let resolved = ShortcutConflicts.resolved(bindings, order: order)
        XCTAssertEqual(resolved[MenuCommandID.findNext]?.storageString, "primary+g")
        XCTAssertNil(resolved[MenuCommandID.goTo])
        // Reversed order, reversed winner.
        let reversed = ShortcutConflicts.find(in: bindings, order: order.reversed())
        XCTAssertEqual(reversed.first?.responder, MenuCommandID.goTo)
    }
}

final class CustomShortcutsTests: XCTestCase {
    func testChangesOverTheBase() {
        var custom = CustomShortcuts(base: .hxd)
        custom.set(KeyShortcut(storage: "primary+k"), for: MenuCommandID.find, toolIdentifiers: [])
        custom.set(nil, for: MenuCommandID.save, toolIdentifiers: [])
        let bindings = custom.bindings(toolIdentifiers: [])
        XCTAssertEqual(bindings[MenuCommandID.find]?.storageString, "primary+k")
        XCTAssertNil(bindings[MenuCommandID.save])
        XCTAssertEqual(bindings[MenuCommandID.findNext]?.storageString, "F3", "the base shows through")
    }

    func testSettingTheBaseShortcutForgetsTheChange() {
        var custom = CustomShortcuts(base: .standard)
        custom.set(KeyShortcut(storage: "primary+k"), for: MenuCommandID.find, toolIdentifiers: [])
        custom.set(KeyShortcut(storage: "primary+f"), for: MenuCommandID.find, toolIdentifiers: [])
        XCTAssertTrue(custom.changes.isEmpty)
        custom.set(nil, for: MenuCommandID.find, toolIdentifiers: [])
        custom.restore(MenuCommandID.find)
        XCTAssertEqual(custom, CustomShortcuts(base: .standard))
    }

    func testRebaseKeepsWhatWasSetAndTakesTheRestFromTheNewBase() {
        var custom = CustomShortcuts(base: .standard)
        custom.set(KeyShortcut(storage: "primary+k"), for: MenuCommandID.find, toolIdentifiers: [])
        custom.set(KeyShortcut(storage: "F3"), for: MenuCommandID.findNext, toolIdentifiers: [])
        custom.rebase(onto: .hxd, toolIdentifiers: [])
        XCTAssertEqual(custom.base, .hxd)
        XCTAssertEqual(custom.changes.keys.sorted(), [MenuCommandID.find], "F3 is HxD's own: no change any more")
        let bindings = custom.bindings(toolIdentifiers: [])
        XCTAssertEqual(bindings[MenuCommandID.find]?.storageString, "primary+k")
        XCTAssertEqual(bindings[MenuCommandID.goTo]?.storageString, "primary+g", "the rest is HxD's")
    }

    func testStoredFormReadsBack() {
        var custom = CustomShortcuts(base: .hxd)
        custom.set(KeyShortcut(storage: "primary+k"), for: MenuCommandID.find, toolIdentifiers: [])
        custom.set(nil, for: MenuCommandID.goTo, toolIdentifiers: [])
        let data = custom.encoded()
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       #"{"base":"hxd","changes":{"menu.edit.find":"primary+k","menu.edit.go-to":""}}"#)
        XCTAssertEqual(CustomShortcuts(encoded: data), custom)
    }

    func testAnUnreadableChangeIsDroppedNotTheProfile() {
        let data = Data(#"{"base":"default","changes":{"a":"hyper+x","b":"primary+k"}}"#.utf8)
        let custom = CustomShortcuts(encoded: data)
        XCTAssertEqual(custom?.changes.count, 1)
        XCTAssertNil(CustomShortcuts(encoded: Data(#"{"base":"emacs"}"#.utf8)))
    }

    func testChoice() {
        for choice in [ShortcutChoice.custom, .profile(.standard), .profile(.hxd)] {
            XCTAssertEqual(ShortcutChoice(storage: choice.storageString), choice)
        }
        XCTAssertNil(ShortcutChoice(storage: "vim"))
    }
}
