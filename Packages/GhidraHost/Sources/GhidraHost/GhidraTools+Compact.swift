import AgentKit
import Foundation

/// What the tools answer an agent by default: what it has not already got.
/// A review reads thousands of answers, and each repeated what the call
/// named (the module, its project and program), the plate the C already
/// opens with, a `references: []` on every instruction, and every settled
/// proposal with its whole reason. Every tool takes `verbose: true` for the
/// answer as the owner gives it; the owner's own HTTP answers, which the app
/// reads, are not touched.
extension GhidraTools {
    /// The owner's identity on every answer: what the call itself named.
    static let identityKeys = ["module", "project", "program", "language", "image_base"]
    /// The tools whose answer is where a client learns the program's language.
    static let languageTools: Set<String> = ["ghidra_open", "ghidra_create"]
    /// Proposal states nobody votes on any more.
    static let settledProposalStates: Set<String> = ["applied", "withdrawn", "rejected"]
    /// The write tools whose answer nests the owner's answer per change (an
    /// item of a batch, the equate set at each address): the identity there
    /// is the call's own again, once per item.
    static let nestedIdentityTools: Set<String> = ["ghidra_rename_variable", "ghidra_comment", "ghidra_equate"]

    /// `tool` taking `verbose`, and answering compactly without it.
    static func compacted(_ tool: AgentTool) -> AgentTool {
        guard var schema = tool.inputSchema.objectValue, var properties = schema["properties"]?.objectValue,
              properties["verbose"] == nil else { return tool }
        properties["verbose"] = AgentSchema.boolean(
            "The answer in full, as the server holds it: the identity of the module on every answer, and what "
            + "the compact answer leaves out.")
        schema["properties"] = .object(properties)
        let run = tool.run
        let name = tool.name
        return AgentTool(name: tool.name, title: tool.title,
                         description: tool.description + compactNote(name),
                         inputSchema: .object(schema), annotations: tool.annotations) { call in
            var values = call.arguments.values
            let verbose = values.removeValue(forKey: "verbose")?.boolValue ?? false
            var arguments = call.arguments
            arguments = AgentArguments(values, answerBound: arguments.answerBound)
            let answer = try await run(AgentCall(tool: call.tool, arguments: arguments, progress: call.progress))
            guard !verbose, case .json(let value) = answer else { return answer }
            return .json(compact(value, tool: name, arguments: values))
        }
    }

    /// What a tool's description says of its compact answer.
    static func compactNote(_ tool: String) -> String {
        var note = " Without `verbose`, the answer leaves out the module's identity (module, project, program"
        note += languageTools.contains(tool) ? ")" : ", language, image base)"
        switch tool {
        case "ghidra_type_proposals":
            note += "; without `state` or `id` it lists only the live proposals (open, agreed), and a settled one "
                + "(applied, withdrawn, rejected) comes as `id`, `state`, `names`, `author` and `decided`"
        case "ghidra_function":
            note += "; `comments` lists only those the C does not print: the plate is in `plate`, and a comment "
                + "printed in the C is read there"
        case "ghidra_type_definition":
            note += "; each definition gives its `kind`, `size`, `fields` (`name`, `offset`, `type`, `size`, and "
                + "`bits` and `bit_offset` for a bit-field), an enum's `values`, a typedef's `base` and a function's "
                + "`convention`; `verbose` adds the C, the path, packing and alignment, and the comments"
        case "ghidra_disassembly":
            note += "; an instruction with no references has no `references`, and a reference gives `to` and "
                + "`type`, with `function` only when it is another function"
        case "ghidra_set_record":
            note += "; the record comes as its `status`, `row_count` and the rows this call wrote, without its "
                + "columns and the rest of the table (`rows_left_out` counts those), and `ghidra_records` reads them"
        default:
            break
        }
        return note + "."
    }

    /// The compact form of one tool's answer.
    static func compact(_ value: JSONValue, tool: String, arguments: [String: JSONValue]) -> JSONValue {
        var value = value
        switch tool {
        case "ghidra_type_proposals":
            value = compactProposals(value, listAll: arguments["state"] != nil || arguments["id"] != nil)
        case "ghidra_function":
            value = compactFunction(value)
        case "ghidra_disassembly":
            value = compactDisassembly(value)
        case "ghidra_set_record":
            value = compactRecordWrite(value, arguments: arguments)
        case "ghidra_type_definition":
            // `program` here is the type as the program holds it, not the
            // program's name: identity is taken off first, the type kept.
            guard var object = value.objectValue else { break }
            let definitions = ["program", "shared", "edk2"].map { ($0, object[$0]) }
            object = withoutIdentity(.object(object), keepLanguage: false).objectValue ?? object
            for (key, definition) in definitions {
                if let definition { object[key] = compactTypeDescription(definition) }
            }
            return .object(object)
        default:
            break
        }
        if nestedIdentityTools.contains(tool) { value = withoutNestedIdentity(value) }
        return withoutIdentity(value, keepLanguage: languageTools.contains(tool))
    }

    /// Every object below the top without the identity it repeats: the top
    /// level is where the verbose answer keeps it, once.
    static func withoutNestedIdentity(_ value: JSONValue) -> JSONValue {
        func strip(_ value: JSONValue) -> JSONValue {
            if let list = value.arrayValue { return .array(list.map(strip)) }
            guard let object = value.objectValue else { return value }
            return withoutIdentity(.object(object.mapValues(strip)), keepLanguage: false)
        }
        guard let object = value.objectValue else { return strip(value) }
        return .object(object.mapValues(strip))
    }

    /// An owner's answer without its identity: only an object that carries
    /// it (`project` and `program` beside each other), so a `module` that
    /// means something else — the module a proposal is from — stays.
    static func withoutIdentity(_ value: JSONValue, keepLanguage: Bool) -> JSONValue {
        guard var object = value.objectValue, object["project"] != nil, object["program"] != nil else { return value }
        for key in identityKeys where !(keepLanguage && key == "language") { object[key] = nil }
        return .object(object)
    }

    /// A record as a write answers it: where it stands and the rows the call
    /// gave, by their key. One patched row was answered with the whole table,
    /// 40 KB on a large one (issue cb9dd8dd).
    static func compactRecordWrite(_ value: JSONValue, arguments: [String: JSONValue]) -> JSONValue {
        guard var answer = value.objectValue, let records = answer["records"]?.arrayValue else { return value }
        // Rows may come as the JSON text of a list, as the tool takes them.
        func given(_ field: String) -> [[String: JSONValue]] {
            var list = arguments[field]
            if let text = list?.stringValue { list = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
            return (list?.arrayValue ?? []).compactMap(\.objectValue)
        }
        // A number is one value as `69`, `0x45` and `"0x45"`.
        func plain(_ value: JSONValue?) -> String {
            guard let value, value != .null else { return "" }
            guard let text = value.stringValue?.trimmingCharacters(in: .whitespaces).lowercased() else {
                return String(decoding: value.encoded(), as: UTF8.self)
            }
            if text.hasPrefix("0x"), let number = UInt64(text.dropFirst(2), radix: 16) { return String(number) }
            return text
        }
        let written = given("rows") + given("upsert") + given("patch")
        answer["records"] = .array(records.map { record in
            guard var object = record.objectValue, let rows = object["rows"]?.arrayValue else { return record }
            let key = object["key"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let keys = Set(written.map { row in key.map { plain(row[$0]) } })
            let kept = rows.filter { row in keys.contains(key.map { plain(row.objectValue?[$0]) }) }
            object["rows"] = .array(kept)
            if kept.count < rows.count { object["rows_left_out"] = .int(Int64(rows.count - kept.count)) }
            for field in ["columns", "key", "parameters"] { object[field] = nil }
            for field in ["note", "not_checked", "branch_notes"] where arguments[field] == nil { object[field] = nil }
            return .object(object)
        })
        return .object(answer)
    }

    /// The live proposals in full; a settled one as what it was and how it
    /// ended. Without a `state` or an `id`, only the live ones.
    static func compactProposals(_ value: JSONValue, listAll: Bool) -> JSONValue {
        func rows(_ list: [JSONValue]) -> [JSONValue] {
            list.compactMap { row -> JSONValue? in
                guard let object = row.objectValue, let state = object["state"]?.stringValue,
                      settledProposalStates.contains(state) else { return row }
                guard listAll else { return nil }
                return .object(object.filter { ["id", "state", "names", "author", "decided"].contains($0.key) })
            }
        }
        if let list = value.arrayValue { return .array(rows(list)) }
        if var object = value.objectValue, let list = object["proposals"]?.arrayValue {
            object["proposals"] = .array(rows(list))
            return .object(object)
        }
        return value
    }

    /// The function without the comments its C already prints.
    static func compactFunction(_ value: JSONValue) -> JSONValue {
        guard var object = value.objectValue, let comments = object["comments"]?.arrayValue else { return value }
        let c = object["c"]?.stringValue.map(squeezed)
        let kept = comments.filter { row in
            guard let comment = row.objectValue else { return true }
            if comment["kind"]?.stringValue == "plate", object["plate"] != nil { return false }
            guard let c, let text = comment["text"]?.stringValue else { return true }
            let words = squeezed(text)
            return words.isEmpty || !c.contains(words)
        }
        object["comments"] = kept.isEmpty ? nil : .array(kept)
        return .object(object)
    }

    /// Text as the C prints a comment, whatever its line breaks: the
    /// decompiler wraps a long comment and indents the rest, so the words are
    /// compared without the spaces and the comment marks.
    static func squeezed(_ text: String) -> String {
        String(text.replacingOccurrences(of: "/*", with: "").replacingOccurrences(of: "*/", with: "")
            .unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init))
    }

    /// A type's definition as the fields a review reads: no C, path,
    /// packing, alignment or comments (those are `verbose`'s).
    static func compactTypeDescription(_ value: JSONValue) -> JSONValue {
        guard var object = value.objectValue else { return value }
        for key in ["c", "path", "packing", "packing_value", "alignment", "comments", "format"] { object[key] = nil }
        if let fields = object["fields"]?.arrayValue {
            object["fields"] = .array(fields.map { field in
                guard var field = field.objectValue else { return field }
                field["comment"] = nil
                return .object(field)
            })
        }
        return .object(object)
    }

    /// The instructions without what each reference repeats of its row.
    static func compactDisassembly(_ value: JSONValue) -> JSONValue {
        guard var object = value.objectValue, let rows = object["instructions"]?.arrayValue else { return value }
        let function = object["entry"]?.stringValue
        object["instructions"] = .array(rows.map { row in
            guard var instruction = row.objectValue, let references = instruction["references"]?.arrayValue else {
                return row
            }
            if references.isEmpty {
                instruction["references"] = nil
                return .object(instruction)
            }
            let address = instruction["address"]?.stringValue
            instruction["references"] = .array(references.map { reference in
                guard var reference = reference.objectValue else { return reference }
                if let from = reference["from"]?.stringValue, from == address { reference["from"] = nil }
                if let owner = reference["function"]?.stringValue, owner == function { reference["function"] = nil }
                return .object(reference)
            })
            return .object(instruction)
        })
        return .object(object)
    }
}
