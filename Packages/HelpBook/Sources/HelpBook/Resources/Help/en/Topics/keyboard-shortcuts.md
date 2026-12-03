# Keyboard Shortcuts

> Settings ▸ Shortcuts — which keys the menu commands answer to: the program's own, those of HxD, or a set of your own.

@covers settings.shortcuts
@covers settings.shortcuts.profiles
@covers settings.shortcuts.editor
@covers settings.shortcuts.conflicts

The **Profile** menu chooses which set of shortcuts the menus answer to. The change applies at once, in every window. This book names the keys of the Default profile.

## Profiles

- **Default** — the program's own shortcuts, those of a Mac application where the system has one: **⌘G** finds the next match, **⌘L** goes to an address, **⌘V** pastes over the bytes.
- **HxD** — the shortcuts of HxD for Windows, for a technician whose hands learned them there. The Ctrl key of HxD is ⌘ on a Mac.
- **Custom** — a set of your own, based on Default or on HxD.

HxD differs from Default in these commands:

- **Find Next** — **F3** instead of ⌘G; **Find Previous** — **⇧F3** instead of ⇧⌘G.
- **Go To Position…** — **⌘G** instead of ⌘L.
- **Paste Insert…** — **⌘V**; **Paste**, which overwrites the bytes, moves to **⌘B**.
- **Delete Bytes…** — **⌦** (Del on a PC keyboard): removes the selection, or the byte at the cursor.
- **Select Block…** — **⌘E**. **Use Selection for Find** has no shortcut in HxD.
- **Redo** — **⌘Y** instead of ⇧⌘Z.

⌘V and ⌦ change the length of the file under HxD: the bytes after the edit move. As with every such edit in this program, each one asks for confirmation first, unless that is turned off in **General** ([[topic:editing|Editing Bytes]]). When no command has ⌦, as under Default, ⌦ in overwrite mode fills the byte with 00 and the length stays.

HxD's Replace and Copy Offset have no counterpart in this program. On most Mac keyboards the function keys control brightness and volume; F3 then has to be pressed together with Fn, unless "Use F1, F2, etc. keys as standard function keys" is turned on in the keyboard settings of macOS.

## Changing a shortcut

1. Double-click the shortcut of a command in the list, or select the command and press Return. A field opens in place of the shortcut.
2. Press the new combination. **⌫** leaves the command without a shortcut; **Esc** cancels.

A right-click on a command opens a menu with **New Shortcut…** and **Remove Shortcut**. **⌫** on a selected command, without opening the field, also removes its shortcut.

Default and HxD are never changed. The Custom profile is based on the one of them chosen before it: choosing **Custom**, or changing a shortcut while Default or HxD is chosen, makes that profile its base. The shortcuts you changed are kept; every other command has the base profile's shortcut. In the Custom profile a changed shortcut is shown in bold. **Remove Shortcut** leaves the selected command without one, and **Restore** gives it back the shortcut of the base profile. **Reset Custom To** discards every change and makes the Custom profile a plain copy of Default or HxD; the program asks first.

The field above the list shows only the commands whose name or shortcut contains the text typed in it.

A letter, a digit or an arrow needs ⌘ or ⌃: without them the key is typed into the dump or into a text field. ⌘ and ⇧⌘ with an arrow move the cursor in the dump and cannot be given to a command. Function keys and ⌦ may be used on their own.

## Conflicts

A shortcut may be given to two commands — usually in the middle of moving it from one to the other. Both commands are marked ⚠ in red, and the line under the list says so; **Next Conflict** selects them one after another. Until the conflict is resolved, the key acts only for the command that comes first in the menu bar; the other shows no shortcut in its menu.

## Text fields and lists

In the find bar, in a form or in a note, ⌘X, ⌘C, ⌘V, ⌘A, ⌘Z and ⇧⌘Z always edit the text, whichever command the profile gives them: under HxD, ⌘V pastes text into a field and inserts bytes in the dump. ⌦ reaches a menu command only from the dump; in a text field it deletes the next character, and in the lists of the Go To and Segments forms it removes the selected row. Function keys reach the menu from everywhere: F3 finds the next match from the find bar.
