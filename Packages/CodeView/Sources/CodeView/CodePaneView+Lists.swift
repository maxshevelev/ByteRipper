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

// The navigator's lists and the listing as tables: their rows and cells.
extension CodePaneView: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === functionTable ? state.rowCount : state.lines.count
    }

    /// A heading — a group, a library kind, a kind of code, Other — is
    /// chosen as a row is, so the keys move over it and open and close it;
    /// the end of a cut call tree is not.
    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard tableView === functionTable, state.list == .functions,
              case .callsCut? = state.functionRow(at: row) else { return true }
        return false
    }

    /// The list selects every place of the function in the call tree, which only
    /// the pane does: the reader's click, key or drag still chooses one row, and
    /// a heading none. With this answered the table asks nothing about one row.
    public func tableView(_ tableView: NSTableView,
                          selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        guard tableView === functionTable else { return proposed }
        let rows = proposed.filteredIndexSet { self.tableView(tableView, shouldSelectRow: $0) }
        return rows.count == 1 ? rows : tableView.selectedRowIndexes
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if tableView === table {
            let reused = tableView.makeView(withIdentifier: CodeListingRowView.identifier, owner: nil)
            return reused as? CodeListingRowView ?? CodeListingRowView()
        }
        guard tableView === functionTable else { return nil }
        let reused = tableView.makeView(withIdentifier: CodeNavigatorRowView.identifier, owner: nil)
        let rowView = reused as? CodeNavigatorRowView ?? CodeNavigatorRowView()
        rowView.marksNode = state.list == .functions && state.functionOrder == .calls && state.searchText.isEmpty
        rowView.isOpenPlace = state.isOpenPlace(atRow: row)
        return rowView
    }

    public func tableView(_ tableView: NSTableView,
                          viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === functionTable {
            guard row >= 0, row < state.rowCount else { return nil }
            let functionRow = state.list == .functions ? state.functionRow(at: row) : nil
            if let group = functionRow?.group {
                return groupCell(in: tableView, group: group, row: row)
            }
            if let section = functionRow?.section {
                return sectionCell(in: tableView, section: section, row: row)
            }
            if let group = functionRow?.reviewGroup {
                return reviewGroupCell(in: tableView, group: group, row: row)
            }
            if functionRow == .other {
                return otherCell(in: tableView, row: row)
            }
            if let kind = functionRow?.nodeKind {
                return kindCell(in: tableView, kind: kind, row: row)
            }
            if let index = functionRow?.node {
                return nodeCell(in: tableView, node: index, address: tableColumn?.identifier.rawValue == FunctionColumn.address.rawValue)
            }
            if functionRow == .callsCut {
                let cell = cell(in: tableView, identifier: .init("code-calls-cut"), monospaced: false)
                cell.textField?.font = Self.navigatorFont()
                cell.textField?.textColor = .secondaryLabelColor
                cell.textField?.stringValue = L("Too many ways lead here: the list stops at this point")
                cell.showsDisclosure(false)
                cell.showsIcon(nil)
                cell.showsBadge(false)
                cell.onToggle = nil
                cell.indent = 0
                cell.toolTip = nil
                return cell
            }
            // The by-address table's first column: where the function is.
            if state.list == .functions, tableColumn?.identifier.rawValue == FunctionColumn.address.rawValue,
               let index = functionRow?.function {
                let cell = cell(in: tableView, identifier: .init("code-function-address"), monospaced: true)
                cell.showsDisclosure(false)
                cell.showsIcon(nil)
                cell.showsBadge(false)
                cell.onToggle = nil
                cell.textField?.font = Self.navigatorCodeFont()
                cell.textField?.stringValue = model.displayAddress(model.functions[index].entry)
                cell.textField?.textColor = .secondaryLabelColor
                cell.toolTip = nil
                return cell
            }
            if state.list == .postCodes, let id = tableColumn?.identifier.rawValue,
               let column = PostColumn(rawValue: id) {
                let entry = artifact.postCodes[state.listedPostCodes[row]]
                let cell = cell(in: tableView, identifier: .init("code-post"), monospaced: false)
                cell.textField?.font = postFont(entry, column)
                cell.textField?.stringValue = postCodeCell(entry, column)
                let unknown = entry.value == nil && entry.unresolved != nil
                cell.textField?.textColor = unknown || column == .via || column == .address
                    ? .secondaryLabelColor : .labelColor
                cell.toolTip = postCodeDetail(entry)
                return cell
            }
            if state.list == .strings, let id = tableColumn?.identifier.rawValue,
               let column = StringColumn(rawValue: id) {
                let entry = artifact.strings[state.listedStrings[row]]
                let cell = cell(in: tableView, identifier: .init("code-string"), monospaced: false)
                let text = stringCell(entry, column)
                cell.textField?.font = column == .address ? Self.navigatorCodeFont() : Self.navigatorFont()
                cell.textField?.stringValue = text
                cell.textField?.textColor = column == .address ? .secondaryLabelColor : .labelColor
                // The whole string, which the column may have cut.
                cell.toolTip = column == .text && !text.isEmpty ? text : nil
                return cell
            }
            let cell = cell(in: tableView, identifier: .init("code-navigator"), monospaced: false)
            // A cell from the queue was made at the size before a zoom.
            cell.textField?.font = Self.navigatorFont()
            cell.textField?.stringValue = navigatorText(at: row)
            // The triangle belongs to a function of the call tree; the badge
            // to a function a revision changed. Both are set per row, and a
            // reused cell must not keep either.
            cell.showsDisclosure(false)
            cell.showsIcon(nil)
            cell.onToggle = nil
            cell.showsBadge(false)
            // A name the module's own evidence gave reads as a name; Ghidra's
            // FUN_ placeholder reads quieter. The reason is one hover away.
            var color = NSColor.labelColor
            var reason: String?
            if state.list == .functions, let functionRow, let index = functionRow.function {
                let function = model.functions[index]
                if function.hasPlaceholderName { color = .secondaryLabelColor }
                reason = function.nameReason
                // In the grouped order the hover also says where the review
                // stands: its level, and what still keeps it from full.
                if state.functionOrder == .groups {
                    reason = [reason, Self.reviewDetail(function)]
                        .compactMap { $0 }.joined(separator: "\n")
                }
                // help: panel.code.registry
                // A function the library registry matched says so wherever
                // it is listed.
                if let registry = Self.registryDetail(function) {
                    reason = [reason, registry].compactMap { $0 }.joined(separator: "\n")
                }
                // A call tree's rows stand in as deep as they are; a deeper
                // level keeps the last one's inset rather than running the
                // name off the pane. A group's functions start under its
                // name, past its chevron and a step beyond its mark, as a
                // source list nests its items; a library kind's, a step
                // further under the kind.
                // By groups the headings stay through a search, so the rows
                // under them stay in as well.
                if state.functionOrder == .groups {
                    cell.indent = CodeNavigatorCell.disclosureRoom
                        + Self.groupMemberIndent * CGFloat(functionRow.level)
                } else {
                    cell.indent = CGFloat(min(functionRow.level, Self.navigatorLevels)) * Self.navigatorIndent
                }
                // The mark says how far the review has got, in every order: a
                // root of the tree and a call under it alike.
                cell.showsIcon(Self.functionMark(state.group(of: index),
                                                 library: state.librarySection(of: index)))
                if unopenedChanges[index] != nil {
                    cell.textField?.font = Self.navigatorBoldFont()
                    cell.badge.text = L("New")
                    cell.showsBadge(true)
                }
                // A search is one alphabetical list of what it found: the
                // calls it would open say nothing about a find.
                if state.functionOrder == .calls, state.searchText.isEmpty,
                   let path = state.callPath(atRow: row) {
                    // The place being read and the way down to it read bold; the
                    // function's other places have only their mark.
                    if state.isOnChosenWay(atRow: row) { cell.textField?.font = Self.navigatorBoldFont() }
                    let expandable = state.hasCalls(path: path)
                    let expanded = state.isExpanded(path: path)
                    cell.showsDisclosure(true)
                    cell.showsCalls(expandable: expandable, expanded: expanded)
                    ControlHelp.describe(cell.disclosure,
                                         expanded ? L("Hide calls") : L("Show calls"))
                    cell.onToggle = { [weak self] in self?.toggleCalls(at: path) }
                    if state.isRecursiveCall(path: path) {
                        cell.textField?.stringValue += "  ↺"
                        reason = [reason, L("Recursive call: this function is already on the way here")]
                            .compactMap { $0 }.joined(separator: "\n")
                    }
                }
            }
            if state.list == .postCodes {
                let entry = artifact.postCodes[state.listedPostCodes[row]]
                if entry.value == nil, entry.unresolved != nil { color = .secondaryLabelColor }
                reason = postCodeDetail(entry)
            }
            cell.textField?.textColor = color
            // help: panel.code.stubs
            // A stub nothing reaches says so after its name, in grey.
            if state.list == .functions, let index = functionRow?.function,
               case let function = model.functions[index], function.reviewLevel == .stub, function.unused == true, let field = cell.textField {
                let text = NSMutableAttributedString(string: field.stringValue,
                                                     attributes: [.font: Self.navigatorFont(), .foregroundColor: color])
                text.append(NSAttributedString(string: "  " + L("unused"),
                                               attributes: [.font: Self.navigatorFont(),
                                                            .foregroundColor: NSColor.tertiaryLabelColor]))
                field.attributedStringValue = text
            }
            cell.toolTip = reason
            if state.list == .functions, let index = functionRow?.function {
                cell.textField?.textColor = color
                mark(cell, with: notesByFunction[index] ?? [])
            }
            return cell
        }
        let lines = state.lines
        guard row >= 0, row < lines.count else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("code-line")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? CodeLineCell
            ?? CodeLineCell(identifier: identifier)
        let global = lines[lines.startIndex + row].global
        var shown = model.listingRow(ofLine: global)
        // An annotated instruction carries its note at the end of the row.
        for note in notesByLine[global] ?? [] {
            let mark = "    ◆ \(note.heading)"
            shown.tokens.append(CodeToken(start: shown.text.utf16.count + 4,
                                          length: mark.utf16.count - 4, kind: note.kind))
            shown.text += mark
        }
        cell.line.show(shown.text, tokens: shown.tokens, font: Self.codeFont(),
                       highlighted: highlightedRanges(in: shown.tokens, of: shown.text),
                       explainable: explainableInListing((shown.text, shown.tokens), line: global))
        cell.line.onClick = { [weak self] link, event in
            self?.clickListing(on: link, event: event, line: global) ?? false
        }
        cell.line.onExplain = { [weak self, weak view = cell.line] token, text, rect in
            guard let self, let view else { return }
            self.explainListing(line: global, token: token, text: text, rect: rect, in: view)
        }
        return cell
    }

    /// The annotations' mark after a row's name, and their titles in its
    /// tooltip; nothing for a row with none.
    func mark(_ cell: CodeNavigatorCell, with notes: [CodeNote]) {
        guard !notes.isEmpty, let field = cell.textField else { return }
        let font = field.font ?? Self.navigatorFont()
        let marked = NSMutableAttributedString(string: field.stringValue, attributes: [
            .foregroundColor: field.textColor ?? .labelColor, .font: font
        ])
        marked.append(NSAttributedString(string: "  ◆", attributes: [
            .foregroundColor: CodeColors.color(for: notes[0].kind), .font: font
        ]))
        field.attributedStringValue = marked
        cell.toolTip = ([cell.toolTip].compactMap { $0 } + notes.map(\.heading)).joined(separator: "\n")
    }

    // help: panel.code.lists
    /// A click on the function already chosen marks its zone in the dump
    /// again: the reader may have selected other bytes since.
    @objc func functionRowClicked() {
        defer { functionSelectionMoved = false }
        guard !functionSelectionMoved, state.list == .functions,
              NSApp.currentEvent?.modifierFlags.intersection([.command, .shift]).isEmpty ?? true,
              functionTable.clickedRow >= 0
        else { return }
        clickedChosenFunction(row: functionTable.clickedRow)
    }

    /// The row clicked again: when it is the function on screen, its zone.
    func clickedChosenFunction(row: Int) {
        guard let index = state.function(atRow: row), index == state.function else { return }
        focusSelectedFunction()
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncingSelection, let table = notification.object as? NSTableView else { return }
        if table === functionTable {
            let row = functionTable.selectedRow
            guard row >= 0 else { return }
            // A heading is chosen and nothing else changes: the code on
            // screen stays.
            if state.list == .functions, let item = state.functionRow(at: row), item.isHeading {
                chosenHeading = (item, state.function, state.node)
                return
            }
            chosenHeading = nil
            opensOnDescription = false
            leaveDescription()
            functionSelectionMoved = true
            selectNavigatorRow(row)
        } else if table === self.table {
            let lines = state.lines
            let row = table.selectedRow
            guard row >= 0, row < lines.count else { return }
            select(line: lines[lines.startIndex + row].global)
            notifyInstruction()
        }
    }

    func navigatorText(at row: Int) -> String {
        switch state.list {
        case .functions:
            guard let index = state.function(atRow: row) else { return "" }
            let function = model.functions[index]
            return function.name.isEmpty ? model.displayAddress(function.entry) : function.name
        case .strings:
            let entry = artifact.strings[state.listedStrings[row]]
            return entry.value.isEmpty
                ? stringCell(entry, .address)
                : "\(stringCell(entry, .address))  \(stringCell(entry, .text))"
        case .postCodes:
            return postCodeText(artifact.postCodes[state.listedPostCodes[row]])
        case .statusCodes:
            let entry = artifact.statusCodeCalls[state.listedStatusCodes[row]]
            return "\(model.displayAddress(entry.address))  \(entry.text)"
        }
    }

    /// What a string's row says in one column. The text is one line: a line
    /// break, a tab or another control character in it is written as C
    /// writes it — the strings are mostly C's own format strings — so a row
    /// never runs onto the next.
    func stringCell(_ entry: CodeArtifact.StringEntry, _ column: StringColumn) -> String {
        switch column {
        case .address: return model.displayAddress(entry.address)
        case .text: return Self.oneLine(entry.value)
        }
    }

    static func oneLine(_ text: String) -> String {
        var line = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\n": line += "\\n"
            case "\r": line += "\\r"
            case "\t": line += "\\t"
            case "\0"..<" ", "\u{7F}"..."\u{9F}":
                line += String(format: "\\x%02X", scalar.value)
            case "\u{2028}", "\u{2029}":
                line += String(format: "\\u%04X", scalar.value)
            default: line.unicodeScalars.append(scalar)
            }
        }
        return line
    }

    // help: panel.code.post-codes
    /// A POST code's row: the value, at the width it is written, and the
    /// function that sends it. One the analysis could not tell says what it
    /// lacks. An artifact before v5 lists its OUT instructions as they read.
    private func postCodeText(_ entry: CodeArtifact.PostCode) -> String {
        guard entry.value != nil || entry.unresolved != nil else {
            return "\(model.displayAddress(entry.address))  \(entry.text)"
        }
        let place = postCodeCell(entry, .function)
        return postCodeCell(entry, .code) + "  " + (place.isEmpty ? model.displayAddress(entry.address) : place)
    }

    /// What a POST code's row says on hover: where it is sent, through what,
    /// and why a value is missing.
    private func postCodeDetail(_ entry: CodeArtifact.PostCode) -> String? {
        guard entry.value != nil || entry.unresolved != nil else { return nil }
        var lines = [String(format: L("Sent at %1$@"), model.displayAddress(entry.address))]
        if !entry.via.isEmpty {
            lines.append(String(format: L("Through %1$@"),
                                entry.via.map { $0.name ?? model.displayAddress($0.function) }.joined(separator: " → ")))
        }
        if let width = entry.width {
            lines.append(String(format: L("%1$@-byte write to port %2$@"), "\(width)",
                                entry.portNumber.map { String(format: "0x%llX", $0) } ?? "?"))
        }
        switch entry.unresolved {
        case .portParameter: lines.append(L("The port comes from a caller this module does not show: a service other modules call."))
        case .portComputed: lines.append(L("The port is worked out at run time."))
        case .valueParameter: lines.append(L("The value comes from a caller this module does not show."))
        case .valueComputed: lines.append(L("The value is worked out at run time: from a table, a loop or a read."))
        case nil: break
        }
        return lines.joined(separator: "\n")
    }

    /// A row's cell, reused from the table's queue when it has one: a listing
    /// of a large function scrolls through thousands of rows.
    private func cell(in tableView: NSTableView, identifier: NSUserInterfaceItemIdentifier,
                      monospaced: Bool) -> CodeNavigatorCell {
        if let reused = tableView.makeView(withIdentifier: identifier, owner: nil)
            as? CodeNavigatorCell {
            // A cell from the queue was inset by the row that used it before,
            // and keeps the triangle and the badge of whatever list it was
            // drawn in: both belong to a function row alone.
            reused.indent = 0
            reused.showsDisclosure(false)
            reused.showsIcon(nil)
            reused.showsBadge(false)
            reused.onToggle = nil
            return reused
        }
        let cell = CodeNavigatorCell(identifier: identifier)
        cell.textField?.font = monospaced ? Self.navigatorCodeFont() : Self.navigatorFont()
        return cell
    }

    /// A node of the grouped order: the group's name and how many functions it
    /// holds, in the panel's grey and one weight up from the rows under it,
    /// with the triangle that opens and closes those rows.
    private func groupCell(in tableView: NSTableView, group: FunctionGroup, row: Int) -> NSView {
        let cell = cell(in: tableView, identifier: .init("code-group"), monospaced: false)
        cell.textField?.font = .systemFont(ofSize: Self.navigatorSize, weight: .semibold)
        cell.textField?.textColor = .secondaryLabelColor
        cell.textField?.stringValue = Self.title(of: group)
            + " (\(state.groupCount(at: row) ?? 0))"
        cell.showsIcon("group.\(group)")
        cell.showsBadge(false)
        cell.indent = 0
        cell.showsDisclosure(true)
        let expanded = state.isGroupExpanded(group)
        cell.showsCalls(expandable: true, expanded: expanded)
        ControlHelp.describe(cell.disclosure,
                             expanded ? L("Hide functions") : L("Show functions"))
        cell.toolTip = nil
        cell.onToggle = { [weak self] in self?.toggleGroup(group) }
        return cell
    }

    // help: panel.code.function-view
    /// A group the review made: its name and how many things it holds, its
    /// mark, an (i) after the name for what the subsystem does, and the
    /// chevron that opens and closes its members.
    private func reviewGroupCell(in tableView: NSTableView, group: Int, row: Int) -> NSView {
        let listed = state.nodes.groups[group]
        let id = NSUserInterfaceItemIdentifier("code-review-group")
        let cell: ReviewGroupCell
        if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? ReviewGroupCell {
            cell = reused
            cell.onToggle = nil
        } else {
            cell = ReviewGroupCell(identifier: id)
        }
        cell.textField?.font = .systemFont(ofSize: Self.navigatorSize, weight: .semibold)
        cell.textField?.textColor = .secondaryLabelColor
        cell.textField?.stringValue = listed.name + " (\(state.groupCount(at: row) ?? 0))"
        cell.showsIcon("reviewGroup")
        cell.showsBadge(false)
        cell.indent = 0
        cell.showsDisclosure(true)
        let expanded = state.isReviewGroupExpanded(group)
        cell.showsCalls(expandable: true, expanded: expanded)
        ControlHelp.describe(cell.disclosure, expanded ? L("Hide items") : L("Show items"))
        let described = listed.description.flatMap { $0.isEmpty ? nil : $0 } != nil
        cell.showsAccessory(described ? cell.info : nil)
        cell.info.isHidden = !described
        cell.info.tag = group
        cell.info.target = self
        cell.info.action = #selector(reviewGroupInfoClicked(_:))
        // The description is the (i)'s; a group with none says so on hover.
        cell.toolTip = described ? nil : L("The review has not described this group.")
        cell.onToggle = { [weak self] in self?.toggleReviewGroup(group) }
        return cell
    }

    /// The (i) of a review group: its name and the review's description of
    /// it, in a popover from the (i).
    @objc func reviewGroupInfoClicked(_ sender: NSButton) {
        guard state.nodes.groups.indices.contains(sender.tag),
              let text = state.nodes.groups[sender.tag].description, !text.isEmpty, sender.window != nil else { return }
        let stack = ToolPanelPopover.stack()
        stack.addArrangedSubview(ToolPanelPopover.title(state.nodes.groups[sender.tag].name))
        stack.addArrangedSubview(ToolPanelPopover.prose(text))
        let controller = NSViewController()
        controller.view = ToolPanelPopover.content(stack)
        ToolPanelPopover.show(groupInfoPopover, with: controller, relativeTo: sender.bounds, of: sender, edge: .maxX)
    }

    /// By groups, the heading of what no group holds.
    private func otherCell(in tableView: NSTableView, row: Int) -> NSView {
        let cell = cell(in: tableView, identifier: .init("code-other"), monospaced: false)
        cell.textField?.font = .systemFont(ofSize: Self.navigatorSize, weight: .semibold)
        cell.textField?.textColor = .secondaryLabelColor
        cell.textField?.stringValue = L("Other") + " (\(state.groupCount(at: row) ?? 0))"
        cell.showsIcon("other")
        cell.showsBadge(false)
        cell.indent = 0
        cell.showsDisclosure(true)
        let expanded = state.isOtherExpanded
        cell.showsCalls(expandable: true, expanded: expanded)
        ControlHelp.describe(cell.disclosure, expanded ? L("Hide items") : L("Show items"))
        cell.toolTip = L("What no group of the review holds.")
        cell.onToggle = { [weak self] in self?.toggleOther() }
        return cell
    }

    /// A library kind's node under Library functions: its name and how many
    /// functions it holds, set in under the group with the kind's badge, and
    /// the chevron that opens and closes them.
    private func sectionCell(in tableView: NSTableView, section: LibrarySection, row: Int) -> NSView {
        let cell = cell(in: tableView, identifier: .init("code-section"), monospaced: false)
        cell.textField?.font = .systemFont(ofSize: Self.navigatorSize, weight: .semibold)
        cell.textField?.textColor = .secondaryLabelColor
        let count = state.groupCount(at: row) ?? 0
        cell.textField?.stringValue = Self.title(of: section) + " (\(count))"
        cell.showsIcon("library.\(section).entry")
        cell.showsBadge(false)
        cell.indent = Self.groupMemberIndent
        cell.showsDisclosure(true)
        let expanded = state.isSectionExpanded(section)
        cell.showsCalls(expandable: true, expanded: expanded)
        ControlHelp.describe(cell.disclosure,
                             expanded ? L("Hide functions") : L("Show functions"))
        cell.toolTip = nil
        cell.onToggle = { [weak self] in self?.toggleSection(section) }
        return cell
    }

    // help: panel.code.nodes
    /// A kind's heading of the module's other code — types, peripherals,
    /// variables, constants: its name and count, its sign, and the chevron.
    private func kindCell(in tableView: NSTableView, kind: CodeNodes.Kind, row: Int) -> NSView {
        let cell = cell(in: tableView, identifier: .init("code-kind"), monospaced: false)
        cell.textField?.font = .systemFont(ofSize: Self.navigatorSize, weight: .semibold)
        cell.textField?.textColor = .secondaryLabelColor
        cell.textField?.stringValue = Self.title(of: kind) + " (\(state.groupCount(at: row) ?? 0))"
        cell.showsIcon("kind.\(kind)")
        cell.showsBadge(false)
        cell.indent = 0
        cell.showsDisclosure(true)
        let expanded = state.isKindExpanded(kind)
        cell.showsCalls(expandable: true, expanded: expanded)
        ControlHelp.describe(cell.disclosure, expanded ? L("Hide items") : L("Show items"))
        cell.toolTip = nil
        cell.onToggle = { [weak self] in self?.toggleKind(kind) }
        return cell
    }

    /// A node: its name, its mark by kind and level, what keeps it from
    /// full in the hover, and New while a revision's change is unread.
    private func nodeCell(in tableView: NSTableView, node index: Int, address: Bool) -> NSView {
        let node = state.nodes.nodes[index]
        if address {
            let cell = cell(in: tableView, identifier: .init("code-function-address"), monospaced: true)
            cell.showsDisclosure(false)
            cell.showsIcon(nil)
            cell.showsBadge(false)
            cell.onToggle = nil
            cell.textField?.font = Self.navigatorCodeFont()
            cell.textField?.stringValue = node.address.map(model.displayAddress) ?? ""
            cell.textField?.textColor = .secondaryLabelColor
            cell.toolTip = nil
            return cell
        }
        let cell = cell(in: tableView, identifier: .init("code-navigator"), monospaced: false)
        cell.textField?.font = Self.navigatorFont()
        cell.textField?.stringValue = Self.shownName(of: node)
        cell.textField?.textColor = node.level == .decompiled ? .secondaryLabelColor : .labelColor
        cell.showsDisclosure(false)
        cell.onToggle = nil
        cell.showsBadge(false)
        // A library's type wears its kind's plain sign: its library's badge
        // is on the heading it stands under, a step in as the functions are.
        // One no agent named the library of stands in Shared Libraries itself,
        // in line with the libraries' headings (§16.1 L4).
        if node.library != nil || node.unnamedLibrary == true {
            cell.showsIcon("node.\(node.kind).\(CodeNodes.Level.full)")
            cell.indent = CodeNavigatorCell.disclosureRoom
                + Self.groupMemberIndent * (node.library != nil ? 2 : 1)
            cell.toolTip = Self.nodeDetail(node)
            mark(cell, with: notesByRecord[node.key] ?? [])
            return cell
        }
        cell.showsIcon("node.\(node.kind).\(node.level)")
        // By groups a node stands where the functions beside it do: under its
        // group, under Other, or a peripheral under its kind's heading, past
        // the heading's chevron as each of them is; in a module listed as one
        // group, in line with its functions.
        if state.listsOneGroup, node.kind != .peripheral {
            cell.indent = CodeNavigatorCell.disclosureRoom
        } else if state.functionOrder == .groups {
            cell.indent = CodeNavigatorCell.disclosureRoom + Self.groupMemberIndent
        } else {
            cell.indent = Self.navigatorIndent
        }
        if unopenedNodes.contains(Self.nodeKey(node)) {
            cell.textField?.font = Self.navigatorBoldFont()
            cell.badge.text = L("New")
            cell.showsBadge(true)
        }
        cell.toolTip = Self.nodeDetail(node)
        mark(cell, with: notesByRecord[node.key] ?? [])
        return cell
    }

    /// Whether a heading's rows are shown; nil for a row that is not one.
    func isHeadingExpanded(_ item: FunctionRow) -> Bool? {
        switch item {
        case let .group(group): state.isGroupExpanded(group)
        case let .section(section): state.isSectionExpanded(section)
        case let .reviewGroup(group): state.isReviewGroupExpanded(group)
        case .other: state.isOtherExpanded
        case let .nodeKind(kind): state.isKindExpanded(kind)
        default: nil
        }
    }

    /// Opens or closes a heading's rows, as its chevron does.
    func toggleHeading(_ item: FunctionRow) {
        switch item {
        case let .group(group): toggleGroup(group)
        case let .section(section): toggleSection(section)
        case let .reviewGroup(group): toggleReviewGroup(group)
        case .other: toggleOther()
        case let .nodeKind(kind): toggleKind(kind)
        default: break
        }
    }

    /// ← and → on the list: on a heading they close and open it; ← on a row
    /// under a heading chooses the heading. Returns whether the key was taken.
    func navigatorSideArrow(right: Bool) -> Bool {
        guard state.list == .functions else { return false }
        let row = functionTable.selectedRow
        guard row >= 0, let item = state.functionRow(at: row) else { return false }
        // ← on a closed heading goes on up, as on any row under one.
        if let open = isHeadingExpanded(item), right || open {
            guard open != right else { return true }
            toggleHeading(item)
            // The row kept its cell: its chevron turns as a click turns it.
            if let at = (0..<state.rowCount).first(where: { state.functionRow(at: $0) == item }),
               let cell = functionTable.view(atColumn: 0, row: at, makeIfNecessary: false) as? CodeNavigatorCell {
                cell.disclosure.setOpen(right, animated: true)
            }
            return true
        }
        guard !right, item.level > 0,
              let above = (0..<row).reversed().first(where: { (state.functionRow(at: $0)?.level ?? 0) < item.level }),
              let heading = state.functionRow(at: above), heading.isHeading else { return false }
        functionTable.selectRowIndexes(IndexSet(integer: above), byExtendingSelection: false)
        functionTable.scrollRowToVisible(above)
        return true
    }

    /// Opens or closes a kind's nodes.
    private func toggleKind(_ kind: CodeNodes.Kind) {
        foldRows { $0.toggleKindExpanded(kind) }
        if let row = (0..<state.rowCount).first(where: { state.functionRow(at: $0)?.nodeKind == kind }) {
            describeDisclosure(at: row, state.isKindExpanded(kind) ? L("Hide items") : L("Show items"))
        }
    }

    /// A kind's heading.
    static func title(of kind: CodeNodes.Kind) -> String {
        switch kind {
        case .type: L("Types")
        case .peripheral: L("Peripherals")
        case .variable: L("Variables")
        case .constant: L("Constants")
        }
    }

    /// A node's level and what keeps it from full, for its hover.
    static func nodeDetail(_ node: CodeNodes.Node) -> String {
        let level: String = switch node.level {
        case .full: L("fully reviewed")
        case .partial: L("partly reviewed")
        case .decompiled: L("decompiler only")
        case .library: node.library.map { L("library type: %1$@", title(of: CodeReaderState.LibrarySection($0))) }
            ?? L("library type")
        }
        let gaps = node.gaps.map { gap -> String in
            switch gap {
            case .fieldNames: L("fields without a name or a comment")
            case .memberComments: L("members without a comment")
            case .name: L("the name is a placeholder")
            case .type: L("the type is undefined")
            case .registerNames: L("unnamed registers")
            case .registerTypes: L("a register's bits are not all named")
            }
        }
        var review = gaps.isEmpty ? L("Review: %1$@", level)
            : L("Review: %1$@ — %2$@", level, gaps.joined(separator: ", "))
        // A shared type no agent has named the library of is listed with the
        // module's own until one does (TOOL_CONTRACTS §16.1 L4).
        if node.unnamedLibrary == true { review += "\n" + L("A shared type: its library is not named yet") }
        if let real = node.libraryType { review += "\n" + L("It is the library's %1$@: retype what uses it", real) }
        guard let grouping = groupingDetail(node) else { return review }
        return grouping + "\n" + review
    }

    /// What a group of variables is: the review's words for it, or how the
    /// group came together when no review described it.
    static func groupingDetail(_ node: CodeNodes.Node) -> String? {
        switch node.grouping {
        case .review?:
            guard node.c.hasPrefix("/* "), let end = node.c.range(of: " */") else { return nil }
            return String(node.c[node.c.index(node.c.startIndex, offsetBy: 3)..<end.lowerBound])
        case .rest?: return L("Variables in no group.")
        case nil: return nil
        }
    }

    /// A node's name as the navigator shows it: the group of the variables
    /// no group took is named in the reader's language, with the number
    /// that keeps it apart from a review's group of the same name.
    static func shownName(of node: CodeNodes.Node) -> String {
        // A review group's variables are shown under the group, which names
        // them already: the node is its group's variables. The node keeps
        // the group's name, which is what it is known by across revisions.
        if node.grouping == .review, node.kind == .variable { return L("Variables") }
        guard node.grouping == .rest else { return node.name }
        for (base, words) in [("Other variables", L("Other variables")), ("Variables", L("Variables"))] {
            if node.name == base { return words }
            if node.name.hasPrefix(base + " "), Int(node.name.dropFirst(base.count + 1)) != nil {
                return words + node.name.dropFirst(base.count)
            }
        }
        return node.name
    }

    /// What a node is known by across revisions: its kind and name.
    static func nodeKey(_ node: CodeNodes.Node) -> String {
        node.key
    }

    /// Opens or closes a library kind's functions.
    private func toggleSection(_ section: LibrarySection) {
        foldRows { $0.toggleSectionExpanded(section) }
        if let row = (0..<state.rowCount).first(where: { state.functionRow(at: $0)?.section == section }) {
            describeDisclosure(at: row, state.isSectionExpanded(section) ? L("Hide functions") : L("Show functions"))
        }
    }

    /// Opens or closes a review group's members.
    private func toggleReviewGroup(_ group: Int) {
        foldRows { $0.toggleReviewGroupExpanded(group) }
        if let row = (0..<state.rowCount).first(where: { state.functionRow(at: $0)?.reviewGroup == group }) {
            describeDisclosure(at: row, state.isReviewGroupExpanded(group) ? L("Hide items") : L("Show items"))
        }
    }

    /// Opens or closes what no group holds.
    private func toggleOther() {
        foldRows { $0.toggleOtherExpanded() }
        if let row = (0..<state.rowCount).first(where: { state.functionRow(at: $0) == .other }) {
            describeDisclosure(at: row, state.isOtherExpanded ? L("Hide items") : L("Show items"))
        }
    }

    /// Opens or closes the library functions' or the stubs' heading.
    private func toggleGroup(_ group: FunctionGroup) {
        foldRows { $0.toggleGroupExpanded(group) }
        if let row = (0..<state.rowCount).first(where: { state.functionRow(at: $0)?.group == group }) {
            describeDisclosure(at: row, state.isGroupExpanded(group) ? L("Hide functions") : L("Show functions"))
        }
    }

}

/// A review group's heading in the grouped order: the navigator's heading,
/// with an (i) after the name for the group's description.
final class ReviewGroupCell: CodeNavigatorCell {
    let info = ToolPanelInfoButton()

    override init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(identifier: identifier)
        textField?.font = CodePaneView.navigatorFont()
        ControlHelp.describe(info, L("What this group does"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { info.backgroundStyle = backgroundStyle }
    }
}
