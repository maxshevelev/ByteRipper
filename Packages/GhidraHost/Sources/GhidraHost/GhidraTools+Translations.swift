import AgentKit
import CodeAnalysis
import Foundation

/// The four tools of the translated module descriptions, for agents that
/// review. A draft is shown to agents only; readers get a text once another
/// agent has confirmed it.
extension GhidraTools {
    static func translationTools(_ backend: GhidraBackend) -> [AgentTool] {
        [translationsTool(backend), translationTool(backend), translateTool(backend), translationConfirmTool(backend)]
    }

    private static let languageProperty = AgentSchema.choice(GhidraHost.translationLanguages, "The language of the translation.")
    private static let sectionProperty = AgentSchema.string(
        "One section: `summary` (the title line and what stands before the first heading) or an English `## ` heading.")

    private static func digest(_ arguments: AgentArguments, _ name: String) throws -> SHA256Digest? {
        guard let text = try arguments.optionalString(name) else { return nil }
        guard let digest = SHA256Digest(hex: text) else { throw AgentToolError("`\(name)` is a digest a read answered: 64 hex digits.") }
        return digest
    }

    private static func choice<T: RawRepresentable & CaseIterable>(_ arguments: AgentArguments, _ name: String) throws -> T?
    where T.RawValue == String {
        guard let text = try arguments.optionalString(name) else { return nil }
        guard let value = T(rawValue: text) else {
            throw AgentToolError("`\(name)` is one of: " + T.allCases.map(\.rawValue).joined(separator: ", ") + ".")
        }
        return value
    }

    static func translationsTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "description_translations",
            title: "List the translated module descriptions",
            description: """
                Where the modules' descriptions stand in a `language`: for each published module with an English \
                description its `state` — `missing` (readers get no translation), `confirmed`, or `stale` (they \
                have one, and the English has changed since) — and its `draft`, `draft` or `returned` (sent back \
                with a note), when there is one. `missing`, `outdated` and `extra` name the sections that keep \
                the text in work from being the present English one's. `english_sections` marks a description \
                whose headings are not the fixed ones: it cannot be translated until its review puts them right. \
                `states` counts the modules the other filters leave; `without_description` those with no \
                published description, which are not listed. A list comes in pages: pass `next` back as `after`. \
                `store_unreadable` marks a module of which a file cannot be read, and names it. It writes nothing.
                """,
            inputSchema: AgentSchema.object([
                "language": languageProperty,
                "state": AgentSchema.choice(["missing", "confirmed", "stale"], "Only modules in this state."),
                "draft": AgentSchema.choice(GhidraHost.TranslationRequest.DraftFilter.allCases.map(\.rawValue),
                                            "Only modules with this draft; `none`: with no draft."),
                "kind": AgentSchema.string("Only modules of this kind, as `ghidra_modules` gives it: `EC`, for one."),
                "module": moduleProperty,
                "after": AgentSchema.string("The `next` of the page before."),
                "limit": AgentSchema.integer("How many in a page: 1 to 200, default 50.")
            ], required: ["language"]),
            annotations: .readOnly
        ) { call in
            let arguments = call.arguments
            var request = GhidraHost.TranslationRequest(.list, language: try arguments.string("language"),
                                                        module: try arguments.optionalString("module"))
            if let state = try arguments.optionalString("state") {
                guard let value = DescriptionTranslation.State(rawValue: state) else {
                    throw AgentToolError("`state` is one of: missing, confirmed, stale.")
                }
                request.state = value
            }
            request.draft = try choice(arguments, "draft")
            request.kind = try arguments.optionalString("kind")
            request.after = try arguments.optionalString("after")
            request.limit = arguments["limit"] == nil ? nil : Int(clamping: try arguments.integer("limit"))
            // The rows are cut to the bound, whatever `limit` asked for.
            let asked = request
            return try await answer {
                var asked = asked
                while true {
                    let data = try await backend.translations(asked)
                    let limit = min(max(asked.limit ?? 50, 1), 200)
                    guard data.count > arguments.answerBound, limit > 1 else { return data }
                    asked.limit = limit / 2
                }
            }
        }
    }

    static func translationTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "description_translation",
            title: "Read a translated module description",
            description: """
                Reads a module's description in English and in a `language`, section by section: the draft when \
                there is one, else the confirmed text; `place` asks for either. Each section has its `english`, \
                the `source` digest a write of it names, the translated `text`, and `made_from`, the digest it was \
                translated from: another than `source` means the English has changed. `changes: true` adds the \
                English lines taken out (`- `) and put in (`+ `) since; null when the earlier text is no longer \
                kept. `draft` and `confirmed` give each text's `text_digest`, which a write names as `base` and \
                a confirm as `text`, with its writers, the notes it was `returned` with, and its `missing`, \
                `outdated` and `extra` sections. `english_digest` is the whole English text's. A description too \
                long for one answer comes without its texts and `truncated: true`: read it by `section`; a \
                section too long comes in parts, `next` passed back as `after`.
                """,
            inputSchema: AgentSchema.object([
                "module": moduleProperty,
                "language": languageProperty,
                "section": sectionProperty,
                "place": AgentSchema.choice(GhidraHost.TranslationRequest.Place.allCases.map(\.rawValue), "Which text to read."),
                "changes": AgentSchema.boolean("With what the English has changed since, for each outdated section."),
                "after": AgentSchema.string("With `section`: the `next` of the part before.")
            ], required: ["module", "language"]),
            annotations: .readOnly
        ) { call in
            let arguments = call.arguments
            var request = GhidraHost.TranslationRequest(.read, language: try arguments.string("language"),
                                                        module: try module(arguments).hex)
            request.section = try arguments.optionalString("section")
            request.place = try choice(arguments, "place")
            request.changes = try arguments.bool("changes", default: false)
            let after = try arguments.optionalString("after")
            if after != nil, request.section == nil { throw AgentToolError("`after` goes with a `section`.") }
            let asked = request, bound = arguments.answerBound
            let whole = try await answer { try await backend.translations(asked) }
            guard case .json(let value) = whole else { return whole }
            return .json(try TranslationParts.fitted(value, bySection: asked.section != nil, after: after, bound: bound))
        }
    }

    static func translateTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "description_translate",
            title: "Write a translated module description",
            description: """
                Writes a `section` of a module's translated description, or with no `section` the whole text, its \
                `## ` headings in English and in the English order. It goes into the draft, which no reader sees \
                until another agent confirms it; the first write over a confirmed text starts a draft from it. \
                `source` is the digest of the English it was made from: the section's `source`, or `english_digest` \
                for the whole. `base` is the `text_digest` of the text you read — the draft's, or the confirmed one's \
                when there is no draft — and is left out only when there is neither. Code spans, link targets, \
                hexadecimal numbers, GUIDs, fenced blocks, tables' rows and columns and the `###` headings' number \
                and level are the English ones, or the write is refused with each difference, as it is when only \
                one of the two has a title line; `warnings` name a title in other words, decimal numbers, repeats and lengths that differ, and paragraphs left in English. \
                When only the English moved and the translation holds, write the same text with the new `source`. \
                `delete: true` takes the `section` out, or drops the whole draft with none named. No lease is \
                needed, and no revision is made. A write already there answers `unchanged`.
                """,
            inputSchema: AgentSchema.object([
                "module": moduleProperty,
                "language": languageProperty,
                "agent": agentProperty,
                "section": sectionProperty,
                "text": AgentSchema.string("The translated text; a section's without its heading."),
                "source": AgentSchema.string("The digest of the English it was made from."),
                "base": AgentSchema.string("The `text_digest` of the text you read."),
                "delete": AgentSchema.boolean("Take the section out, or drop the draft."),
                "dry_run": AgentSchema.boolean("Check only: nothing is written.")
            ], required: ["module", "language", "agent"]),
            annotations: .edit
        ) { call in
            let arguments = call.arguments
            let delete = try arguments.bool("delete", default: false)
            var request = GhidraHost.TranslationRequest(delete ? .delete : .write, language: try arguments.string("language"),
                                                        module: try module(arguments).hex, agent: try arguments.string("agent"))
            request.section = try arguments.optionalString("section")
            request.base = try digest(arguments, "base")
            request.dryRun = try arguments.bool("dry_run", default: false)
            if delete {
                for name in ["text", "source"] where arguments[name] != nil { throw AgentToolError("`delete` takes no `\(name)`.") }
            } else {
                request.body = try arguments.string("text")
                request.source = try digest(arguments, "source")
            }
            let asked = request
            return try await answer { try await backend.translations(asked) }
        }
    }

    static func translationConfirmTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "description_translation_confirm",
            title: "Confirm, return or withdraw a translation",
            description: """
                Decides on a translated description. `confirm` gives the draft to the readers: name `text`, the \
                draft's `text_digest`, and `english`, the `english_digest`, both as you read them. Every section \
                has to be there and of the present English, and an agent that wrote any of it cannot confirm it. \
                `return` sends the draft back with a `note` saying what is wrong. `withdraw` takes a confirmed \
                text found wrong from the readers, who get the English at once: name its `text_digest` as \
                `text`, and why in `note`; it becomes a returned draft, or its note joins the draft there is. \
                Any agent may return or withdraw, its author too. Read both texts whole before you confirm: the mechanical \
                check knows nothing of the language. The answer gives the state, the open `warnings` and the \
                `notes` the draft had been returned with.
                """,
            inputSchema: AgentSchema.object([
                "module": moduleProperty,
                "language": languageProperty,
                "agent": agentProperty,
                "action": AgentSchema.choice(["confirm", "return", "withdraw"], "What is decided."),
                "text": AgentSchema.string("The `text_digest` of the text you read."),
                "english": AgentSchema.string("For `confirm`: the `english_digest` you read."),
                "note": AgentSchema.string("For `return` and `withdraw`: what is wrong, 1 to 2,000 characters."),
                "dry_run": AgentSchema.boolean("Check only: nothing is written.")
            ], required: ["module", "language", "agent", "action", "text"]),
            annotations: .edit
        ) { call in
            let arguments = call.arguments
            guard let action = GhidraHost.TranslationRequest.Action(rawValue: try arguments.string("action")),
                  [.confirm, .sendBack, .withdraw].contains(action) else {
                throw AgentToolError("`action` is confirm, return or withdraw.")
            }
            let idle = action == .confirm ? "note" : "english"
            guard arguments[idle] == nil else { throw AgentToolError("`\(action.rawValue)` takes no `\(idle)`.") }
            var request = GhidraHost.TranslationRequest(action, language: try arguments.string("language"),
                                                        module: try module(arguments).hex, agent: try arguments.string("agent"))
            request.text = try digest(arguments, "text")
            request.english = try digest(arguments, "english")
            request.note = try arguments.optionalString("note")
            request.dryRun = try arguments.bool("dry_run", default: false)
            let asked = request
            return try await answer { try await backend.translations(asked) }
        }
    }
}

/// A read of a description cut to what one answer may hold.
enum TranslationParts {
    static func fitted(_ value: JSONValue, bySection: Bool, after: String?, bound: Int) throws -> JSONValue {
        guard case .object(var answer) = value, case .array(let rows)? = answer["sections"] else { return value }
        // The newest notes, a quarter of the answer at most.
        if case .object(var draft)? = answer["draft"], case .array(let notes)? = draft["returned"] {
            var size = 0
            let kept = notes.reversed().prefix { size += $0.jsonText.utf8.count; return size < bound / 4 }
            let shown = kept.isEmpty ? Array(notes.suffix(1)) : Array(kept.reversed())
            if shown.count < notes.count {
                draft["returned"] = .array(shown)
                draft["returned_left_out"] = .int(Int64(notes.count - shown.count))
                answer["draft"] = .object(draft)
            }
        }
        guard bySection, case .object(let row)? = rows.first else {
            guard JSONValue.object(answer).jsonText.utf8.count > bound else { return .object(answer) }
            answer["sections"] = .array(rows.map { row in
                guard case .object(var members) = row else { return row }
                for text in ["english", "text", "changes"] {
                    if let held = members[text]?.stringValue { members["\(text)_size"] = .int(Int64(held.utf8.count)) }
                    if case .array(let lines)? = members[text] { members["\(text)_lines"] = .int(Int64(lines.count)) }
                    members[text] = nil
                }
                return .object(members)
            })
            answer["truncated"] = .bool(true)
            return .object(answer)
        }
        let both = ["english", "text"].map { row[$0]?.stringValue ?? "" }.joined(separator: "\u{0}")
        let mark = String(SHA256Digest(data: Data(both.utf8)).hex.prefix(12))
        let texts = ["english", "text"].map { name in
            row[name]?.stringValue.map { $0.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) } ?? []
        }
        // Where each text goes on, by its line, in the two texts as they were.
        var from = [0, 0]
        if let after {
            let parts = after.split(separator: ":").map(String.init), lines = parts.prefix(2).compactMap { Int($0) }
            guard parts.count == 3, lines.count == 2 else { throw AgentToolError("`after` is not a `next` this tool gave.") }
            guard parts[2] == mark, zip(lines, texts).allSatisfy({ (0...$1.count).contains($0) }) else {
                throw AgentToolError("The text has changed since that part: read the section from its start, without `after`.")
            }
            from = lines
            // The first part had them.
            if case .object(var draft)? = answer["draft"] {
                draft["returned"] = nil; draft["returned_left_out"] = nil
                answer["draft"] = .object(draft)
            }
        }
        // The changed lines take a quarter at most: all of a section may be new.
        var whole = row
        if case .array(let lines)? = row["changes"] {
            var size = 0
            let kept = lines.prefix { size += $0.jsonText.utf8.count + 1; return size < bound / 4 }
            if kept.count < lines.count {
                whole["changes"] = .array(kept + [.string("… and \(lines.count - kept.count) more lines")])
            }
        }
        var room = bound
        while true {
            var part = whole, to = from
            for (index, name) in ["english", "text"].enumerated() where row[name]?.stringValue != nil {
                // One text may end parts before the other.
                if from[index] > 0, from[index] >= texts[index].count { part[name] = nil; continue }
                var size = 0
                while to[index] < texts[index].count, size == 0 || size + texts[index][to[index]].utf8.count < room / 2 {
                    size += texts[index][to[index]].utf8.count + 1
                    to[index] += 1
                }
                part[name] = .string(texts[index][min(from[index], to[index])..<to[index]].joined(separator: "\n"))
            }
            if after != nil { part["changes"] = nil }
            let ended = to[0] >= texts[0].count && to[1] >= texts[1].count
            answer["sections"] = .array([.object(part)])
            answer["next"] = ended ? .null : .string("\(to[0]):\(to[1]):\(mark)")
            if JSONValue.object(answer).jsonText.utf8.count <= bound || room < 64 { return .object(answer) }
            room = room * 3 / 4
        }
    }
}
