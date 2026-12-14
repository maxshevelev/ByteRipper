import CodeAnalysis
import Foundation
import LocalizedText
import ToolModuleCore
import UEFIImage

// help: panel.uefi.ec-runtime-data
/// An EC chip read's run-time data as the detail's rows, one per value the
/// module's published review lists: the name, the value and the value's
/// meaning in a few words, and an (i) whose popover holds what the review
/// says in full, with links to the code that writes and reads it. A log is
/// a row per written slot, its (i) the event's full explanation. A field the
/// review has not named is shown and called unknown. Every word about a value is the review's
/// (`ECFlashDataDecoder`); this only lays them out.
public enum UEFIECRuntimeDetail {
    /// What the run-time data node shows: the decoded areas, or why there
    /// are none.
    public enum State: Equatable, Sendable {
        case decoded([ECFlashDataDecoder.Area])
        /// The store has no published review of this image's module.
        case noReview
    }

    /// The interpretation, apart from the node's own rows: a table of the
    /// values the review lists, and a table per log; `image` is the EC image
    /// whose code the (i)'s links open.
    public static func tables(_ state: State, image: NodeID? = nil, in language: AppLanguage) -> [UEFIDetailTable] {
        let title = L("Run-time data", in: language)
        guard case .decoded(let areas) = state else {
            return [UEFIDetailTable(title: title, symbol: "list.bullet.rectangle", columns: [], rows: [],
                                    note: L("The module's published review is not available: the values are not decoded.",
                                            in: language))]
        }
        if areas.isEmpty {
            return [UEFIDetailTable(title: title, symbol: "list.bullet.rectangle", columns: [], rows: [],
                                    note: L("The module's review lists no flash data areas.", in: language))]
        }
        var values: [(row: [UEFIDetailTable.Cell], info: UEFIDetailTable.RowInfo?)] = []
        var logs: [UEFIDetailTable] = []
        for area in areas {
            let links = code(area, image: image, in: language)
            if area.problem == nil, area.elements.first?.index != nil {
                logs.append(logTable(area, links: links, in: language))
                continue
            }
            for field in fields(of: area, in: language) {
                let parts = field.value.components(separatedBy: " — ")
                values.append(([.init(field.label), .init(parts[0]),
                                .init(parts.dropFirst().joined(separator: " — "), tone: .quiet)],
                               field.help.map { .init(help: $0, links: links) }))
            }
        }
        var tables: [UEFIDetailTable] = []
        if !values.isEmpty {
            var table = UEFIDetailTable(title: title, symbol: "list.bullet.rectangle",
                                        columns: [L("Value", in: language), L("Contents", in: language),
                                                  L("Meaning", in: language)],
                                        rows: values.map(\.row), linkColumn: -1)
            table.rowInfo = values.map(\.info)
            table.infoColumn = 0
            tables.append(table)
        }
        return tables + logs
    }

    /// A log: a row per written record, oldest first — its number, the event
    /// in bold with its (i), the event's meaning in grey, and the record's
    /// other fields.
    static func logTable(_ area: ECFlashDataDecoder.Area, links: [UEFIDetailField.Link],
                         in language: AppLanguage) -> UEFIDetailTable {
        let written = area.elements.filter { !$0.free }
        var rows: [[UEFIDetailTable.Cell]] = []
        var infos: [UEFIDetailTable.RowInfo?] = []
        for (number, element) in written.enumerated() {
            let event = element.fields.first { $0.isEnum }
            let others = element.fields.filter { $0 != event && !$0.name.hasPrefix("Slot") }
            let name: String
            let meaning: String
            if let event, let member = event.member {
                name = "\(member) (\(hex(event.value, width: 1)))"
                meaning = brief(event.memberComment) ?? ""
            } else if let event {
                name = hex(event.value, width: 1)
                meaning = L("not in the review", in: language)
            } else {
                name = ""
                meaning = ""
            }
            rows.append([.init("\(number + 1)."), .init(name, isStrong: true), .init(meaning, tone: .quiet),
                         .init(others.compactMap { field in shown(field).map { "\(field.name) \($0)" } }.joined(separator: ", "))])
            var paragraphs: [String] = []
            if let event, let comment = event.memberComment {
                paragraphs.append(comment)
            } else if let event {
                paragraphs.append(String(format: L("The value %1$@ is not a member of %2$@ in the review.", in: language),
                                         hex(event.value, width: 1), event.type))
            }
            // A value that means no value is left out, words and all.
            for field in others where field.comment != nil {
                guard let value = shown(field) else { continue }
                paragraphs.append("\(field.name) \(value): \(field.comment!)")
            }
            paragraphs.append(String(format: L("Slot %1$@ at %2$@", in: language), String(element.index ?? 0),
                                     hex(UInt64(element.offset), width: 0)) + ". " + bytes(element.raw, in: language))
            infos.append(help(event?.member ?? name, paragraphs, in: language).map { .init(help: $0, links: links) })
        }
        var note = String(format: L("%1$@ of %2$@ records written", in: language),
                          String(written.count), String(area.elements.count))
        if let meaning = area.meaning { note += ". " + meaning }
        var table = UEFIDetailTable(title: "\(hex(UInt64(area.address), width: 0)) · \(area.format)",
                                    symbol: "list.number",
                                    columns: ["#", L("Event", in: language), L("Meaning", in: language),
                                              L("Data", in: language)],
                                    rows: rows, linkColumn: -1, note: note)
        table.rowInfo = infos
        table.infoColumn = 1
        return table
    }

    /// A field the review has not named: Ghidra's padding and placeholders.
    static func isUnnamed(_ name: String) -> Bool {
        name.hasPrefix("Unused") || name.hasPrefix("Unknown") || name.hasPrefix("field_") || name.hasPrefix("padding")
    }

    static func hex(_ value: UInt64, width: Int) -> String {
        String(format: "0x%0\(max(width, 1) * 2)llX", value)
    }

    /// A comment's first sentence, for the row: what the value means in a
    /// few words. The whole comment is in the (i).
    static func brief(_ comment: String?) -> String? {
        guard let comment, !comment.isEmpty else { return nil }
        var end = comment.endIndex
        for stop in [". ", "; "] {
            if let range = comment.range(of: stop), range.lowerBound < end { end = range.lowerBound }
        }
        var text = String(comment[..<end])
        if text.hasSuffix(".") { text.removeLast() }
        if text.count > 80 { text = String(text.prefix(78)) + "…" }
        return text
    }

    /// A value as the review's display says; nil when the display says it
    /// means no value. Without a display, one rule for every field: hex —
    /// a bit field as `0x1`, a whole field at its width (`0x03`).
    static func shown(_ field: ECFlashDataDecoder.Field) -> String? {
        if let display = field.display, display.kind != .enum_, display.kind != .text {
            return display.text(field.value, width: 1)
        }
        return field.bits != nil ? "0x" + String(field.value, radix: 16, uppercase: true) : hex(field.value, width: 1)
    }

    static func valueText(_ field: ECFlashDataDecoder.Field, in language: AppLanguage) -> String {
        var text = shown(field) ?? "—"
        if isUnnamed(field.name), field.comment == nil {
            return text + " — " + L("unknown", in: language)
        }
        if let member = field.member {
            text += " " + member
            if let brief = brief(field.memberComment) { text += " — " + brief }
        } else if field.isEnum {
            text += " — " + L("not in the review", in: language)
        } else if let brief = brief(field.comment) {
            // A number's explanation is its field's comment, as an enum
            // value's is its member's.
            text += " — " + brief
        }
        return text
    }

    /// What the review says of the area itself, for its rows' (i).
    static func areaNotes(_ area: ECFlashDataDecoder.Area, in language: AppLanguage) -> [String] {
        var notes: [String] = []
        switch area.problem {
        case .pastTheEnd: notes.append(L("The area lies past the end of the read.", in: language))
        case .unknownType(let name):
            notes.append(String(format: L("The review defines no type %1$@.", in: language), name))
        case nil: break
        }
        if let meaning = area.meaning { notes.append(meaning) }
        if let note = area.note { notes.append(note) }
        if area.erased { notes.append(L("Every byte is erased (FF).", in: language)) }
        if let confidence = area.confidence { notes.append(L("Confidence", in: language) + ": " + confidence) }
        return notes
    }

    static func help(_ identifier: String, _ paragraphs: [String], in language: AppLanguage) -> FieldHelp? {
        let text = paragraphs.filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !text.isEmpty else { return nil }
        return FieldHelp(identifier: identifier, text: text, buttonName: L("What the review says", in: language))
    }

    static func bytes(_ raw: [UInt8], in language: AppLanguage) -> String {
        L("Bytes", in: language) + ": " + raw.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    static func fields(of area: ECFlashDataDecoder.Area, in language: AppLanguage) -> [UEFIDetailField] {
        let place = hex(UInt64(area.address), width: 0)
        let notes = areaNotes(area, in: language)
        guard area.problem == nil else {
            var field = UEFIDetailField(place, area.format)
            field.help = help(area.format, notes, in: language)
            return [field]
        }
        guard let element = area.elements.first else { return [] }
        // A value of its own: a row per field, the unnamed ones too.
        return element.fields.map { field in
            let name = element.fields.count == 1 ? area.format : field.name
            var row = UEFIDetailField("\(place) \(name)", valueText(field, in: language))
            var paragraphs: [String] = []
            if let comment = field.comment { paragraphs.append(comment) }
            if isUnnamed(field.name), field.comment == nil {
                paragraphs.append(L("The review does not say what this field holds.", in: language))
            }
            if let member = field.member, let comment = field.memberComment {
                paragraphs.append("\(member) (\(hex(field.value, width: 1))): \(comment)")
            }
            paragraphs += notes
            paragraphs.append(bytes(element.raw, in: language))
            row.help = help(name, paragraphs, in: language)
            return row
        }
    }

    /// The code that writes and reads the area, the review's evidence: a
    /// link per address, which opens the code there.
    public static func code(_ area: ECFlashDataDecoder.Area, image: NodeID?, in language: AppLanguage) -> [UEFIDetailField.Link] {
        let places = area.writers.map { (L("Writes", in: language), $0) } + area.readers.map { (L("Reads", in: language), $0) }
        guard !places.isEmpty else { return [] }
        guard let image else { return [] }
        return places.compactMap { place in
            guard let address = CodeAddress(hex: place.1) else { return nil }
            return UEFIDetailField.Link("\(place.0) \(place.1)", target: .code(image: image, address: address.value))
        }
    }
}
