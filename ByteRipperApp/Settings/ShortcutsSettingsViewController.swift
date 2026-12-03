import AppPalette
import Carbon.HIToolbox
import Cocoa
import HelpBook
import HelpUI
import KeyBindings
import Localization

/// The Shortcuts tab of the Settings window (`Design/KEYBOARD_SHORTCUTS.md`):
/// which profile the menus answer to, and the editor of the custom one.
///
/// The shipped profiles are shown as they are and never change. Changing a
/// shortcut always changes the custom profile, and the custom profile is
/// always based on the shipped profile chosen before it: choosing Custom, or
/// changing a shortcut while Default or HxD is chosen, moves it onto that
/// profile, keeping every shortcut its owner changed
/// (`CustomShortcuts.rebase`). So a profile someone chose never turns into
/// something else under them, and nothing they set up is lost. Only Reset
/// Custom To discards changes, and it asks first.
///
/// A conflict — one shortcut given to two commands — is allowed to stand: it is
/// often the middle of moving a key from one command to another. Both rows are
/// marked, the line under the list says so and offers the next one, and the
/// menu bar meanwhile gives the key to the first of the commands only.
final class ShortcutsSettingsViewController: NSViewController {
    private let profilePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let profileCaption = NSTextField(wrappingLabelWithString: "")
    private let resetPopup = NSPopUpButton(frame: .zero, pullsDown: true)
    private let searchField = NSSearchField()
    private let outline = ShortcutOutlineView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let nextConflictButton = NSButton(title: "", target: nil, action: nil)
    private let clearButton = NSButton(title: "", target: nil, action: nil)
    private let restoreButton = NSButton(title: "", target: nil, action: nil)

    private static let commandColumn = NSUserInterfaceItemIdentifier("command")
    private static let shortcutColumn = NSUserInterfaceItemIdentifier("shortcut")

    /// One menu's commands, as the list shows them.
    private final class Group: NSObject {
        let title: String
        var rows: [Row]
        init(title: String, rows: [Row]) {
            self.title = title
            self.rows = rows
        }
    }

    private final class Row: NSObject {
        let command: MenuCommand
        init(_ command: MenuCommand) { self.command = command }
    }

    private var groups: [Group] = []
    /// The command whose shortcut is being typed, if one is.
    private(set) var recordingCommand: String?
    /// A sentence about the last thing that happened, shown in place of the
    /// conflicts line until the next change.
    private var message: String?
    private var observer: NSObjectProtocol?

    // MARK: - The view

    // help: settings.shortcuts
    override func loadView() {
        let root = NSView()

        // help: settings.shortcuts.profiles
        let profileLabel = NSTextField(labelWithString: L("Profile:"))
        profilePopup.addItem(withTitle: Self.name(of: .standard))
        profilePopup.lastItem?.representedObject = ShortcutChoice.profile(.standard).storageString
        profilePopup.addItem(withTitle: Self.name(of: .hxd))
        profilePopup.lastItem?.representedObject = ShortcutChoice.profile(.hxd).storageString
        profilePopup.menu?.addItem(.separator())
        profilePopup.addItem(withTitle: L("Custom"))
        profilePopup.lastItem?.representedObject = ShortcutChoice.custom.storageString
        profilePopup.target = self
        profilePopup.action = #selector(profileChanged(_:))
        ControlHelp.describe(profilePopup, L("Which keyboard shortcuts the menus answer to"))

        resetPopup.addItem(withTitle: L("Reset Custom To"))
        for profile in ShortcutProfileID.allCases {
            resetPopup.addItem(withTitle: Self.name(of: profile))
            resetPopup.lastItem?.representedObject = profile.rawValue
        }
        resetPopup.target = self
        resetPopup.action = #selector(resetChosen(_:))
        ControlHelp.describe(resetPopup, L("Replace the custom profile with a copy of a shipped one"))

        let help = HelpButton.standard(for: .topic(.keyboardShortcuts))

        profileCaption.font = .systemFont(ofSize: 11)
        profileCaption.textColor = .secondaryLabelColor
        profileCaption.maximumNumberOfLines = 0

        searchField.placeholderString = L("Command or shortcut")
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        ControlHelp.describe(searchField, L("Show only the commands whose name or shortcut contains this text"))

        // help: settings.shortcuts.editor
        let commandColumn = NSTableColumn(identifier: Self.commandColumn)
        commandColumn.title = L("Command")
        commandColumn.resizingMask = .autoresizingMask
        let shortcutColumn = NSTableColumn(identifier: Self.shortcutColumn)
        shortcutColumn.title = L("Shortcut")
        shortcutColumn.width = 130
        shortcutColumn.minWidth = 110
        shortcutColumn.resizingMask = []
        outline.addTableColumn(commandColumn)
        outline.addTableColumn(shortcutColumn)
        outline.outlineTableColumn = commandColumn
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.style = .inset
        outline.usesAlternatingRowBackgroundColors = false
        outline.floatsGroupRows = true
        outline.indentationPerLevel = 0
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(outlineClicked(_:))
        outline.doubleAction = #selector(outlineDoubleClicked(_:))
        outline.isRecording = { [weak self] in self?.recordingCommand != nil }
        outline.onKey = { [weak self] event in self?.recordKey(event) }
        outline.onReturn = { [weak self] in self?.beginRecordingSelection() }
        outline.onResign = { [weak self] in self?.stopRecording() }
        ControlHelp.describe(outline, L("The menu commands and their shortcuts. Click a shortcut to type a new one."))

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        // help: settings.shortcuts.conflicts
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.maximumNumberOfLines = 0
        nextConflictButton.title = L("Next Conflict")
        nextConflictButton.bezelStyle = .push
        nextConflictButton.controlSize = .small
        nextConflictButton.target = self
        nextConflictButton.action = #selector(showNextConflict(_:))
        ControlHelp.describe(nextConflictButton, L("Select the next command whose shortcut another command also has"))

        clearButton.title = L("Remove Shortcut")
        clearButton.target = self
        clearButton.action = #selector(clearShortcut(_:))
        ControlHelp.describe(clearButton, L("Leave the selected command without a shortcut"))
        restoreButton.title = L("Restore")
        restoreButton.target = self
        restoreButton.action = #selector(restoreShortcut(_:))
        ControlHelp.describe(restoreButton, L("Give the selected command back the shortcut of the base profile"))

        let topRow = NSStackView(views: [profileLabel, profilePopup, resetPopup])
        topRow.orientation = .horizontal
        topRow.spacing = 8
        let buttonRow = NSStackView(views: [clearButton, restoreButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8

        for subview in [topRow, help, profileCaption, searchField, scroll, statusLabel, nextConflictButton, buttonRow] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            topRow.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            topRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            topRow.trailingAnchor.constraint(lessThanOrEqualTo: help.leadingAnchor, constant: -8),
            help.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            help.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            profileCaption.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 10),
            profileCaption.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            profileCaption.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            searchField.topAnchor.constraint(equalTo: profileCaption.bottomAnchor, constant: 14),
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            scroll.heightAnchor.constraint(equalToConstant: 320),

            statusLabel.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: nextConflictButton.leadingAnchor, constant: -8),
            nextConflictButton.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            nextConflictButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            buttonRow.topAnchor.constraint(greaterThanOrEqualTo: statusLabel.bottomAnchor, constant: 10),
            buttonRow.topAnchor.constraint(greaterThanOrEqualTo: nextConflictButton.bottomAnchor, constant: 10),
            buttonRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            buttonRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),

            SettingsMetrics.pinnedWidth(of: root, preferring: 600),
        ])
        statusLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        view = root
        reload()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reload()
        observer = NotificationCenter.default.addObserver(
            forName: KeyboardShortcuts.didChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            // Posted on the main thread, by `KeyboardShortcuts.set`; with no
            // queue the list is current before `set` returns.
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        stopRecording()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    static func name(of profile: ShortcutProfileID) -> String {
        switch profile {
        case .standard: return L("Default")
        case .hxd: return "HxD"
        }
    }

    // MARK: - State

    private var choice: ShortcutChoice { KeyboardShortcuts.choice }
    private var bindings: [String: KeyShortcut] { KeyboardShortcuts.bindings }

    /// The conflicts of the profile on screen, worked out once per change
    /// rather than once per cell (`refreshConflicts`).
    private var conflicts: [ShortcutConflict] = []
    private var conflictByCommand: [String: ShortcutConflict] = [:]

    private func refreshConflicts() {
        conflicts = ShortcutConflicts.find(in: bindings, order: KeyboardShortcuts.menuOrder)
        conflictByCommand = [:]
        for conflict in conflicts {
            for command in conflict.commands { conflictByCommand[command] = conflict }
        }
    }

    private func conflict(of command: String) -> ShortcutConflict? {
        conflictByCommand[command]
    }

    private func path(of command: String) -> String {
        KeyboardShortcuts.commands.first { $0.id == command }?.path ?? command
    }

    /// Reads the settings into every control and rebuilds the list, keeping the
    /// selection.
    private func reload() {
        refreshConflicts()
        let selected = selectedCommand
        let stored = choice.storageString
        if let index = profilePopup.itemArray.firstIndex(where: { $0.representedObject as? String == stored }) {
            profilePopup.selectItem(at: index)
        }
        profileCaption.stringValue = caption(for: choice)

        let filter = searchField.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        let bindings = bindings
        var built: [Group] = []
        for command in KeyboardShortcuts.commands {
            if !filter.isEmpty {
                let display = bindings[command.id]?.displayString(on: .mac).lowercased() ?? ""
                guard command.title.lowercased().contains(filter) || command.menu.lowercased().contains(filter)
                        || display.contains(filter) else { continue }
            }
            if built.last?.title != command.menu { built.append(Group(title: command.menu, rows: [])) }
            built[built.count - 1].rows.append(Row(command))
        }
        groups = built
        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)
        if let selected { select(selected) }
        updateStatus()
    }

    private func caption(for choice: ShortcutChoice) -> String {
        switch choice {
        case .profile(.standard):
            return L("The app's own shortcuts: those of a Mac app where the system has one. Changing a shortcut switches to the custom profile, based on this one; the shortcuts already changed there are kept.")
        case .profile(.hxd):
            return L("The shortcuts of HxD for Windows: F3 and ⇧F3 find the next and the previous match, ⌘G goes to an address, ⌘B pastes over the bytes, ⌘V inserts and ⌦ deletes — both shift the rest of the file and ask first, unless that is turned off in General. HxD's Ctrl is ⌘ here. Changing a shortcut switches to the custom profile, based on this one; the shortcuts already changed there are kept.")
        case .custom:
            let base = KeyboardShortcuts.storedCustom?.base ?? .standard
            return L("Your own shortcuts, based on %1$@. A shortcut you changed is shown in bold.", Self.name(of: base))
        }
    }

    private func updateStatus() {
        let conflicts = conflicts
        nextConflictButton.isHidden = conflicts.isEmpty
        statusLabel.textColor = conflicts.isEmpty || message != nil ? .secondaryLabelColor : SemanticColors.bad
        if let message {
            statusLabel.stringValue = message
        } else if !conflicts.isEmpty {
            statusLabel.stringValue = L("⚠ Some shortcuts are given to more than one command. Only the first of them in the menu responds; the others are marked.")
        } else {
            statusLabel.stringValue = L("Click a shortcut to type a new one.")
        }
        let command = selectedCommand
        clearButton.isEnabled = command.map { bindings[$0] != nil } ?? false
        restoreButton.isEnabled = command.map { id in
            choice == .custom && KeyboardShortcuts.storedCustom?.changes[id] != nil
        } ?? false
    }

    private var selectedCommand: String? {
        (outline.item(atRow: outline.selectedRow) as? Row)?.command.id
    }

    private func row(of command: String) -> Int? {
        for group in groups {
            if let row = group.rows.first(where: { $0.command.id == command }) {
                let index = outline.row(forItem: row)
                return index >= 0 ? index : nil
            }
        }
        return nil
    }

    private func select(_ command: String) {
        guard let index = row(of: command) else { return }
        outline.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        outline.scrollRowToVisible(index)
    }

    // MARK: - Changing the profile

    @objc private func profileChanged(_ sender: NSPopUpButton) {
        guard let stored = sender.selectedItem?.representedObject as? String,
              let picked = ShortcutChoice(storage: stored) else { return }
        stopRecording()
        message = nil
        // The custom profile is based on the shipped profile chosen before
        // it: a copy of it the first time, and afterwards moved onto it with
        // the shortcuts its owner changed kept (`CustomShortcuts.rebase`).
        if picked == .custom, case .profile(let current) = choice {
            var custom = KeyboardShortcuts.storedCustom ?? CustomShortcuts(base: current)
            custom.rebase(onto: current, toolIdentifiers: KeyboardShortcuts.toolIdentifiers)
            KeyboardShortcuts.set(custom: custom)
        }
        KeyboardShortcuts.set(choice: picked)
    }

    @objc private func resetChosen(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let profile = ShortcutProfileID(rawValue: raw) else { return }
        replaceCustom(with: profile) { [weak self] replaced in
            guard let self, !replaced else { return }
            self.message = L("Nothing changed: the custom profile keeps its shortcuts.")
            self.updateStatus()
        }
    }

    /// Makes the custom profile a fresh copy of `profile` and chooses it —
    /// after asking, when the custom profile has changes that would be lost.
    private func replaceCustom(with profile: ShortcutProfileID, then done: @escaping (Bool) -> Void) {
        let apply = { [weak self] in
            self?.message = nil
            KeyboardShortcuts.set(custom: CustomShortcuts(base: profile))
            KeyboardShortcuts.set(choice: .custom)
            done(true)
        }
        guard let custom = KeyboardShortcuts.storedCustom, !custom.changes.isEmpty else {
            apply()
            return
        }
        let alert = NSAlert()
        alert.messageText = L("Replace the custom profile with a copy of %1$@?", Self.name(of: profile))
        alert.informativeText = L("The shortcuts you changed in it are lost.")
        alert.addButton(withTitle: L("Replace"))
        alert.addButton(withTitle: L("Cancel"))
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            if response == .alertFirstButtonReturn { apply() } else { done(false) }
        }
        if let window = view.window, !MainViewController.isRunningTests {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(Self.replaceAnswerForTesting ?? .alertSecondButtonReturn)
        }
    }

    /// What the replace question is answered with under test, where no sheet
    /// can be clicked.
    static var replaceAnswerForTesting: NSApplication.ModalResponse?

    /// Runs `change` on the custom profile and chooses it. With a shipped
    /// profile on screen, the custom profile is first moved onto it — made a
    /// copy of it, when there is none yet.
    private func editCustom(_ change: (inout CustomShortcuts) -> Void, then done: () -> Void = {}) {
        var custom: CustomShortcuts
        if case .profile(let current) = choice {
            custom = KeyboardShortcuts.storedCustom ?? CustomShortcuts(base: current)
            custom.rebase(onto: current, toolIdentifiers: KeyboardShortcuts.toolIdentifiers)
        } else {
            custom = KeyboardShortcuts.storedCustom ?? CustomShortcuts(base: .standard)
        }
        change(&custom)
        KeyboardShortcuts.set(custom: custom)
        if choice != .custom { KeyboardShortcuts.set(choice: .custom) }
        done()
    }

    // MARK: - Typing a shortcut

    @objc private func outlineClicked(_ sender: Any?) {
        guard outline.clickedColumn >= 0,
              outline.tableColumns[outline.clickedColumn].identifier == Self.shortcutColumn,
              let row = outline.item(atRow: outline.clickedRow) as? Row else {
            stopRecording()
            updateStatus()
            return
        }
        beginRecording(row.command.id)
    }

    @objc private func outlineDoubleClicked(_ sender: Any?) {
        guard let row = outline.item(atRow: outline.clickedRow) as? Row else { return }
        beginRecording(row.command.id)
    }

    private func beginRecordingSelection() {
        guard let command = selectedCommand else { return }
        beginRecording(command)
    }

    /// Starts listening for the keys of `command`'s new shortcut.
    func beginRecording(_ command: String) {
        let previous = recordingCommand
        recordingCommand = command
        view.window?.makeFirstResponder(outline)
        message = L("Type the new shortcut for “%1$@”. ⌫ removes it; Esc cancels.",
                    path(of: command))
        reloadRows(previous, command)
        updateStatus()
    }

    private func stopRecording() {
        guard let command = recordingCommand else { return }
        recordingCommand = nil
        message = nil
        reloadRows(command)
        updateStatus()
    }

    private func reloadRows(_ commands: String?...) {
        let rows = IndexSet(commands.compactMap { $0.flatMap(row(of:)) })
        guard !rows.isEmpty else { return }
        outline.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integersIn: 0..<outline.numberOfColumns))
    }

    /// A key pressed while a shortcut is being typed.
    func recordKey(_ event: NSEvent) {
        guard let command = recordingCommand else { return }
        let bare = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if event.keyCode == UInt16(kVK_Escape), bare {
            message = nil
            stopRecording()
            return
        }
        if event.keyCode == UInt16(kVK_Delete), bare {
            commit(nil, for: command)
            return
        }
        guard let shortcut = KeyboardShortcuts.shortcut(from: event) else {
            message = L("This key cannot be a shortcut. Type another, or press Esc.")
            updateStatus()
            return
        }
        record(shortcut, for: command)
    }

    /// Gives `command` the shortcut typed for it, or explains why it cannot
    /// have it. Internal so a test can type one without an event.
    func record(_ shortcut: KeyShortcut, for command: String) {
        let display = shortcut.displayString(on: .mac)
        switch shortcut.problem(on: .mac) {
        case .needsCommandModifier:
            message = L("%1$@ needs ⌘ or ⌃: without them the key is typed into the dump or a text field.", display)
            updateStatus()
        case .reservedForCaret:
            message = L("%1$@ moves the caret in the dump and cannot be given to a command.", display)
            updateStatus()
        case .unavailableOnPlatform:
            updateStatus()
        case nil:
            commit(shortcut, for: command)
        }
    }

    private func commit(_ shortcut: KeyShortcut?, for command: String) {
        recordingCommand = nil
        message = nil
        editCustom({ custom in
            custom.set(shortcut, for: command, toolIdentifiers: KeyboardShortcuts.toolIdentifiers)
        }, then: {
            self.refreshConflicts()
            if let shortcut, let conflict = self.conflict(of: command) {
                let others = conflict.commands.filter { $0 != command }.map(self.path(of:))
                self.message = L("%1$@ is also the shortcut of %2$@. Only %3$@ responds to it.",
                                 shortcut.displayString(on: .mac), others.joined(separator: ", "),
                                 self.path(of: conflict.responder))
            }
            self.select(command)
            self.updateStatus()
        })
        reloadRows(command)
    }

    // MARK: - Buttons

    @objc private func clearShortcut(_ sender: Any?) {
        guard let command = selectedCommand else { return }
        commit(nil, for: command)
    }

    @objc private func restoreShortcut(_ sender: Any?) {
        guard let command = selectedCommand, choice == .custom else { return }
        message = nil
        editCustom({ $0.restore(command) }, then: {
            select(command)
            updateStatus()
        })
    }

    @objc private func showNextConflict(_ sender: Any?) {
        let conflicted = Set(conflicts.flatMap(\.commands))
        guard !conflicted.isEmpty else { return }
        let start = outline.selectedRow
        let count = outline.numberOfRows
        for step in 1...max(count, 1) {
            let index = (start + step + count) % count
            if let row = outline.item(atRow: index) as? Row, conflicted.contains(row.command.id) {
                outline.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                outline.scrollRowToVisible(index)
                message = nil
                updateStatus()
                return
            }
        }
    }

    @objc private func searchChanged(_ sender: Any?) {
        stopRecording()
        reload()
    }

    // MARK: - For the tests

    var shownChoice: ShortcutChoice? {
        (profilePopup.selectedItem?.representedObject as? String).flatMap(ShortcutChoice.init(storage:))
    }

    func choose(_ choice: ShortcutChoice) {
        guard let index = profilePopup.itemArray.firstIndex(where: {
            $0.representedObject as? String == choice.storageString
        }) else { return }
        profilePopup.selectItem(at: index)
        profileChanged(profilePopup)
    }

    var statusText: String { statusLabel.stringValue }
    func resetCustom(to profile: ShortcutProfileID) {
        guard let index = resetPopup.itemArray.firstIndex(where: { $0.representedObject as? String == profile.rawValue })
        else { return }
        resetPopup.selectItem(at: index)
        resetChosen(resetPopup)
    }
    var isNextConflictOffered: Bool { !nextConflictButton.isHidden }
    func pressNextConflict() { showNextConflict(nil) }
    var selectedCommandForTesting: String? { selectedCommand }
    func filter(_ text: String) {
        searchField.stringValue = text
        searchChanged(nil)
    }
    var shownCommands: [String] { groups.flatMap { $0.rows.map(\.command.id) } }

    /// The shortcut cell's text for `command`, as the list draws it.
    func shownShortcut(for command: String) -> String? {
        guard let index = row(of: command),
              let column = outline.tableColumns.firstIndex(where: { $0.identifier == Self.shortcutColumn }),
              let cell = outline.view(atColumn: column, row: index, makeIfNecessary: true) as? NSTableCellView
        else { return nil }
        return cell.textField?.stringValue
    }
}

// MARK: - The list

extension ShortcutsSettingsViewController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return groups.count }
        return (item as? Group)?.rows.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return groups[index] }
        return (item as! Group).rows[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is Group
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        item is Group
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is Row
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        false
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        if let recording = recordingCommand, recording != selectedCommand { stopRecording() }
        updateStatus()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let group = item as? Group {
            let cell = makeCell(identifier: NSUserInterfaceItemIdentifier("group"), in: outlineView)
            cell.textField?.stringValue = group.title
            cell.textField?.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
            cell.tone = .secondary
            return cell
        }
        guard let row = item as? Row, let tableColumn else { return nil }
        let command = row.command.id
        let cell = makeCell(identifier: tableColumn.identifier, in: outlineView)
        guard let field = cell.textField else { return cell }
        field.toolTip = nil
        if tableColumn.identifier == Self.commandColumn {
            field.stringValue = row.command.title
            field.font = .systemFont(ofSize: NSFont.systemFontSize)
            cell.tone = .normal
            return cell
        }
        let changed = choice == .custom && KeyboardShortcuts.storedCustom?.changes[command] != nil
        field.font = changed ? .boldSystemFont(ofSize: NSFont.systemFontSize) : .systemFont(ofSize: NSFont.systemFontSize)
        field.alignment = .left
        if recordingCommand == command {
            field.stringValue = L("Type a shortcut…")
            // Italic as well as coloured: the row being recorded is the
            // selected one, where the colour gives way to the selection's.
            field.font = NSFontManager.shared.convert(.systemFont(ofSize: NSFont.systemFontSize),
                                                      toHaveTrait: .italicFontMask)
            cell.tone = .recording
            return cell
        }
        let shortcut = bindings[command]
        field.stringValue = shortcut?.displayString(on: .mac) ?? ""
        cell.tone = .normal
        if let conflict = conflict(of: command) {
            field.stringValue = "⚠ " + field.stringValue
            cell.tone = .conflict
            let others = conflict.commands.filter { $0 != command }.map(path(of:))
            field.toolTip = L("Also the shortcut of %1$@. Only %2$@ responds to it.",
                              others.joined(separator: ", "), path(of: conflict.responder))
        }
        return cell
    }

    private func makeCell(identifier: NSUserInterfaceItemIdentifier, in outlineView: NSOutlineView) -> ShortcutCellView {
        if let reused = outlineView.makeView(withIdentifier: identifier, owner: self) as? ShortcutCellView {
            return reused
        }
        let cell = ShortcutCellView()
        cell.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}

/// A cell of the shortcut list, whose text colour follows its row's selection.
///
/// A label in `labelColor` is turned white on a selected row by AppKit; a
/// label in any other colour is not, and the accent blue of "Type a
/// shortcut…" on the accent-blue selection could not be read at all. So the
/// cell holds what its text means, and picks the colour from that and from
/// the row's background: on an emphasized selection every tone is the
/// selection's own text colour.
final class ShortcutCellView: NSTableCellView {
    enum Tone {
        case normal, secondary, recording, conflict
    }

    var tone: Tone = .normal {
        didSet { applyColour() }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColour() }
    }

    private func applyColour() {
        guard backgroundStyle != .emphasized else {
            textField?.textColor = .alternateSelectedControlTextColor
            return
        }
        switch tone {
        case .normal: textField?.textColor = .labelColor
        case .secondary: textField?.textColor = .secondaryLabelColor
        case .recording: textField?.textColor = .controlAccentColor
        case .conflict: textField?.textColor = SemanticColors.bad
        }
    }

    /// The colour the text is drawn in, for the tests.
    var textColourForTesting: NSColor? { textField?.textColor }
}

/// The list of commands, which also takes the keys of a shortcut being typed.
///
/// One responder for the whole list rather than a recorder control per row:
/// rows are reused as the list scrolls and reloads, and a recorder that is a
/// row's view would lose the focus with its row. The list keeps the focus
/// while a shortcut is typed and hands each key to the controller.
///
/// `performKeyEquivalent` is where a ⌘ chord is caught: the window offers it to
/// its views before the menu bar sees it, so ⌘Q typed as a shortcut is recorded
/// rather than quitting.
final class ShortcutOutlineView: NSOutlineView {
    var isRecording: (() -> Bool)?
    var onKey: ((NSEvent) -> Void)?
    var onReturn: (() -> Void)?
    var onResign: (() -> Void)?

    /// No disclosure triangle: a menu's group is always open (it cannot be
    /// collapsed), so the triangle would only be drawn over the menu's name,
    /// which starts where it would stand.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, window?.firstResponder === self, isRecording?() == true {
            onKey?(event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if isRecording?() == true {
            onKey?(event)
            return
        }
        let bare = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if bare, event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
            onReturn?()
            return
        }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onResign?() }
        return resigned
    }
}
