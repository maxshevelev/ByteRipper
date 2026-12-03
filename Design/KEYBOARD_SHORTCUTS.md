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
Mac; `Ctrl+Alt+L`, `Shift+F3`, `Del` on Windows. A `control` shortcut is drawn on
Windows with the Mac's `⌃` (`⌃+Ctrl+F`): no Windows key stands for it, and
naming one would promise a key that does nothing.

The stored form is `storageString`: modifier names and the key joined by `+`
(`shift+primary+s`, `shift+F3`, `forward-delete`, `primary+plus`). The tables in
`ShortcutCatalog` are written in it, so they read the same in Swift, in the
preferences and in the web edition's port.

A character key is held in AppKit's normal form: a letter lowercase with Shift
as a modifier, any other character as Shift produces it (`?`, not ⇧/). The
recorder reads the character with Shift applied, so ⇧⌘/ is recorded as ⌘?.
The stored form refuses `shift` with a character that is not a letter
(`shift+primary+/` does not read): reading it as ⌘/ would be another shortcut
than the one written.

## Profiles

- **Default** (`standard`, stored as `default`) — the keys the menu always had.
- **HxD** — Default with HxD's differences: Find Next F3, Find Previous ⇧F3,
  Go To primary+G, Paste Insert primary+V, Paste (overwrite) primary+B, Delete
  Bytes ⌦, Select Block primary+E, Use Selection for Find none, Redo primary+Y.
  HxD's Replace and Copy Offset have nothing to bind to.
- **Custom** — a shipped profile and a list of changes over it. Changes, not a
  full table: a command added later, or a key a shipped profile later moves,
  reaches a custom profile wherever its owner has not decided otherwise.

Shipped profiles never change. The custom profile is always based on the
shipped profile chosen before it: choosing Custom, or changing a shortcut while
Default or HxD is chosen, moves it onto that profile
(`CustomShortcuts.rebase`) — every shortcut its owner changed is kept, every
other command takes the new base's, and a change the new base already makes
stops being one. So nothing set up is ever lost by choosing. Only Reset Custom
To discards the changes. It is shown only while Custom is chosen, and it
always asks first, even when nothing was changed.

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

## The editor

A double-click on a shortcut (or Return on a selected command) opens a field
in its cell; a single click only selects, and a double-click on a command's
name does nothing more. The field is drawn, not focused: the list keeps the
focus and takes the keys (`ShortcutOutlineView`), since a row's view is reused
as the list reloads. ⌫ or ⌦ on a selected command with no field open removes
its shortcut; a right-click offers New Shortcut… and Remove Shortcut. After a
change the list keeps its scroll position.

## Conflicts

A conflict is allowed to stand: it is the middle of moving a key from one
command to another. The tab marks both rows, says so under the list and offers
Next Conflict. The menu bar meanwhile carries the key on the first of the
commands in menu order only (`ShortcutConflicts.resolved`), so a key never has
two meanings and the menus show which command it has.

## Text and lists keep their keys

AppKit offers every key-down, a bare one included, to the key window's
`performKeyEquivalent` and then to the menu bar before the view with the focus
sees it in `keyDown`. That is what lets a profile give ⌘V to Paste Insert or ⌦
to Delete Bytes in the dump — and what would take them from the find bar, a
form, a note, and the lists that remove a row on ⌦ (the Go To form's
bookmarks, the Segments form's list). `ShortcutTextGuard`, a local key-down
monitor, keeps them where they belong:

- while an `NSTextView` (every field editor, every text view) has the focus,
  ⌘X, ⌘C, ⌘V, ⌘A, ⌘Z and ⇧⌘Z go to its own cut/copy/paste/select all/undo/redo
  when the profile gives that key to another command;
- ⌦ — bare, or with ⇧ or ⌥ — reaches a command only while the dump (`HexView`)
  has the focus; with anything else focused it goes to that view's `keyDown`.

Function keys still reach the menu from anywhere: HxD's F3 finds the next
match from the find bar, as in HxD.

## Edits that shift the file

Under HxD, ⌘V (Paste Insert…) and ⌦ (Delete Bytes…: the selection, or the byte
at the caret) change the file's length, as they do in HxD. They keep this
program's rule (§7.2): each asks for confirmation first, unless the person has
turned the shifting-edit warnings off (Settings ▸ General, or "Do not ask
again"). Under Default, ⌦ in overwrite mode fills the byte with 00 and the
length stays; in insert mode the dump's own ⌦ already deletes with a shift.

## Sentences that name a key

A sentence that tells the reader to press a menu command's key takes the key
from the profile — `KeyboardShortcuts.gesture(for:)`, which falls back to the
menu path ("Edit ▸ Undo") when the profile gives the command none: the Go To
form's empty bookmark list, the line after an Update in Parent.

**Known limitation:** the tool-modules (UEFITool, FITTool, ZoneSketch) say "⌘Z
takes it back" after an edit. A module cannot see the app, so it cannot read
the profile; ⌘Z is Undo in both shipped profiles, and only a custom profile
that moves Undo makes the sentence wrong. Passing the undo key through
`ToolModuleKit` would fix it if that ever matters.

## The web edition

Port `Packages/KeyBindings` as it is: the identifiers, the stored form, the
tables, the rules and the conflicts. Use `.windows` for display and checks on
Windows and Linux, `.mac` on a Mac.

On a PC keyboard Del and Backspace are two keys, where a Mac has ⌫ and Fn+⌫.
Under HxD on Windows both must do what they do in HxD — matched against HxD
itself — while keeping this program's rule: every edit that shifts the file,
by Del or by Backspace, asks for confirmation first unless the person has
turned the shifting-edit warnings off. The text guard is the browser's own
behaviour there — a page handler sees a key after the focused field — except
for the shell's native menu, whose accelerators come first exactly as AppKit's
do.
