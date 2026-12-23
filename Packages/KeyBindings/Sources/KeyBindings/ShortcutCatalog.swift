/// The identifiers of the menu commands a shortcut can be given to.
///
/// A command's identifier is its help anchor where it has one
/// (`menu.edit.find-next`), and named the same way where it has none, so one
/// name follows the command from the menu to the help and into the settings
/// file. The menu bar sets each on its item; the profiles below are keyed by
/// them.
public enum MenuCommandID {
    // ByteRipper (the app menu)
    public static let about = "menu.app.about"
    public static let checkForUpdate = "menu.app.check-for-update"
    public static let settings = "menu.app.settings"
    public static let hide = "menu.app.hide"
    public static let quit = "menu.app.quit"

    // File
    public static let newFile = "menu.file.new"
    public static let newWindow = "menu.file.new-window"
    public static let newTab = "menu.file.new-tab"
    public static let open = "menu.file.open"
    public static let compareWith = "menu.file.compare-with"
    public static let save = "menu.file.save"
    public static let saveAs = "menu.file.save-as"
    public static let revert = "menu.file.revert"
    public static let updateInParent = "menu.file.update-in-parent"
    public static let saveAsProject = "menu.file.save-as-project"
    public static let closeProject = "menu.file.close-project"
    public static let insertAtStart = "menu.file.insert-at-start"
    public static let append = "menu.file.append"
    public static let duplicate = "menu.file.duplicate"
    public static let close = "menu.file.close"
    public static let closeWindow = "menu.file.close-window"

    // Edit
    public static let undo = "menu.edit.undo"
    public static let redo = "menu.edit.redo"
    public static let cut = "menu.edit.cut"
    public static let copy = "menu.edit.copy"
    public static let paste = "menu.edit.paste"
    public static let pasteInsert = "menu.edit.paste-insert"
    public static let deleteBytes = "menu.edit.delete-bytes"
    public static let insertMode = "menu.edit.insert-mode"
    public static let copyToOtherPane = "menu.edit.copy-to-other-pane"
    public static let selectBlock = "menu.edit.select-block"
    public static let fill = "menu.edit.fill"
    public static let selectAll = "menu.edit.select-all"
    public static let find = "menu.edit.find"
    public static let findNext = "menu.edit.find-next"
    public static let findPrevious = "menu.edit.find-previous"
    public static let useSelectionForFind = "menu.edit.use-selection"
    public static let findInFunctions = "menu.edit.find-in-functions"
    public static let toggleBookmark = "menu.edit.bookmark-toggle"
    public static let editBookmark = "menu.edit.bookmark-edit"
    public static let goTo = "menu.edit.go-to"
    public static let addCut = "menu.edit.add-cut"
    public static let merge = "menu.edit.merge"
    public static let segments = "menu.edit.segments"

    // View
    public static let paneLayout = "menu.view.pane-layout"
    public static let swapPanes = "menu.view.swap-panes"
    public static let minimap = "menu.view.minimap"
    public static let minimapOverview = "menu.view.minimap-overview"
    public static let back = "menu.view.back"
    public static let forward = "menu.view.forward"
    public static let nextDifference = "menu.view.next-difference"
    public static let previousDifference = "menu.view.previous-difference"
    public static let nextSame = "menu.view.next-same"
    public static let previousSame = "menu.view.previous-same"
    public static func wordSize(_ bytes: Int) -> String { "menu.view.word-size.\(bytes)" }
    public static let zoomIn = "menu.view.zoom-in"
    public static let zoomOut = "menu.view.zoom-out"
    public static let fullScreen = "menu.view.full-screen"

    // Tools: None, then one per tool-module, which only the app knows.
    public static let noTool = "menu.tools.none"
    public static func tool(_ identifier: String) -> String { "menu.tools.\(identifier)" }

    // Window
    public static let minimize = "menu.window.minimize"
    public static let zoomWindow = "menu.window.zoom"
    public static let agent = "menu.window.agent"
    public static let notes = "menu.window.notes"
    public static let cpuidLookup = "menu.window.cpuid-lookup"
    public static let analysisServer = "menu.window.analysis-server"

    // Help
    public static let helpBook = "menu.help.book"
    public static let gettingStarted = "menu.help.getting-started"
    public static let editingConstraints = "menu.help.editing-constraints"
    public static let glossaryUEFI = "menu.help.glossary-uefi"
    public static let glossaryME = "menu.help.glossary-me"
    public static let provenance = "menu.help.provenance"
}

/// A profile the app ships.
public enum ShortcutProfileID: String, CaseIterable, Sendable {
    /// The app's own keys: a Mac app's where the platform has one, ⌘G for
    /// Find Next, ⌘L for Go To.
    case standard = "default"
    /// The keys of HxD, the hex editor most technicians learned on Windows:
    /// F3 for Find Again, Ctrl+G for Go To, Ctrl+V pasting by inserting and
    /// Ctrl+B by overwriting. Ctrl is primary, so on a Mac they are ⌘.
    case hxd
}

public enum ShortcutCatalog {
    private static func keys(_ table: KeyValuePairs<String, String>) -> [String: KeyShortcut] {
        Dictionary(uniqueKeysWithValues: table.map { ($0.key, KeyShortcut(storage: $0.value)!) })
    }

    /// The Default profile, apart from the Tools menu (see `bindings`). A
    /// command missing here has no shortcut.
    static let standard: [String: KeyShortcut] = keys([
        MenuCommandID.settings: "primary+,",
        MenuCommandID.hide: "primary+h",
        MenuCommandID.quit: "primary+q",

        MenuCommandID.newFile: "primary+n",
        MenuCommandID.newWindow: "shift+primary+n",
        MenuCommandID.newTab: "primary+t",
        MenuCommandID.open: "primary+o",
        MenuCommandID.compareWith: "option+primary+o",
        MenuCommandID.save: "primary+s",
        MenuCommandID.saveAs: "shift+primary+s",
        MenuCommandID.close: "primary+w",
        MenuCommandID.closeWindow: "shift+primary+w",

        MenuCommandID.undo: "primary+z",
        MenuCommandID.redo: "shift+primary+z",
        MenuCommandID.cut: "primary+x",
        MenuCommandID.copy: "primary+c",
        MenuCommandID.paste: "primary+v",
        MenuCommandID.insertMode: "option+primary+i",
        MenuCommandID.copyToOtherPane: "option+primary+c",
        MenuCommandID.selectAll: "primary+a",
        MenuCommandID.find: "primary+f",
        MenuCommandID.findNext: "primary+g",
        MenuCommandID.findPrevious: "shift+primary+g",
        MenuCommandID.useSelectionForFind: "primary+e",
        MenuCommandID.findInFunctions: "shift+primary+f",
        MenuCommandID.toggleBookmark: "primary+d",
        MenuCommandID.editBookmark: "shift+primary+d",
        MenuCommandID.goTo: "primary+l",
        MenuCommandID.segments: "option+primary+s",

        MenuCommandID.paneLayout: "option+primary+l",
        MenuCommandID.minimap: "shift+primary+m",
        MenuCommandID.minimapOverview: "option+primary+m",
        MenuCommandID.back: "primary+[",
        MenuCommandID.forward: "primary+]",
        MenuCommandID.nextDifference: "option+primary+right",
        MenuCommandID.previousDifference: "option+primary+left",
        MenuCommandID.nextSame: "option+shift+primary+right",
        MenuCommandID.previousSame: "option+shift+primary+left",
        MenuCommandID.zoomIn: "primary+=",
        MenuCommandID.zoomOut: "primary+-",
        MenuCommandID.fullScreen: "control+primary+f",

        MenuCommandID.noTool: "primary+0",

        MenuCommandID.minimize: "primary+m",

        MenuCommandID.helpBook: "primary+?",
    ])

    /// What HxD changes against Default; nil takes a command's shortcut away.
    ///
    /// From HxD's Edit and Search menus. Its commands this app has no
    /// counterpart for — Replace (Ctrl+R), Copy Offset (Alt+Ins) — have
    /// nothing to bind; the rest keep their Default keys, which are HxD's too
    /// wherever HxD has one (Ctrl+Z, X, C, A, F, S, O, N).
    static let hxdChanges: [String: KeyShortcut?] = [
        // Ctrl+Y, as in HxD 2 and every Windows editor.
        MenuCommandID.redo: KeyShortcut(storage: "primary+y"),
        // Paste write is Ctrl+B and Paste insert Ctrl+V. In the dump this
        // app's Paste overwrites, so it takes Ctrl+B; a text field still
        // pastes on primary+V whatever the profile.
        MenuCommandID.paste: KeyShortcut(storage: "primary+b"),
        MenuCommandID.pasteInsert: KeyShortcut(storage: "primary+v"),
        MenuCommandID.deleteBytes: KeyShortcut(storage: "forward-delete"),
        MenuCommandID.selectBlock: KeyShortcut(storage: "primary+e"),
        // HxD has no such command, and Select Block took its key.
        MenuCommandID.useSelectionForFind: nil,
        MenuCommandID.findNext: KeyShortcut(storage: "F3"),
        MenuCommandID.findPrevious: KeyShortcut(storage: "shift+F3"),
        MenuCommandID.goTo: KeyShortcut(storage: "primary+g"),
    ]

    /// Every shortcut of a profile. `toolIdentifiers` are the Tools menu's
    /// tool-modules in its order: they take primary+1 to primary+9 in every
    /// profile, as many as there are digits for.
    public static func bindings(for profile: ShortcutProfileID,
                                toolIdentifiers: [String]) -> [String: KeyShortcut] {
        var result = standard
        for (index, identifier) in toolIdentifiers.prefix(9).enumerated() {
            result[MenuCommandID.tool(identifier)] = KeyShortcut(.character(Character(String(index + 1))), .primary)
        }
        if profile == .hxd {
            for (command, shortcut) in hxdChanges { result[command] = shortcut }
        }
        return result
    }
}
