import ECRuntimeData
import Foundation
import Localization
import ToolModuleKit
import UEFIImage

// help: panel.uefi.ec-runtime-data
/// An EC chip read's run-time data as the detail shows it, read by the
/// built-in parser (`ECRuntimeData`) with no analysis: a table of the values
/// — whether the EC has started, the boot-retry counter, the host flag, the
/// auto power-on — and the event log as a table of its own, a row per
/// written record, oldest first. Each row's (i) says what the value means in
/// full; with a published review of the module, it also lists the code that
/// writes and reads the area (`links`, by the area's address).
public enum UEFIECRuntimeTables {
    /// The tables for the run-time data, or for one area of it when `only`
    /// names it — the stretch of unknown data at `at` (its offset in the
    /// chip read), when there are several; `started` is what the image's own
    /// byte says.
    public static func tables(_ runtime: ECRuntimeData, started: Bool?, only: ECRuntimeData.AreaKind? = nil,
                              at: Int? = nil,
                              links: [Int: [UEFIDetailField.Link]] = [:],
                              in language: AppLanguage) -> [UEFIDetailTable] {
        var rows: [[UEFIDetailTable.Cell]] = []
        var infos: [UEFIDetailTable.RowInfo?] = []
        func row(_ name: String, _ contents: String, _ meaning: String, _ help: [String], area: Int?) {
            rows.append([.init(name), .init(contents), .init(meaning, tone: .quiet)])
            let text = help.joined(separator: "\n\n")
            infos.append(.init(help: FieldHelp(identifier: name, text: text,
                                               buttonName: L("What the value means", in: language)),
                               links: area.flatMap { links[$0] } ?? []))
        }
        let byte = { (value: UInt8) in String(format: "0x%02X", value) }
        func erased(_ value: UInt8) -> String {
            value == 0xFF ? " " + L("(erased)", in: language) : ""
        }

        if only == nil, let started {
            row(L("EC started", in: language), started ? L("Yes", in: language) : L("No", in: language),
                started ? L("The EC has started from this flash", in: language)
                        : L("The image is as distributed; the EC has not started from it", in: language),
                [L("The EC clears one byte of its signature (0x8D) the first time it starts from its flash: 0xAF as distributed, 0x00 once started. The byte does not count towards the module's identity.", in: language)],
                area: nil)
        }
        if only == nil || only == .bootRetries {
            let value = runtime.bootRetries
            row(ECRuntimeData.AreaKind.bootRetries.name.text(in: language),
                (value.map(String.init) ?? byte(runtime.bootRetriesRaw)) + erased(runtime.bootRetriesRaw),
                value == nil ? L("A value the firmware never writes", in: language)
                    : value == 0 ? L("The last power-on reached the BIOS confirmation", in: language)
                    : L("The BIOS did not confirm the last power-ons", in: language),
                [L("How many times in a row the EC reset itself because the BIOS did not confirm a power-on (host command 0x8E) within about 21 seconds of entering S0. At most 3; the EC clears the counter shortly after the BIOS confirms. A value other than 0 means the last power-ons did not get as far as the BIOS driver that sends the confirmation.", in: language),
                 L("Address", in: language) + ": " + hex(ECRuntimeData.Layout.bootRetries)],
                area: ECRuntimeData.Layout.bootRetries)
        }
        if only == nil || only == .hostFlags {
            row(ECRuntimeData.AreaKind.hostFlags.name.text(in: language),
                byte(runtime.hostFlagsRaw) + erased(runtime.hostFlagsRaw),
                runtime.settingsChangeTokenPending
                    ? L("Settings change from the OS: allowed once", in: language)
                    : L("Settings change from the OS: not allowed", in: language),
                [L("Bit 1 is a one-shot permission for a change of BIOS settings made from the operating system: the host sets it with command 0x59/0xA3, and the BIOS takes it with command 0x7F before it applies such a change. The EC keeps it across resets and does not act on it itself. An erased byte reads as set. The other bits are not used.", in: language),
                 L("Address", in: language) + ": " + hex(ECRuntimeData.Layout.hostFlags)],
                area: ECRuntimeData.Layout.hostFlags)
        }
        if only == nil || only == .autoPowerOn {
            row(ECRuntimeData.AreaKind.autoPowerOn.name.text(in: language),
                byte(runtime.autoPowerOnRaw) + erased(runtime.autoPowerOnRaw),
                runtime.autoPowerOnArmed ? L("Armed", in: language) : L("Not armed", in: language),
                [L("Bit 7 clear arms one automatic power-on: the next time the EC goes from G3 to S5 with the adapter in, it powers the machine on by itself and then erases the byte. Probably used to finish an update after a power loss.", in: language),
                 L("Address", in: language) + ": " + hex(ECRuntimeData.Layout.autoPowerOn)],
                area: ECRuntimeData.Layout.autoPowerOn)
        }
        for area in runtime.areas where area.kind == .unknown && (only == nil || only == .unknown)
            && (at == nil || area.range.lowerBound == at) {
            row(ECRuntimeData.AreaKind.unknown.name.text(in: language) + " " + hex(area.range.lowerBound),
                String(format: L("%1$@ bytes", in: language), String(area.range.count)),
                L("Not known to be written by the EC firmware", in: language),
                [L("Bytes written outside every area the EC firmware is known to use. What wrote them is unknown.", in: language)],
                area: nil)
        }

        var tables: [UEFIDetailTable] = []
        if !rows.isEmpty {
            var table = UEFIDetailTable(title: L("Run-time data", in: language), symbol: "list.bullet.rectangle",
                                        columns: [L("Value", in: language), L("Contents", in: language),
                                                  L("Meaning", in: language)],
                                        rows: rows, linkColumn: -1)
            table.rowInfo = infos
            table.infoColumn = 0
            tables.append(table)
        }
        if only == nil || only == .eventLog {
            tables.append(logTable(runtime, links: links[ECRuntimeData.Layout.eventLog] ?? [], in: language))
        }
        return tables
    }

    /// The event log, a row per written record, oldest first.
    static func logTable(_ runtime: ECRuntimeData, links: [UEFIDetailField.Link],
                         in language: AppLanguage) -> UEFIDetailTable {
        var rows: [[UEFIDetailTable.Cell]] = []
        var infos: [UEFIDetailTable.RowInfo?] = []
        for (number, event) in runtime.events.enumerated() {
            let code = String(format: "0x%02X", event.code)
            var meaning = ""
            var help: [String] = []
            if let known = event.meaning {
                meaning = known.event.text(in: language)
                if known.inferred { meaning += " " + L("(probably)", in: language) }
                help.append(meaning + ".")
                if let action = known.action { help.append(action.text.text(in: language)) }
            } else if runtime.knowsEventCodes {
                meaning = L("A code the firmware is not known to log", in: language)
                help.append(meaning + ".")
            } else {
                meaning = L("unknown", in: language)
                help.append(L("The event codes of this firmware are not known.", in: language))
            }
            var data: [String] = []
            if let cpu = event.processorTemperature {
                data.append(String(format: L("Processor %1$@ °C", in: language), String(cpu)))
            }
            if let gpu = event.gpuTemperature {
                data.append(String(format: L("GPU %1$@ °C", in: language), String(gpu)))
            }
            rows.append([.init("\(number + 1)."), .init(code, isStrong: true), .init(meaning, tone: .quiet),
                         .init(data.joined(separator: ", "))])
            help.append(String(format: L("Slot %1$@ at %2$@", in: language), String(event.slot),
                               hex(ECRuntimeData.Layout.eventLog + event.slot * ECRuntimeData.Layout.eventRecordSize))
                        + ". " + L("Bytes", in: language) + ": "
                        + event.raw.map { String(format: "%02X", $0) }.joined(separator: " "))
            infos.append(.init(help: FieldHelp(identifier: code, text: help.joined(separator: "\n\n"),
                                               buttonName: L("What the event means", in: language)),
                               links: links))
        }
        var notes = [String(format: L("%1$@ of %2$@ records written", in: language),
                            String(runtime.events.count), String(ECRuntimeData.Layout.eventLogRecords))]
        if !runtime.knowsEventCodes {
            notes.append(L("The event codes of this firmware are not known: they are shown as numbers.", in: language))
        }
        if runtime.eventLogStopsRecording {
            notes.append(L("The log is full and its last record ends in FF: the EC takes the log as not full and records nothing more until it is erased.", in: language))
        }
        var table = UEFIDetailTable(title: ECRuntimeData.AreaKind.eventLog.name.text(in: language)
                                        + " · " + hex(ECRuntimeData.Layout.eventLog),
                                    symbol: "list.number",
                                    columns: ["#", L("Event", in: language), L("Meaning", in: language),
                                              L("Data", in: language)],
                                    rows: rows, linkColumn: -1, note: notes.joined(separator: ". "))
        table.rowInfo = infos
        table.infoColumn = 1
        return table
    }

    static func hex(_ value: Int) -> String { String(format: "0x%X", value) }
}
