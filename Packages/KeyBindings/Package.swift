// swift-tools-version: 5.9
//
//  KeyBindings — the keyboard shortcuts of the menu commands: the profiles the
//  app ships (Default, and HxD for someone whose hands learned the keys on
//  Windows), a custom profile kept as changes over one of them, the rules a
//  shortcut must keep, and the conflicts between commands.
//
//  A package of its own because it is the part of the feature that is pure
//  data and rules, with nothing of AppKit in it: the app applies it to the
//  menu bar and the Settings tab edits it, and the web edition ports it
//  unchanged. The modifier the platform's commands are made with is named
//  `primary` here, not ⌘: it is Command on a Mac and Ctrl on Windows, so one
//  table serves both (`Design/KEYBOARD_SHORTCUTS.md`).
//
//  It links nothing.
//

import PackageDescription

let package = Package(
    name: "KeyBindings",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "KeyBindings", targets: ["KeyBindings"])
    ],
    targets: [
        .target(name: "KeyBindings"),
        .testTarget(name: "KeyBindingsTests", dependencies: ["KeyBindings"])
    ]
)
