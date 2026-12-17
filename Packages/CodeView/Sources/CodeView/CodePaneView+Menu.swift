import ALSplitView
import AnalysisProfiles
import AppKit
import AppPalette
import CodeAnalysis
import Find
import HelpBook
import HelpUI
import Localization
import ToolModuleKit

// The Code panel's context menu and what its items may do.


extension CodePaneView: NSMenuItemValidation {
    /// Edit ▸ Copy (⌘C) with the list of functions in focus copies the
    /// selected function's name. The C copies its own selection, and the
    /// header's name is a selectable field.
    @objc public func copy(_ sender: Any?) {
        guard let name = copyableFunctionName else { return }
        Self.copyToPasteboard(name)
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copy(_:)) { return copyableFunctionName != nil }
        return true
    }

    /// The selected function's name, while the list of functions has the
    /// keyboard.
    var copyableFunctionName: String? {
        guard window?.firstResponder === functionTable, state.list == .functions else { return nil }
        let row = functionTable.selectedRow
        guard row >= 0, let index = state.function(atRow: row) else { return nil }
        return model.functions[index].name
    }

    static func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

extension CodePaneView: NSMenuDelegate {
    /// The right-click menu of the function list and the listing, filled for
    /// the row clicked: Add Annotation…, and Open Annotation for each note
    /// already there.
    func rowMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        return menu
    }

    /// The place a row stands for, and the notes there: in the list of code a
    /// function or a record — a type, a table, a group of variables, a
    /// peripheral; in the listing an instruction. Nil for a heading.
    func place(atRow row: Int, in tableView: NSTableView) -> (location: CodeLocation, name: String, notes: [CodeNote])? {
        guard row >= 0 else { return nil }
        if tableView === functionTable {
            guard state.list == .functions, let item = state.functionRow(at: row) else { return nil }
            if let index = item.node, state.nodes.nodes.indices.contains(index) {
                let node = state.nodes.nodes[index]
                return (CodeLocation(record: node.key), Self.shownName(of: node), notesByRecord[node.key] ?? [])
            }
            guard let index = item.function, model.functions.indices.contains(index) else { return nil }
            let function = model.functions[index]
            let onFunction = (notesByFunction[index] ?? []).filter { $0.location.address == nil }
            return (CodeLocation(function: function.entry), function.name, onFunction)
        }
        let lines = state.lines
        guard row < lines.count else { return nil }
        let line = lines[lines.startIndex + row]
        let function = model.functions[line.function]
        return (CodeLocation(function: function.entry, address: line.instruction.address),
                "\(function.name) @ \(model.displayAddress(line.instruction.address))",
                notesByLine[line.global] ?? [])
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        let tableView = menu === functionTable.menu ? functionTable : table
        fill(menu, forRow: tableView.clickedRow, of: tableView)
    }

    /// The right-click menu of one row: Copy Name, Show Usages and Add
    /// Annotation… on everything the list of code holds.
    func fill(_ menu: NSMenu, forRow row: Int, of tableView: NSTableView) {
        menu.removeAllItems()
        guard let place = place(atRow: row, in: tableView) else { return }
        if tableView === functionTable {
            // help: panel.code.copy-name
            let copy = menu.addItem(withTitle: L("Copy Name"), action: #selector(copyNameChosen(_:)),
                                    keyEquivalent: "")
            copy.target = self
            copy.representedObject = place.name
            // help: panel.code.usages
            let usages = menu.addItem(withTitle: L("Show Usages"), action: #selector(showRowUsagesChosen(_:)),
                                      keyEquivalent: "")
            usages.target = self
            usages.representedObject = CodePlaceBox(location: place.location, name: place.name)
            if state.functionOrder == .calls, state.searchText.isEmpty, state.function(atRow: row) != nil {
                // help: panel.code.function-view
                let only = state.showsOnlyOpenWay
                let ways = menu.addItem(withTitle: only ? L("Show All Paths") : L("Show Only This Path"),
                                        action: #selector(callWaysChosen(_:)), keyEquivalent: "")
                ways.target = self
                ways.representedObject = NSNumber(value: row)
            }
            menu.addItem(.separator())
        }
        for note in place.notes {
            let item = menu.addItem(withTitle: L("Open Annotation “%1$@”", note.title),
                                    action: #selector(openNoteChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = note.id
        }
        guard onAnnotate != nil else { return }
        // help: panel.code.annotate
        let add = menu.addItem(withTitle: L("Add Annotation…"), action: #selector(annotateChosen(_:)),
                               keyEquivalent: "")
        add.target = self
        add.representedObject = CodePlaceBox(location: place.location, name: place.name)
    }

    @objc private func showRowUsagesChosen(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? CodePlaceBox else { return }
        if let entry = box.location.function {
            showUsages(of: .function(entry), name: box.name)
        } else if let record = box.location.record {
            showUsages(ofRecord: record, name: box.name)
        }
    }

    /// The menu of a function's name — in the header, in the C: Show Usages.
    /// `call` is the name's range in the C when the name is a call: then
    /// Jump to Definition, what ⌘-click on it does, comes
    /// first.
    func functionMenu(for index: Int?, call: NSRange? = nil, name: NSRange? = nil) -> NSMenu? {
        guard let index, model.functions.indices.contains(index) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let call {
            let jump = menu.addItem(withTitle: L("Jump to Definition"), action: #selector(jumpToDefinitionChosen(_:)),
                                    keyEquivalent: "")
            jump.target = self
            jump.representedObject = CodeCallBox(function: index, range: call)
        }
        if let name {
            addShowUsages(to: menu, at: name.location, separated: false)
        } else {
            let usages = menu.addItem(withTitle: L("Show Usages"), action: #selector(showUsagesChosen(_:)),
                                      keyEquivalent: "")
            usages.target = self
            usages.representedObject = CodeUsageBox(subject: .function(model.functions[index].entry),
                                                    name: model.functions[index].name)
        }
        return menu
    }

    // help: panel.code.usages
    /// Show Usages for what stands at `character` of the C on screen, when
    /// it has usages to list.
    ///
    /// While the code index is being read nothing says yet what stands at
    /// the place: the item is offered, and asks once the index is here.
    func addShowUsages(to menu: NSMenu, at character: Int?, separated: Bool) {
        guard let character else { return }
        let box: NSObject
        if indexed == nil, isIndexing {
            box = CodePendingUsageBox(character: character, place: placeStamp())
        } else {
            guard let (subject, name) = usageTarget(at: character) else { return }
            box = CodeUsageBox(subject: subject, name: name)
        }
        if separated, !menu.items.isEmpty { menu.addItem(.separator()) }
        let item = menu.addItem(withTitle: L("Show Usages"), action: #selector(showUsagesChosen(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = box
    }

    /// What stands at `character` of the C on screen, as the index knows
    /// it, and its name; nil where it has no usages to list.
    func usageTarget(at character: Int) -> (CodeUsages.Subject, String)? {
        let place: CodeUsages.Place
        var location = character
        if let node = state.node {
            place = .node(node)
        } else if let function = state.function {
            place = .function(model.functions[function].entry)
        } else {
            return nil
        }
        location -= cShift
        guard location >= 0, let subject = usageIndex().subject(at: location, in: place) else { return nil }
        // A type is the module's own: a base type's usages are everywhere.
        if case let .type(name) = subject, !model.artifact.types.contains(where: { $0.name == name }) { return nil }
        let name: String = switch subject {
        case let .function(address): model.function(at: address).map { model.functions[$0].name } ?? address.description
        case let .global(address): model.artifact.symbols.first { $0.address == address }?.name ?? address.description
        case let .type(name), let .constant(name), let .local(_, name): name
        case let .field(type, offset): Self.fieldName(at: character, type: type, offset: offset, in: cTextView.string)
        }
        return (subject, name)
    }

    /// A field's name as the C writes it, with its structure's.
    static func fieldName(at character: Int, type: String, offset: Int, in text: String) -> String {
        let ns = text as NSString
        var start = character, end = character
        func isName(_ at: Int) -> Bool {
            guard at >= 0, at < ns.length, let scalar = Unicode.Scalar(ns.character(at: at)) else { return false }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
        }
        while isName(start - 1) { start -= 1 }
        while isName(end) { end += 1 }
        return type + "." + ns.substring(with: NSRange(location: start, length: end - start))
    }

    @objc private func showUsagesChosen(_ sender: NSMenuItem) {
        if let box = sender.representedObject as? CodeUsageBox {
            showUsages(of: box.subject, name: box.name)
            return
        }
        guard let box = sender.representedObject as? CodePendingUsageBox else { return }
        whenIndexed { [weak self] in
            guard let self, self.placeStamp() == box.place,
                  let (subject, name) = self.usageTarget(at: box.character) else {
                NSSound.beep()
                return
            }
            self.showUsages(of: subject, name: name)
        }
    }

    /// The C's right-click menu, the pane's own and never the text view's:
    /// a function's on a function's name; on a global, a string or a GUID
    /// Show in Dump; Show Usages on what has them; and Copy. A click off the
    /// selection selects the name or the word under it first, so Copy always
    /// takes what is seen selected. Nil off a word, and then no menu opens.
    /// `clicked` is the place in another text that shows this C — the
    /// comparison — whose selection is then the one.
    // help: panel.code.c-menu
    func cMenu(at character: Int?, clicked: (text: NSTextView, character: Int)? = nil) -> NSMenu? {
        guard let character else { return nil }
        let text = clicked?.text ?? cTextView
        let place = clicked?.character ?? character
        let token = shownCTokens.filter { $0.start <= character && character < $0.start + $0.length }
            .min { $0.length < $1.length }
        // A comment is words: the one under the pointer is meant, not all.
        let prose: Set<CodeToken.Kind> = [.comment, .note, .personNote]
        var name: NSRange?
        if let token, token.link != nil || !prose.contains(token.kind) {
            let range = NSRange(location: place - (character - token.start), length: token.length)
            let words = (cTextView.string as NSString).substring(with: NSRange(location: token.start, length: token.length))
            let shown = text.string as NSString
            if range.location >= 0, NSMaxRange(range) <= shown.length, shown.substring(with: range) == words {
                name = range
            }
        }
        selectWord(at: place, in: text, name: name)
        if let token, case .function(let index)? = token.link {
            let range = NSRange(location: token.start, length: token.length)
            let menu = functionMenu(for: index, call: range == signatureName()?.range ? nil : range, name: range)
            if let menu { addCopy(to: menu, of: text, at: place) }
            return menu
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        if case .bytes? = token?.link, let link = token?.link {
            let show = menu.addItem(withTitle: L("Show in Dump"), action: #selector(showInDumpChosen(_:)),
                                    keyEquivalent: "")
            show.target = self
            show.representedObject = CodeLinkBox(link)
        }
        addShowUsages(to: menu, at: character, separated: true)
        addCopy(to: menu, of: text, at: place)
        return menu.items.isEmpty ? nil : menu
    }

    /// Selects what a right click at `character` is about — `name`, or the
    /// word there — unless the click is on the selection, which then stays.
    private func selectWord(at character: Int, in text: NSTextView, name: NSRange? = nil) {
        guard !NSLocationInRange(character, text.selectedRange()) else { return }
        let string = text.string as NSString
        func isWord(_ at: Int) -> Bool {
            guard at >= 0, at < string.length, let scalar = Unicode.Scalar(string.character(at: at)) else { return false }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
        }
        if let name {
            text.setSelectedRange(name)
        } else if isWord(character) {
            var start = character, end = character + 1
            while isWord(start - 1) { start -= 1 }
            while isWord(end) { end += 1 }
            text.setSelectedRange(NSRange(location: start, length: end - start))
        }
    }

    /// Copy, for a click on the selection: a selection elsewhere is not what
    /// the reader points at.
    private func addCopy(to menu: NSMenu, of text: NSTextView, at character: Int) {
        guard NSLocationInRange(character, text.selectedRange()) else { return }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "").target = text
    }

    // help: panel.code.c-menu
    /// The comparison's right-click menu, the pane's own as in the C: on a
    /// line of the revision on screen, the C's menu for the same place; on a
    /// line only the earlier revision has, Copy alone.
    func diffMenu(at character: Int?) -> NSMenu? {
        let text = diffView.textView
        guard let character else { return nil }
        if state.node == nil, let place = diffView.placeInC(at: character), place.currentSide {
            return cMenu(at: place.offset + cShift, clicked: (text, character))
        }
        selectWord(at: character, in: text)
        let menu = NSMenu()
        addCopy(to: menu, of: text, at: character)
        return menu.items.isEmpty ? nil : menu
    }

    @objc private func showInDumpChosen(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? CodeLinkBox else { return }
        follow(box.link)
    }

    @objc private func callWaysChosen(_ sender: NSMenuItem) {
        if state.showsOnlyOpenWay {
            setShowsOnlyOpenWay(false)
        } else if let row = (sender.representedObject as? NSNumber)?.intValue {
            showOnlyWay(atRow: row)
        }
    }

    @objc private func jumpToDefinitionChosen(_ sender: NSMenuItem) {
        guard let call = sender.representedObject as? CodeCallBox else { return }
        jumpToDefinition(of: call.function, from: call.range)
    }

    @objc private func copyNameChosen(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        Self.copyToPasteboard(name)
    }

    @objc private func openNoteChosen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onOpenNote?(id)
    }

    @objc private func annotateChosen(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? CodePlaceBox else { return }
        onAnnotate?(box.location, box.name)
    }
}

/// Show in Dump's link: the bytes of the name the menu was opened on.
private final class CodeLinkBox: NSObject {
    let link: CodeLink

    init(_ link: CodeLink) {
        self.link = link
    }
}

/// Jump to Definition's call: the function called, and where in the C.
private final class CodeCallBox: NSObject {
    let function: Int
    let range: NSRange

    init(function: Int, range: NSRange) {
        self.function = function
        self.range = range
    }
}

/// A menu item's place in the code.
private final class CodePlaceBox: NSObject {
    let location: CodeLocation
    let name: String

    init(location: CodeLocation, name: String) {
        self.location = location
        self.name = name
    }
}

/// Show Usages chosen while the index was being read: the place, asked
/// again once it is here.
private final class CodePendingUsageBox: NSObject {
    let character: Int
    /// The place it was chosen at (`placeStamp`).
    let place: String

    init(character: Int, place: String) {
        self.character = character
        self.place = place
    }
}

/// Show Usages' thing: what is looked for, and its name for the token.
private final class CodeUsageBox: NSObject {
    let subject: CodeUsages.Subject
    let name: String

    init(subject: CodeUsages.Subject, name: String) {
        self.subject = subject
        self.name = name
    }
}
