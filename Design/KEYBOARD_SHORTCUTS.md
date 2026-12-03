# Keyboard shortcuts: profiles, the custom one, and conflicts

A technician who learned on HxD reaches for F3 to find the next match and for
Ctrl+G to go to an address. When the program answers with something else, that
reads as a defect of the program, not as a difference of habit. So the menu
commands' shortcuts are a setting: a profile the program ships, or a set of the
technician's own.

## The pieces

- **`Packages/KeyBindings`** — pure, links nothing. A shortcut (`KeyShortcut`),
  the rules it must keep, the shipped profiles (`ShortcutCatalog`), the custom
  profile (`CustomShortcuts`), the choice between them (`ShortcutChoice`) and
  the conflicts (`ShortcutConflicts`). Everything here is ported to the web
  edition unchanged.
- **`ByteRipperApp/Settings/KeyboardShortcuts.swift`** — the setting, the bridge
  to AppKit (a key equivalent, an `NSEvent`), putting the profile on the menu
  bar, and `ShortcutTextGuard`.
- **`ByteRipperApp/Settings/ShortcutsSettingsViewController.swift`** — the
  Shortcuts tab.
- **`MainMenu`** names every command item (`MainMenu.command(_:_:)`) and writes
  no key equivalent of its own: the keys are the profile's.

## Commands are named, not matched

Every item of the menu bar that does something carries an identifier,
`menu.<menu>.<command>` — its help anchor where it has one
(`menu.edit.find-next`), the same pattern where it has none. The profiles, the
settings file and the Settings tab all speak in these names; nothing matches an
item by its title, which is translated and which some items change as they are
validated (Show/Hide Minimap, Add/Delete Bookmark, Merge S1 into S0).

The Tools menu's commands are `menu.tools.<module identifier>`, which only the
app knows; the catalogue gives them primary+1 … primary+9 in the menu's order,
in every profile. The rows of Open Recent are not commands.

## `primary`, not ⌘

A shortcut's modifiers are `primary`, `shift`, `option` and `control`.
`primary` is the modifier a platform's own commands use — Command on a Mac,
**Ctrl on Windows**. The web edition under Electron on Windows has no Command
key; with `primary` one table serves both, and HxD's "Ctrl+G" is literally
`primary+g` there. `control` is the Mac's ⌃ alone — a key of its own on a Mac
(⌃⌘F, Enter Full Screen) and nothing on Windows: `problem(on: .windows)` reports
such a shortcut unavailable, and the web edition decides what stands for it.

`displayString(on:)` writes a shortcut for each platform: `⌥⌘L`, `⇧F3`, `⌦` on a
Mac; `Ctrl+Alt+L`, `Shift+F3`, `Del` on Windows.

The stored form is `storageString`: modifier names and the key joined by `+`
(`shift+primary+s`, `shift+F3`, `forward-delete`, `primary+plus`). The tables in
`ShortcutCatalog` are written in it, so they read the same in Swift, in the
preferences and in the web edition's port.

A character key is held in AppKit's normal form: a letter lowercase with Shift
as a modifier, any other character as Shift produces it (`?`, not ⇧/). ⇧⌘/ and
⌘? are one shortcut.

## Profiles

- **Default** (`standard`, stored as `default`) — the keys the menu always had.
- **HxD** — Default with HxD's differences: Find Next F3, Find Previous ⇧F3,
  Go To primary+G, Paste Insert primary+V, Paste (overwrite) primary+B, Delete
  Bytes ⌦, Select Block primary+E, Use Selection for Find none, Redo primary+Y.
  HxD's Replace and Copy Offset have nothing to bind to.
- **Custom** — a shipped profile and a list of changes over it. Changes, not a
  full table: a command added later, or a key a shipped profile later moves,
  reaches a custom profile wherever its owner has not decided otherwise.

Shipped profiles never change. An edit made while one is chosen goes into a copy
of it, which becomes the custom profile; when that would replace a custom
profile with changes of its own, the tab asks first.

Settings: `KeyboardShortcutProfile` (`default` / `hxd` / `custom`) and
`KeyboardShortcutsCustom` (JSON:
`{"base":"hxd","changes":{"menu.edit.go-to":"primary+l","menu.edit.find":""}}`,
an empty string being no shortcut). A change that does not read is dropped, not
the profile.

## The rules

- A key that types — letter, digit, sign — or an arrow needs primary or ⌃.
  Bare, it belongs to whatever has the focus: hex digits and arrows in the dump,
  everything in a text field.
- primary+arrow and primary+Shift+arrow are the dump's caret jumps (§10.5) and
  are refused.
- Function keys and ⌦ may be bare.
- Return, Tab, Space, Escape and ⌫ cannot be shortcuts. In the editor ⌫ removes
  the shortcut and Esc cancels.

## Conflicts

A conflict is allowed to stand: it is the middle of moving a key from one
command to another. The tab marks both rows, says so under the list and offers
Next Conflict. The menu bar meanwhile carries the key on the first of the
commands in menu order only (`ShortcutConflicts.resolved`), so a key never has
two meanings and the menus show which command it has.

## Text keeps its keys

AppKit offers a key to the menu bar before the view with the focus sees it.
That is what lets a profile give ⌘V to Paste Insert or ⌦ to Delete Bytes in
the dump — and what would take them from the find bar, a form or a note.
`ShortcutTextGuard`, a local key-down monitor, keeps them for text: while an
`NSTextView` has the focus, ⌘X, ⌘C, ⌘V, ⌘A, ⌘Z and ⇧⌘Z go to the text's own
cut/copy/paste/select all/undo/redo whatever the profile gives them, and ⌦ goes
to the text when a profile binds it. Function keys still reach the menu: HxD's
F3 finds the next match from the find bar, as in HxD.

## The web edition

Port `Packages/KeyBindings` as it is: the identifiers, the stored form, the
tables, the rules and the conflicts. Use `.windows` for display and checks on
Windows and Linux, `.mac` on a Mac. The text guard is the browser's own
behaviour there — a page handler sees a key after the focused field — except
for the shell's native menu, whose accelerators come first exactly as AppKit's
do.
