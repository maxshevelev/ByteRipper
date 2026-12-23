import AnalysisProfiles
import AppKit
import CodeAnalysis
import ECRuntimeData
import ToolModuleKit
import XCTest
@testable import CodeView

/// A record section: a narrow list of key and label, branches where the
/// record groups its rows, the selected row's details under it, the legend
/// over it and the filter at its foot.
@MainActor
final class CodeRecordSectionViewTests: XCTestCase {
    private func records(_ object: [String: Any]) throws -> ModuleRecords {
        ModuleRecords.of(reviewDocument: try JSONSerialization.data(withJSONObject: ["records": object]))
    }


    /// The section in a window at the navigator's narrowest, laid out.
    private func panel(_ object: [String: Any], show id: String, width: CGFloat = 180) throws -> CodeRecordSectionView {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 560), styleMask: [.titled],
                              backing: .buffered, defer: false)
        let panel = CodeRecordSectionView(frame: NSRect(x: 0, y: 0, width: width, height: 560))
        window.contentView = panel
        panel.setRecords(try records(object), statuses: nil, profile: .ecIteNds32)
        panel.show(id: id, fallbackTitle: id, font: .systemFont(ofSize: 11))
        window.orderFront(nil)
        panel.layoutSubtreeIfNeeded()
        addTeardownBlock { window.orderOut(nil) }
        return panel
    }

    /// The links of the details' rows, each with what following it does —
    /// as the shared list's click hands its run's value to `onLink`.
    private func links(_ panel: CodeRecordSectionView) -> [(title: String, follow: () -> Void)] {
        guard let list = panel.details.content.subviewsDeep.compactMap({ $0 as? ToolFieldList }).first else { return [] }
        return list.rows.flatMap { row -> [(title: String, follow: () -> Void)] in
            let value = row.attributedValue
            var found: [(title: String, follow: () -> Void)] = []
            value.enumerateAttribute(.toolFieldLink, in: NSRange(location: 0, length: value.length)) { target, range, _ in
                guard let target else { return }
                found.append(((value.string as NSString).substring(with: range), { list.onLink?(target) }))
            }
            return found
        }
    }

    private func lines(_ panel: CodeRecordSectionView) -> [String] {
        (0..<panel.table.numberOfRows).map { panel.listText(row: $0) }
    }

    private func row(_ panel: CodeRecordSectionView, _ text: String) throws -> Int {
        try XCTUnwrap((0..<panel.table.numberOfRows).first { panel.listText(row: $0) == text }, text)
    }

    private func select(_ panel: CodeRecordSectionView, _ text: String) throws {
        panel.table.selectRowIndexes(IndexSet(integer: try row(panel, text)), byExtendingSelection: false)
    }

    // The store's form: hex numbers as text, as the owner's recordValue writes them.
    private let ram: [String: Any] = [
        "status": "partial", "note": "the battery block is not read yet",
        "rows": [
            ["offset": "0x2A", "width": "2", "name": "FAN", "writer": "host", "meaning": "Fan speed. Little-endian.",
             "accessed_by": ["0x1400"], "confidence": "inference", "note": "named by its use"],
            ["offset": "0x10", "width": "1", "name": "STATE", "label": "Power state", "writer": "EC",
             "meaning": "power state", "accessed_by": ["0x1200", "0x1300"], "confidence": "established"],
            ["offset": "0x09", "width": "1", "name": "A", "writer": "EC", "meaning": "a", "confidence": "established"]
        ]
    ]

    private let commands: [String: Any] = [
        "status": "partial",
        "note": "Commands on the three port pairs.",
        "rows": [
            ["ports": "68/6C", "mode": "flash", "cmd": "0x10", "handler": "0x1700", "effect": "enter flash",
             "confidence": "established"],
            ["ports": "62/66", "mode": "normal", "cmd": "0x81", "handler": "0x1600", "effect": "write EC RAM",
             "ec_ram": ["0x2A"], "confidence": "established"],
            ["ports": "62/66", "mode": "normal", "cmd": "0x80", "handler": "0x1500", "effect": "read EC RAM",
             "data_in": "1 byte: offset", "ec_ram": ["0x2A"], "confidence": "inference", "note": "from the ACPI spec"],
            ["ports": "68/6C", "mode": "normal", "cmd": "0x10", "handler": "0x1800", "effect": "set mode",
             "confidence": "established"],
            ["ports": "68/6C", "mode": "normal", "cmd": "0x59", "sub": "0x02", "handler": "0x1900", "label": "Fan full speed",
             "effect": "fan to full speed", "confidence": "established"],
            ["ports": "68/6C", "mode": "normal", "cmd": "0x59", "handler": "0x1910", "effect": "fan control",
             "confidence": "established"]
        ]
    ]

    private let flash: [String: Any] = [
        "status": "complete", "rows": [
            ["address": "0x2A600", "size": "0x100", "format": "bytes", "writers": ["0x5000"], "label": "Shipping flag",
             "meaning": "Battery shipping-mode flag.", "confidence": "established",
             "host_commands": [["ports": "68/6C", "cmd": "0x10", "mode": "normal"]]]
        ]
    ]

    // MARK: - The list

    func testEachRecordWritesItsKeyAndLabel() throws {
        let ramPanel = try panel(["ec_ram": ram], show: "ec_ram")
        XCTAssertEqual(lines(ramPanel), ["0x09  a", "0x10  Power state", "0x2A–0x2B  Fan speed"],
                       "numbers as text sort as numbers; a wider field is its range; no label: the first sentence")
        XCTAssertEqual(ramPanel.table.tableColumns.count, 1)

        let host = try panel(["host_commands": commands], show: "host_commands")
        XCTAssertEqual(lines(host), ["", "", "0x80  read EC RAM", "0x81  write EC RAM", "",
                                     "0x10  set mode", "0x10  enter flash", "0x59  fan control", "0x59/0x02  Fan full speed"],
                       "by command, then subcommand, flash after normal; never a command merged across ports")
        let flashRow = try XCTUnwrap(host.cell(row: try row(host, "0x10  enter flash")))
        XCTAssertTrue(flashRow.textField?.stringValue.contains(CodeRecordSection.valueTitle("flash")) ?? false)

        let irq = try panel(["irq_map": ["status": "complete", "rows": [
            ["irq": 24, "handler": "0x1200", "source": "kbc", "source_status": "firmware", "enabled_by_firmware": false,
             "purpose": "keyboard input", "confidence": "established"],
            ["irq": "4", "handler": "0x1300", "source": "timer", "source_status": "firmware", "enabled_by_firmware": true,
             "purpose": "tick", "confidence": "established"]]]], show: "irq_map")
        XCTAssertEqual(irq.shownGroups.map(\.title), ["Enabled", "Not enabled"].map(CodeRecordSection.valueTitle))
        XCTAssertEqual(lines(irq), ["", "IRQ 4  tick", "", "IRQ 24  keyboard input"])
        let off = try XCTUnwrap(irq.cell(row: 3)?.textField)
        XCTAssertEqual(off.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
                       .secondaryLabelColor, "an interrupt the firmware leaves off reads in grey")

        let smbus = try panel(["smbus_peers": ["status": "complete", "rows": [
            ["channel": "A", "address": "0x0B", "device": "battery", "pec": true, "commands": [], "confidence": "established"],
            ["channel": "B", "address": "mailbox", "device": "host", "commands": [], "confidence": "established",
             "note": "through the mailbox"]]]], show: "smbus_peers")
        XCTAssertEqual(smbus.shownGroups.map(\.title), ["Channel A", "Channel B"].map {
            $0.replacingOccurrences(of: "Channel", with: CodeRecordSection.columnTitle("Channel"))
        })
        XCTAssertEqual(lines(smbus), ["", "0x0B  battery", "", "mailbox  host"])
        XCTAssertTrue(smbus.cell(row: 1)?.textField?.stringValue.contains("PEC") ?? false)

        let gpio = try panel(["gpio": ["status": "complete", "rows": [
            ["pin": "GPJ5", "direction": "in", "function": "Lid switch.", "group": "input", "confidence": "established"],
            ["pin": "GPA3", "direction": "out", "function": "Power LED.", "confidence": "established"]]]], show: "gpio")
        XCTAssertEqual(gpio.shownGroups.map(\.value), ["input", "other"], "a pin with no group stands under Other")
        XCTAssertEqual(lines(gpio), ["", "GPJ5  Lid switch", "", "GPA3  Power LED"])
        XCTAssertEqual(gpio.cell(row: 1)?.textField?.stringValue, "GPJ5 IN\tLid switch", "the direction as a word")
        XCTAssertEqual(gpio.cell(row: 3)?.textField?.stringValue, "GPA3 OUT\tPower LED")
        XCTAssertNil((gpio.cell(row: 1) as? RecordRowCell)?.shownMark, "no arrow")

        // With the board's net: the net, then the label; the function is the pointer's.
        let named = try panel(["gpio": ["status": "complete", "rows": [
            ["pin": "GPA4", "net": "EC_FAN2_PWM", "label": "Fan 2 PWM", "direction": "out",
             "function": "Driven high at start.", "confidence": "established"]]]], show: "gpio")
        XCTAssertEqual(named.cell(row: 1)?.textField?.stringValue, "GPA4 OUT\tEC_FAN2_PWM: Fan 2 PWM")
        XCTAssertEqual(named.cell(row: 1)?.toolTip, "Driven high at start.")
        let text = try XCTUnwrap(named.cell(row: 1)?.textField?.attributedStringValue)
        let at = (text.string as NSString).range(of: "EC_FAN2_PWM").location
        let font = text.attribute(.font, at: at, effectiveRange: nil) as? NSFont
        XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains(.bold) ?? false, "the net in bold")
        let rest = text.attribute(.font, at: (text.string as NSString).range(of: "Fan 2").location, effectiveRange: nil) as? NSFont
        XCTAssertFalse(rest?.fontDescriptor.symbolicTraits.contains(.bold) ?? true)

        let flashPanel = try panel(["eflash_area": flash], show: "eflash_area")
        XCTAssertEqual(lines(flashPanel), ["0x2A600  Shipping flag"])
        XCTAssertTrue(flashPanel.shownGroups.isEmpty)
    }

    /// A chip read's values stand after the flash area rows' keys, and the
    /// details say what they mean; the log lists its records.
    func testAChipReadsValuesStandInTheFlashAreaRows() throws {
        var bytes = [UInt8](repeating: 0xFF, count: ECRuntimeData.Layout.chipSize)
        bytes[ECRuntimeData.Layout.bootRetries] = 3
        bytes.replaceSubrange(0x2B800..<0x2B808, with: [0, 0xFC, 0, 0, 4, 0x20, 0x41, 0])
        let runtime = try XCTUnwrap(ECRuntimeData(chipRead: Data(bytes), firmware: ECEventTable.legionNMD562))
        let rows: [String: Any] = ["status": "complete", "rows": [
            ["address": "0x2A600", "size": "0x1", "format": "UINT8", "writers": ["0x5000"], "label": "Boot retries",
             "meaning": "Retry counter.", "confidence": "established"],
            ["address": "0x2B800", "size": "0x80", "format": "EFLASH_EVENT_LOG_RECORD[32]", "writers": ["0x5000"],
             "label": "Event log", "meaning": "The log.", "confidence": "established"]]]
        let panel = try panel(["eflash_area": rows], show: "eflash_area", width: 340)
        XCTAssertEqual(lines(panel), ["0x2A600  Boot retries", "0x2B800  Event log"], "no chip read, no values")
        panel.setRuntime(ECRuntimeReport(runtime, started: true, in: .english))
        XCTAssertEqual(lines(panel), ["0x2A600  3  Boot retries", "0x2B800  2 of 32 records written  Event log"])
        try select(panel, "0x2A600  3  Boot retries")
        XCTAssertEqual(panel.shownDetails.first?.name, "In this dump")
        XCTAssertEqual(panel.shownDetails.first?.value, "3")
        XCTAssertTrue(panel.shownDetails[1].value.hasPrefix("The BIOS did not confirm the last power-ons."))
        try select(panel, "0x2B800  2 of 32 records written  Event log")
        XCTAssertEqual(panel.shownEvents.count, 2)
        XCTAssertTrue(panel.shownEvents[1].hasPrefix("2. 0x20 The GPU stopped answering"), panel.shownEvents[1])
        // The UEFI tree's table: its columns, its rows, its note, and each
        // event's (i) linking to the code that writes the log.
        let log = try XCTUnwrap(panel.shownEventLog)
        XCTAssertEqual(log.columns, ["#", "Event", "Meaning", "Data"])
        XCTAssertEqual(log.rows[1].map(\.text), ["2.", "0x20", "The GPU stopped answering temperature reads in S0",
                                                 "Processor 65 °C"])
        XCTAssertEqual(log.note, "2 of 32 records written")
        XCTAssertEqual(log.rowInfo[0]?.links.count, 1)
        XCTAssertFalse(panel.shownDetails.contains { $0.name == "What it means" }, "the note says it once")
        let drawn = descendants(of: panel, DetailTableRow.self).map(\.texts)
        XCTAssertTrue(drawn.contains(["1.", "0xFC",
                                      "EC start after power reached the EC, or the second record of one start (probably)", ""]),
                      "\(drawn)")
    }

    /// An EC RAM field's code is its Show Usages in the row's menu, at its
    /// address in the EC; its details do not list it. No other record has it.
    func testAnEcRamFieldShowsItsUsagesFromTheMenu() throws {
        let panel = try panel(["ec_ram": ram, "host_commands": commands], show: "ec_ram")
        var asked: [(CodeAddress, String)] = []
        panel.onShowUsages = { asked.append(($0, $2)) }
        let fan = try row(panel, "0x2A–0x2B  Fan speed")
        try select(panel, "0x2A–0x2B  Fan speed")
        XCTAssertFalse(panel.shownDetails.contains { $0.name == CodeRecordSection.columnTitle("Accessed by") })
        let menu = try XCTUnwrap(panel.table.menu)
        panel.menuNeedsUpdate(menu)
        XCTAssertFalse(panel.usagesItem.isHidden)
        XCTAssertEqual(panel.usageTarget(row: fan)?.address, CodeAddress(0x8042A))
        XCTAssertEqual(panel.usageTarget(row: fan)?.name, "FAN")
        XCTAssertEqual(panel.usageTarget(row: fan)?.width, 2, "the row spans two bytes")
        _ = menu.performActionForItem(at: menu.index(of: panel.usagesItem))
        XCTAssertEqual(asked.map(\.0), [CodeAddress(0x8042A)])

        panel.show(id: "host_commands", fallbackTitle: "", font: .systemFont(ofSize: 11))
        panel.table.selectRowIndexes(IndexSet(integer: try row(panel, "0x80  read EC RAM")), byExtendingSelection: false)
        panel.menuNeedsUpdate(menu)
        XCTAssertTrue(panel.usagesItem.isHidden, "a host command has no Show Usages")
    }

    func testALabelIsTheWholeFirstSentenceAndTheListCutsIt() {
        XCTAssertEqual(CodeRecordSection.firstSentence("Reads one byte. Then more."), "Reads one byte")
        let long = String(repeating: "word ", count: 20).trimmingCharacters(in: .whitespaces)
        let profile = AnalysisProfile.ecIteNds32
        let section = CodeRecordSection(profile: profile, record: profile.records.first { $0.id == "gpio" })
        XCTAssertEqual(section.label(["function": .string(long)]), long, "no cut in the text: the cell cuts")
    }

    // MARK: - Width, pointer words, places

    private let longCommands: [String: Any] = [
        "status": "partial", "rows": [
            ["ports": "62/66", "mode": "normal", "cmd": "0x81", "handler": "0x1600",
             "effect": "Write to the auxiliary keyboard output buffer and raise its interrupt", "confidence": "established"],
            ["ports": "62/66", "mode": "normal", "cmd": "0x80", "handler": "0x1500", "label": "Shipping mode flag of the battery pack",
             "effect": "x", "confidence": "inference", "note": "from the ACPI spec"],
            ["ports": "68/6C", "mode": "flash", "cmd": "0x10", "handler": "0x1700", "effect": "Enter flash mode",
             "confidence": "established", "note": "seen in the update tool"]
        ]
    ]

    /// The one column follows the panel's width, and a line's text widens
    /// with it: the words are never cut at a fixed length.
    func testTheColumnAndItsLinesGrowWithThePanel() throws {
        let panel = try self.panel(["host_commands": longCommands], show: "host_commands", width: 180)
        var widths: [CGFloat] = []
        for width in [CGFloat(180), 340, 500] {
            panel.window?.setContentSize(NSSize(width: width, height: 560))
            panel.window?.layoutIfNeeded()
            panel.layoutSubtreeIfNeeded()
            let column = try XCTUnwrap(panel.table.tableColumns.first).width
            XCTAssertGreaterThan(column, width - 40, "at \(width)")
            XCTAssertLessThanOrEqual(panel.table.frame.width, panel.tableScroll.contentSize.width + 0.5)
            let row = try self.row(panel, "0x81  Write to the auxiliary keyboard output buffer and raise its interrupt")
            let cell = try XCTUnwrap(panel.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? RecordRowCell)
            cell.layoutSubtreeIfNeeded()
            widths.append(cell.textField?.frame.width ?? 0)
            let group = try XCTUnwrap(panel.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? RecordGroupCell)
            group.layoutSubtreeIfNeeded()
            // A field's frame stands 2 pt past its text on each side.
            XCTAssertTrue(group.label.stringValue.hasSuffix(")"), "the count after the name")
            XCTAssertGreaterThanOrEqual(group.label.frame.width + 0.5,
                                        min(group.label.intrinsicContentSize.width, group.info.frame.minX - group.label.frame.minX - 40),
                                        "the name takes the room there is, at \(width)")
        }
        XCTAssertGreaterThan(widths[1], widths[0] + 100)
        XCTAssertGreaterThan(widths[2], widths[1] + 100)
    }

    /// No pointer words that repeat what the row, the branch or the legend
    /// line already shows.
    func testNoTooltipRepeatsItsRow() throws {
        let panel = try self.panel(["host_commands": longCommands], show: "host_commands", width: 340)
        XCTAssertNil(panel.legendTitle.toolTip)
        for row in 0..<panel.table.numberOfRows {
            let view = panel.table.view(atColumn: 0, row: row, makeIfNecessary: true)
            if let group = view as? RecordGroupCell {
                XCTAssertNil(group.label.toolTip)
                XCTAssertNil(group.toolTip)
                continue
            }
            let cell = try XCTUnwrap(view as? RecordRowCell)
            let line = cell.textField?.stringValue ?? ""
            let tip = cell.toolTip
            XCTAssertNotEqual(tip, line)
            if let tip { XCTAssertFalse(line.contains(tip), tip) }
        }
        let flashCell = try XCTUnwrap(panel.cell(row: try row(panel, "0x10  Enter flash mode")))
        XCTAssertTrue(flashCell.textField?.stringValue.contains(CodeRecordSection.valueTitle("flash")) ?? false)
        let flash = flashCell
        XCTAssertEqual(flash.toolTip, "seen in the update tool", "a note the line does not show")
        let inferred = try XCTUnwrap(panel.cell(row: try row(panel, "0x80  Shipping mode flag of the battery pack")) as? RecordRowCell)
        XCTAssertNil(inferred.textField?.toolTip)
        XCTAssertEqual(inferred.toolTip, CodeRecordSection.inferenceToolTip(note: "from the ACPI spec"))
    }

    /// The branch a row stands in is not a field of its details.
    func testTheDetailsLeaveOutTheBranch() throws {
        let panel = try self.panel(["host_commands": commands], show: "host_commands")
        try select(panel, "0x80  read EC RAM")
        XCTAssertFalse(panel.shownDetails.map(\.name).contains(CodeRecordSection.columnTitle("Ports")))
        XCTAssertFalse(panel.shownDetails.contains { $0.value == "62/66" })
        let irq = try self.panel(["irq_map": ["status": "complete", "rows": [
            ["irq": 4, "handler": "0x1300", "source": "timer", "enabled_by_firmware": true, "purpose": "tick",
             "confidence": "established"]]]], show: "irq_map")
        try select(irq, "IRQ 4  tick")
        let groupBy = try XCTUnwrap(AnalysisProfile.ecIteNds32.records.first { $0.id == "irq_map" }?.groupBy)
        let title = try XCTUnwrap(AnalysisProfile.ecIteNds32.records.first { $0.id == "irq_map" }?.column(groupBy)?.title)
        XCTAssertFalse(irq.shownDetails.map(\.name).contains(CodeRecordSection.columnTitle(title)))
    }

    /// No text twice in the details: no two blocks equal, none the start of
    /// another — the title, the main text and every field.
    func testTheDetailsNeverRepeatAText() throws {
        let panel = try self.panel(["ec_ram": ram, "host_commands": commands], show: "ec_ram")
        for key in ["0x2A–0x2B  Fan speed", "0x10  Power state", "0x09  a"] {
            try select(panel, key)
            let title = panel.details.content.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue }
            let values = panel.details.content.subviewsDeep.compactMap { ($0 as? ToolFieldRow)?.valueText }
            let blocks = (title + values).filter { !$0.isEmpty }
            XCTAssertEqual(title, [panel.shownDetailTitle], "the shared rows' title")
            for (i, a) in blocks.enumerated() {
                for b in blocks[(i + 1)...] {
                    XCTAssertFalse(a.hasPrefix(b) || b.hasPrefix(a), "\(key): \"\(a)\" / \"\(b)\"")
                }
            }
        }
        try select(panel, "0x2A–0x2B  Fan speed")
        XCTAssertEqual(panel.shownDetailTitle, "0x2A–0x2B", "no label: the key alone")
        XCTAssertEqual(panel.shownDetailSentence, "Fan speed. Little-endian.", "the main text whole, once")
        try select(panel, "0x10  Power state")
        XCTAssertEqual(panel.shownDetailTitle, "0x10 · Power state")
    }

    /// An address of code in the details reads as its function: the name,
    /// then the address; the link opens it.
    func testACodeAddressReadsAsItsFunction() throws {
        let panel = try self.panel(["gpio": ["status": "complete", "rows": [
            ["pin": "GPA3", "direction": "out", "function": "Power LED.", "accessed_by": ["0x1200", "0x1300"],
             "confidence": "established"]]]], show: "gpio")
        panel.placeText = { address in address.value == 0x1200 ? "PwrRead (\(address))" : "PwrPoll + 0x4 (\(address))" }
        var opened: [CodeAddress] = []
        panel.onOpenAddress = { opened.append($0) }
        panel.table.selectRowIndexes(IndexSet(integer: panel.table.numberOfRows - 1), byExtendingSelection: false)
        let accessed = try XCTUnwrap(panel.shownDetails.first { $0.name == CodeRecordSection.columnTitle("Accessed by") })
        XCTAssertEqual(accessed.value, "PwrRead (0x1200), PwrPoll + 0x4 (0x1300)")
    }

    /// Each record keeps its selected row when another is shown and it comes
    /// back, and a new revision keeps it while the key is still there.
    func testEachRecordKeepsItsSelectedRow() throws {
        let object: [String: Any] = ["host_commands": commands, "ec_ram": ram]
        let panel = try self.panel(object, show: "host_commands")
        try select(panel, "0x81  write EC RAM")
        panel.show(id: "ec_ram", fallbackTitle: "", font: .systemFont(ofSize: 11))
        XCTAssertEqual(panel.table.selectedRow, -1)
        try select(panel, "0x10  Power state")
        panel.show(id: "host_commands", fallbackTitle: "", font: .systemFont(ofSize: 11))
        XCTAssertEqual(panel.listText(row: panel.table.selectedRow), "0x81  write EC RAM")
        XCTAssertEqual(panel.shownDetailTitle, "0x81")
        panel.show(id: "ec_ram", fallbackTitle: "", font: .systemFont(ofSize: 11))
        XCTAssertEqual(panel.listText(row: panel.table.selectedRow), "0x10  Power state")
        panel.setRecords(try records(object), statuses: nil, profile: .ecIteNds32)
        XCTAssertEqual(panel.listText(row: panel.table.selectedRow), "0x10  Power state", "a new revision")
        var fewer = ram
        fewer["rows"] = [(ram["rows"] as! [[String: Any]])[0]]
        panel.setRecords(try records(["ec_ram": fewer]), statuses: nil, profile: .ecIteNds32)
        XCTAssertEqual(panel.table.selectedRow, -1, "the row is gone")
    }

    /// The GPIO link of a pin's popover names the pin alone (`GPA3`); the
    /// row it opens is keyed `pin GPA3`.
    func testAPinOpensItsGPIORowByItsValue() throws {
        let gpio = try panel(["gpio": ["status": "complete", "rows": [
            ["pin": "GPJ5", "direction": "in", "function": "Lid switch.", "group": "input", "confidence": "established"],
            ["pin": "GPA3", "direction": "out", "function": "Power LED.", "confidence": "established"]]]], show: "gpio")
        gpio.open("gpio", key: "GPA3")
        XCTAssertEqual(gpio.listText(row: gpio.table.selectedRow), "GPA3  Power LED")
        gpio.open("gpio", key: "pin GPJ5")
        XCTAssertEqual(gpio.listText(row: gpio.table.selectedRow), "GPJ5  Lid switch", "the key's text still opens it")
    }

    /// Between two revisions the rows are let go before the new ones are
    /// read: the row the reader had is chosen again when they come.
    func testARevisionWhoseRowsComeLaterKeepsTheSelectedRow() throws {
        let object: [String: Any] = ["ec_ram": ram]
        let panel = try self.panel(object, show: "ec_ram")
        try select(panel, "0x10  Power state")
        panel.setRecords(nil, statuses: nil, profile: .ecIteNds32)
        XCTAssertEqual(panel.table.numberOfRows, 0, "the new revision's rows are not read yet")
        panel.setRecords(try records(object), statuses: nil, profile: .ecIteNds32)
        XCTAssertEqual(panel.listText(row: panel.table.selectedRow), "0x10  Power state")
    }

    /// Pictures for a person to look at, light and dark, at three widths.
    func testRenderPictures() throws {
        guard let folder = ProcessInfo.processInfo.environment["RECORDS_PNG_DIR"] else { return }
        for dark in [false, true] {
            for width in [CGFloat(180), 340, 500] {
                for id in ["host_commands", "ec_ram", "gpio"] {
                    let gpio: [String: Any] = ["status": "complete", "rows": [
                        ["pin": "GPJ5", "net": "EC_LID_OUT#", "label": "Lid switch", "direction": "in", "function": "Lid switch.", "group": "input", "confidence": "established"]]]
                    let panel = try self.panel(["host_commands": longCommands, "ec_ram": ram, "gpio": gpio], show: id, width: width)
                    panel.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    if id != "gpio" {
                        try select(panel, id == "ec_ram" ? "0x10  Power state"
                                   : "0x81  Write to the auxiliary keyboard output buffer and raise its interrupt")
                    }
                    panel.layoutSubtreeIfNeeded()
                    panel.displayIfNeeded()
                    let rep = try XCTUnwrap(panel.bitmapImageRepForCachingDisplay(in: panel.bounds))
                    panel.cacheDisplay(in: panel.bounds, to: rep)
                    let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    try data.write(to: URL(fileURLWithPath: folder)
                        .appendingPathComponent("\(id)-\(Int(width))-\(dark ? "dark" : "light").png"))
                }
            }
        }
        // The status's popover, for a note with its open part.
        let noted: [String: Any] = ["status": "partial", "rows": (ram["rows"] as? [Any]) ?? [],
            "note": "All rows of the description's Interrupts table. Not checked: handler plates of IRQ 107, 125, 126; the wake-pin handlers' bodies are not reviewed."]
        let panel = try self.panel(["ec_ram": noted], show: "ec_ram", width: 340)
        panel.showStatusInfo()
        if let view = panel.popover.contentViewController?.view {
            view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/status-popover.png"))
        }
        // The FIT panel's details at the same width, filled as
        // `FITToolViewController.renderDetail` fills them, to set beside.
        for dark in [false, true] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 220), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let pane = ToolDetailPane()
            pane.translatesAutoresizingMaskIntoConstraints = true
            pane.frame = NSRect(x: 0, y: 0, width: 340, height: 220)
            window.contentView = pane
            pane.detail.onExpand = {}
            pane.detail.showRows(subject: "1", title: "Microcode update", fields: [
                .init(label: "Address", value: ToolValueTone.standard.attributedValue("0xFFE80000")),
                .init(label: "Size", value: ToolValueTone.standard.attributedValue("0x19C00")),
                .init(label: "Version", value: ToolValueTone.standard.attributedValue("0x0100")),
                .init(label: "Checksum", value: ToolValueTone.bad.attributedValue("0x00 (should be 0x3C)"))])
            window.orderFront(nil)
            pane.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(pane.bitmapImageRepForCachingDisplay(in: pane.bounds))
            pane.cacheDisplay(in: pane.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder)
                .appendingPathComponent("fit-details-340-\(dark ? "dark" : "light").png"))
            window.orderOut(nil)
        }
    }

    func testAnInferredRowCarriesOneTrailingMark() throws {
        let panel = try self.panel(["ec_ram": ram], show: "ec_ram")
        let inferred = try XCTUnwrap(panel.table.view(atColumn: 0, row: 2, makeIfNecessary: true) as? RecordRowCell)
        inferred.layoutSubtreeIfNeeded()
        XCTAssertEqual(inferred.shownMark, CodeRecordSection.inferenceToolTip(note: "named by its use"))
        XCTAssertTrue(inferred.textField?.attributedStringValue.containsAttachments ?? false, "the mark stands after the key")
        XCTAssertTrue(inferred.textField?.font.map { _ in
            (inferred.textField?.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?
                .fontDescriptor.symbolicTraits.contains(.italic) ?? false } ?? false)
        XCTAssertNil((panel.cell(row: 0) as? RecordRowCell)?.shownMark)
    }

    // MARK: - Branches

    /// The (i) of a port pair says what the ports are, then what the review
    /// noted for that pair; a pair with only the review's note has an (i) too.
    func testABranchNoteFollowsThePortsWords() throws {
        var noted = commands
        noted["branch_notes"] = ["62/66": "0x45/0x47 not reviewed"]
        let panel = try self.panel(["host_commands": noted], show: "host_commands")
        let group = try XCTUnwrap(panel.table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? RecordGroupCell)
        group.info.performClick(nil)
        XCTAssertEqual(panel.shownPopoverText,
                       CodeRecordSection.valueSummary(AnalysisProfile.acpiPortsSummary) + "\n\n0x45/0x47 not reviewed")
    }

    /// On the selection's fill the tag and the mark take its colour too.
    func testASelectedRowInvertsItsTagAndMark() throws {
        let panel = try self.panel(["host_commands": longCommands], show: "host_commands", width: 340)
        let cell = try XCTUnwrap(panel.cell(row: try row(panel, "0x10  Enter flash mode")))
        let text = { cell.textField?.attributedStringValue ?? NSAttributedString() }
        func colors() -> Set<NSColor> {
            var found = Set<NSColor>()
            text().enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: text().length)) { color, _, _ in
                if let color = color as? NSColor { found.insert(color) }
            }
            return found
        }
        XCTAssertTrue(colors().contains(.systemOrange))
        cell.backgroundStyle = .emphasized
        XCTAssertEqual(colors(), [.alternateSelectedControlTextColor])
    }

    func testHostCommandsStandUnderTheirPortPairs() throws {
        let panel = try self.panel(["host_commands": commands], show: "host_commands")
        XCTAssertEqual(panel.shownGroups.map(\.value), ["60/64", "62/66", "68/6C"])
        XCTAssertEqual(panel.shownGroups.map(\.rows), [0, 2, 4])
        XCTAssertEqual(panel.shownGroups.map(\.title), [
            "60/64  " + CodeRecordSection.valueTitle("Legacy 8042 port"),
            "62/66  " + CodeRecordSection.valueTitle("ACPI EC"),
            "68/6C  " + CodeRecordSection.valueTitle("OEM channel")])
        let group = try XCTUnwrap(panel.table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? RecordGroupCell)
        XCTAssertTrue(group.label.stringValue.hasSuffix(" (2)"))
        XCTAssertFalse(group.info.isHidden)
        group.info.performClick(nil)
        XCTAssertEqual(panel.shownPopoverText, CodeRecordSection.valueSummary(AnalysisProfile.acpiPortsSummary))
    }

    func testAFontStaysAsABranchClosesAndOpens() throws {
        let panel = try self.panel(["host_commands": commands], show: "host_commands")
        func fonts() -> [String] {
            (0..<panel.table.numberOfRows).compactMap { row -> String? in
                let view = panel.table.view(atColumn: 0, row: row, makeIfNecessary: true)
                let field = (view as? RecordGroupCell)?.label ?? (view as? NSTableCellView)?.textField
                guard let text = field?.attributedStringValue, text.length > 0 else { return nil }
                let font = text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
                return "\(text.string):\(font?.fontName ?? "")@\(font?.pointSize ?? 0)"
            }
        }
        let before = fonts()
        let group = panel.table.item(atRow: 1)
        panel.table.collapseItem(group)
        panel.layoutSubtreeIfNeeded()
        panel.table.expandItem(group)
        panel.layoutSubtreeIfNeeded()
        XCTAssertEqual(fonts(), before)
    }

    // MARK: - Details

    func testTheDetailsSayEachFieldOnce() throws {
        let panel = try self.panel(["host_commands": commands, "ec_ram": ram], show: "host_commands")
        XCTAssertTrue(panel.shownDetails.isEmpty, "nothing selected")
        try select(panel, "0x80  read EC RAM")
        XCTAssertEqual(panel.shownDetailTitle, "0x80")
        XCTAssertEqual(panel.shownDetailSentence, "read EC RAM")
        let names = panel.shownDetails.map(\.name)
        XCTAssertEqual(Set(names).count, names.count)
        XCTAssertFalse(names.contains(CodeRecordSection.columnTitle("Label")))
        let details = Dictionary(uniqueKeysWithValues: panel.shownDetails.map { ($0.name, $0.value) })
        XCTAssertEqual(details[CodeRecordSection.columnTitle("Handler")], "0x1500")
        XCTAssertEqual(details[CodeRecordSection.columnTitle("Data in")], "1 byte: offset")
        XCTAssertEqual(details[CodeRecordSection.columnTitle("EC RAM")], "0x2A")
        XCTAssertEqual(details[CodeRecordSectionView.confidenceTitle], CodeRecordSectionView.inferenceTitle)
        XCTAssertEqual(details[CodeRecordSectionView.noteTitle], "from the ACPI spec")

        var opened: [CodeAddress] = []
        panel.onOpenAddress = { opened.append($0) }
        let links = self.links(panel)
        XCTAssertEqual(links.map(\.title), ["0x1500", "0x2A"])
        links[0].follow()
        XCTAssertEqual(opened, [CodeAddress(0x1500)])
        links[1].follow()
        XCTAssertEqual(panel.recordID, "ec_ram", "a ref switches to its record")
        XCTAssertEqual(panel.listText(row: panel.table.selectedRow), "0x2A–0x2B  Fan speed")
    }

    func testTheDetailsListTheRowsThatNameThisOne() throws {
        let panel = try self.panel(["host_commands": commands, "ec_ram": ram, "eflash_area": flash], show: "ec_ram")
        try select(panel, "0x2A–0x2B  Fan speed")
        let used = try XCTUnwrap(panel.shownDetails.first { $0.name == CodeRecordSectionView.usedByCommandsTitle })
        XCTAssertEqual(used.value, "0x80  read EC RAM\n0x81  write EC RAM")
        try XCTUnwrap(links(panel).first { $0.title == "0x81  write EC RAM" }).follow()
        XCTAssertEqual(panel.recordID, "host_commands")
        XCTAssertEqual(panel.listText(row: panel.table.selectedRow), "0x81  write EC RAM")

        try select(panel, "0x10  set mode")
        XCTAssertEqual(panel.shownDetails.first { $0.name == CodeRecordSectionView.flashAreasTitle }?.value,
                       "0x2A600  Shipping flag")
    }

    func testAnSMBusDevicesCommandsAreASmallTable() throws {
        let panel = try self.panel(["smbus_peers": ["status": "complete", "rows": [
            ["channel": "A", "address": 0x0B, "device": "battery", "confidence": "established",
             "commands": [["cmd": "0x0D", "access": "R", "size": "word", "meaning": "charge"],
                          ["cmd": "0x16", "access": "R", "size": "word", "meaning": "status"]]]]]], show: "smbus_peers")
        try select(panel, "0x0B  battery")
        let grid = try XCTUnwrap(panel.details.content.subviewsDeep.compactMap { $0 as? NSGridView }.first)
        XCTAssertEqual(grid.numberOfRows, 2)
        XCTAssertEqual(grid.numberOfColumns, 4)
        XCTAssertEqual((grid.cell(atColumnIndex: 0, rowIndex: 1).contentView as? NSTextField)?.stringValue, "0x16")
        XCTAssertEqual(panel.shownDetails.first { $0.name == CodeRecordSection.columnTitle("Bus address") }?.value,
                       "0x16")
    }

    // MARK: - The legend, the filter, the width

    /// The status's (i) says what the rows cover and, apart, what is not
    /// checked yet — from the field, or from a note that holds both.
    func testTheStatusNoteIsReadInItsTwoParts() {
        XCTAssertTrue(CodeRecordSection.noteParts(note: "All rows. Not checked: IRQ 107.", notChecked: nil)
            == ("All rows.", "IRQ 107."))
        XCTAssertTrue(CodeRecordSection.noteParts(note: "All rows.", notChecked: "IRQ 107.") == ("All rows.", "IRQ 107."))
        XCTAssertTrue(CodeRecordSection.noteParts(note: "Only this.", notChecked: nil) == ("Only this.", nil))
        XCTAssertTrue(CodeRecordSection.noteParts(note: nil, notChecked: " ") == (nil, nil))
        let partial = CodeRecordSection.notedParts(note: "Partial: each pair's note says what is left.", notChecked: nil)
        XCTAssertTrue(partial == (nil, "Partial:", "each pair's note says what is left."))
    }

    /// Over the list one line, the record and its status; its (i) or a
    /// click on the line opens the review's words on the record — what the
    /// rows cover, then what is not checked — and nothing else.
    func testTheStatusLineCarriesTheReviewsWordsInItsPopover() throws {
        let panel = try self.panel(["host_commands": commands, "ec_ram": ram], show: "host_commands")
        XCTAssertEqual(panel.shownLegendLine, CodeRecordSection.title(of: "host_commands", fallback: "")
            + " · " + String(CodeRecordSection.statusText(.partial, note: nil).dropLast()))
        panel.legendTitle.performClick(nil)
        XCTAssertEqual(panel.shownPopoverText, commands["note"] as? String, "the note alone, no words of the profile")

        panel.show(id: "ec_ram", fallbackTitle: "ec_ram", font: .systemFont(ofSize: 11))
        XCTAssertFalse(panel.statusInfo.isHidden)
        panel.statusInfo.performClick(nil)
        XCTAssertEqual(panel.shownPopoverText, "the battery block is not read yet")

        let bare = try self.panel(["gpio": ["status": "complete", "rows": []]], show: "gpio")
        XCTAssertTrue(bare.statusInfo.isHidden, "nothing to say: no (i)")
    }

    func testTheFilterAtTheFootMatchesKeyAndLabel() throws {
        let panel = try self.panel(["host_commands": commands], show: "host_commands")
        XCTAssertEqual(panel.filterBar.frame.minY, 0)
        XCTAssertLessThanOrEqual(panel.filterBar.frame.maxY, panel.splitter.frame.minY)
        XCTAssertEqual(panel.searchField.placeholderString, CodePaneView.filterPlaceholder)
        panel.setFilter("0x59")
        XCTAssertEqual(panel.shownRows.count, 2)
        panel.setFilter("full speed")
        XCTAssertEqual(panel.shownRows.count, 1)
        XCTAssertEqual(panel.shownGroups.map(\.value), ["68/6C"])
        panel.setFilter("0x1900")
        XCTAssertEqual(panel.shownRows.count, 0, "a handler is a detail, not the line")
        XCTAssertFalse(panel.shownEmptyText.isEmpty)
        XCTAssertTrue(panel.splitter.isHidden, "no row to choose: no details pane")
        panel.setFilter("")
        XCTAssertFalse(panel.splitter.isHidden)
    }

    func testAChosenRowTheFilterStillShowsStaysChosen() throws {
        let panel = try self.panel(["host_commands": commands, "ec_ram": ram], show: "host_commands")
        try select(panel, "0x80  read EC RAM")
        panel.setFilter("0x8")
        XCTAssertEqual(panel.shownDetailTitle, "0x80", "the filter still shows it")
        panel.setFilter("full speed")
        XCTAssertTrue(panel.shownDetails.isEmpty, "filtered out: nothing chosen")
    }

    func testItFitsTheNarrowestNavigatorWithNoSidewaysScroll() throws {
        for record in AnalysisProfile.ecIteNds32.records where record.panel != nil {
            let panel = try self.panel(["host_commands": commands, "ec_ram": ram, "eflash_area": flash],
                                       show: record.id, width: 180)
            XCTAssertFalse(panel.tableScroll.hasHorizontalScroller)
            XCTAssertLessThanOrEqual(panel.table.frame.width, panel.tableScroll.contentSize.width + 0.5, record.id)
            XCTAssertEqual(panel.table.tableColumns.count, 1, record.id)
        }
    }

    func testTheStatusHasFourStates() throws {
        let unanswered = try panel([:], show: "gpio")
        XCTAssertEqual(unanswered.shownStatus, CodeRecordSection.statusText(.unanswered, note: nil))
        XCTAssertEqual(unanswered.shownEmptyText, CodeRecordSectionView.emptyText)
        let none = try panel(["gpio": ["status": "none", "note": "the firmware drives no GPIO", "rows": []]], show: "gpio")
        XCTAssertTrue(none.shownStatus.contains("the firmware drives no GPIO"))
        XCTAssertEqual(none.shownEmptyText, "")
        let early = CodeRecordSectionView(frame: .zero)
        early.setRecords(nil, statuses: ["gpio": "complete"], profile: .ecIteNds32)
        early.show(id: "gpio", fallbackTitle: "GPIO", font: .systemFont(ofSize: 11))
        XCTAssertEqual(early.shownStatus, CodeRecordSection.statusText(.complete, note: nil))
    }

    func testCopyRowCopiesEveryField() throws {
        let panel = try self.panel(["ec_ram": ram], show: "ec_ram")
        let tsv = panel.tsv(rows: IndexSet(integer: 0)).split(separator: "\t", omittingEmptySubsequences: false)
        XCTAssertTrue(tsv.contains("0x09"))
        XCTAssertTrue(tsv.contains("0x80409"))
    }

    /// A record's table selects one row at a time: its details are one row's.
    func testARecordTableSelectsOneRow() throws {
        let panel = try self.panel(["ec_ram": ram], show: "ec_ram")
        XCTAssertFalse(panel.table.allowsMultipleSelection)
    }
}

private extension NSView {
    var subviewsDeep: [NSView] { subviews + subviews.flatMap(\.subviewsDeep) }
}

/// Every view of `type` under `view`.
private func descendants<T: NSView>(of view: NSView, _ type: T.Type) -> [T] {
    view.subviews.flatMap { ($0 as? T).map { [$0] } ?? [] + descendants(of: $0, type) }
}
