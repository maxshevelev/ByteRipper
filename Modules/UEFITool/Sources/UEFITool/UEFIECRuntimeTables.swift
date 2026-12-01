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
        let report = ECRuntimeReport(runtime, started: only == nil ? started : nil, in: language)
        let values = report.values.filter { value in
            guard let only else { return true }
            return value.kind == only && (only != .unknown || at == nil || value.address == at)
        }
        var tables: [UEFIDetailTable] = []
        if !values.isEmpty {
            var table = UEFIDetailTable(title: L("Run-time data", in: language), symbol: "list.bullet.rectangle",
                                        columns: [L("Value", in: language), L("Contents", in: language),
                                                  L("Meaning", in: language)],
                                        rows: values.map { [.init($0.name), .init($0.contents),
                                                            .init($0.meaning, tone: .quiet)] },
                                        linkColumn: -1)
            table.rowInfo = values.map { value in
                .init(help: FieldHelp(identifier: value.name, text: value.explanation.joined(separator: "\n\n"),
                                      buttonName: L("What the value means", in: language)),
                      links: value.kind == .unknown ? [] : links[value.address] ?? [])
            }
            table.infoColumn = 0
            tables.append(table)
        }
        if only == nil || only == .eventLog {
            tables.append(logTable(report, links: links[ECRuntimeData.Layout.eventLog] ?? [], in: language))
        }
        return tables
    }

    /// The event log, a row per written record, oldest first.
    static func logTable(_ report: ECRuntimeReport, links: [UEFIDetailField.Link],
                         in language: AppLanguage) -> UEFIDetailTable {
        var table = UEFIDetailTable(title: ECRuntimeData.AreaKind.eventLog.name.text(in: language)
                                        + " · " + hex(ECRuntimeData.Layout.eventLog),
                                    symbol: "list.number",
                                    columns: ["#", L("Event", in: language), L("Meaning", in: language),
                                              L("Data", in: language)],
                                    rows: report.events.map { [.init("\($0.number)."), .init($0.code, isStrong: true),
                                                               .init($0.meaning, tone: .quiet), .init($0.data)] },
                                    linkColumn: -1, note: report.eventLogNote)
        table.rowInfo = report.events.map { event in
            .init(help: FieldHelp(identifier: event.code, text: event.explanation.joined(separator: "\n\n"),
                                  buttonName: L("What the event means", in: language)),
                  links: links)
        }
        table.infoColumn = 1
        return table
    }

    static func hex(_ value: Int) -> String { String(format: "0x%X", value) }
}
