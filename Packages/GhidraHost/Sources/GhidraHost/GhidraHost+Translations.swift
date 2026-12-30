import CodeAnalysis
import Foundation

/// The translations of the modules' descriptions on the host: a call names the
/// module, the host reads the English it is made from and the store keeps the
/// record (`ContentStore.changeTranslation`). No lease, no revision and no
/// `writes`: the description's own review is not touched.
extension GhidraHost {
    /// The languages a description is translated into. One module's answer to a
    /// reader holds them all: with another one, raise its room in the public
    /// entrance's `EntranceLimits.Need`.
    static let translationLanguages = ["ru"]

    public struct TranslationRequest: Codable, Equatable, Sendable {
        public enum Action: String, Codable, Sendable { case list, read, write, delete, confirm, sendBack = "return", withdraw }
        /// Which text a read gives.
        public enum Place: String, Codable, Sendable, CaseIterable { case draft, confirmed }
        public enum DraftFilter: String, Codable, Sendable, CaseIterable { case none, draft, returned }

        public var action: Action
        public var language: String
        public var agent: String?
        public var module: String?
        public var section: String?
        public var place: Place?
        public var changes: Bool?
        /// A written text.
        public var body: String?
        public var source: SHA256Digest?
        public var base: SHA256Digest?
        /// The digest of the text a confirm, a return, a withdrawal or a delete means.
        public var text: SHA256Digest?
        public var english: SHA256Digest?
        public var note: String?
        public var dryRun: Bool?
        public var state: DescriptionTranslation.State?
        public var draft: DraftFilter?
        public var kind: String?
        public var after: String?
        public var limit: Int?

        public init(_ action: Action, language: String, module: String? = nil, agent: String? = nil) {
            self.action = action
            self.language = language
            self.module = module
            self.agent = agent
        }
    }

    /// What the list needs of an English description, by its object: kept, so
    /// that a list reads a text once per changed description.
    struct EnglishOutline: Sendable {
        var sections: [(name: String, digest: SHA256Digest)] = []
        var size = 0
        /// Why it cannot be cut into the fixed sections.
        var problem: String?
    }

    struct TranslationRead: Sendable {
        var changed: String
        var record: ModuleTranslations
    }

    /// Called by this host's own holder, and by the server's route.
    public func translations(_ request: TranslationRequest) async throws -> Data {
        guard Self.translationLanguages.contains(request.language) else {
            throw Self.refusal(TranslationRefusal.Code.unknownLanguage,
                               "descriptions are translated into: " + Self.translationLanguages.joined(separator: ", "))
        }
        do {
            let answer: [String: Any]
            switch request.action {
            case .list: answer = try await listTranslations(request)
            case .read: answer = try readTranslation(request)
            case .write, .delete, .confirm, .sendBack, .withdraw: answer = try changeTranslation(request)
            }
            return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
        } catch let refusal as TranslationRefusal {
            throw Self.refusal(refusal)
        } catch let error as CodeAnalysisError {
            guard case .storeUnreadable = error else { throw error }
            // The file by its place in the store, whoever asks.
            throw GhidraHostError(.refused, error.description.replacingOccurrences(of: store.root.path + "/", with: ""),
                                  status: 500, code: "store_unreadable")
        }
    }

    // MARK: - Refusals

    static func refusal(_ refusal: TranslationRefusal) -> GhidraHostError {
        var said = refusal.text
        if let present = refusal.present { said += "; the present digest is \(present.hex)" }
        if let lists = refusal.lists {
            for (word, names) in [("missing", lists.missing), ("outdated", lists.outdated), ("extra", lists.extra)] where !names.isEmpty {
                said += "; \(word): " + names.joined(separator: ", ")
            }
        }
        // A first write may differ in every line: enough of it to go on with.
        for each in refusal.differences.prefix(20) {
            said += "; `\(each.section)` \(each.kind.rawValue): English \(Self.few(each.english)), translation \(Self.few(each.translation))"
        }
        if refusal.differences.count > 20 { said += "; and \(refusal.differences.count - 20) more differences" }
        return Self.refusal(refusal.code, said)
    }

    static func refusal(_ code: TranslationRefusal.Code, _ said: String) -> GhidraHostError {
        let next: String, status: Int
        switch code {
        case .noDescription: (next, status) = ("publish an English description first", 409)
        case .noDraft: (next, status) = ("read the module's state", 409)
        case .noConfirmed: (next, status) = ("nothing is with the readers: read the module's state", 409)
        case .sourceChanged: (next, status) = ("read the English again and carry the change over", 409)
        case .draftChanged: (next, status) = ("read the draft again", 409)
        case .confirmedChanged: (next, status) = ("read the confirmed text again", 409)
        case .sectionsOutdated: (next, status) = ("write the sections missing or outdated, take out the extra ones", 409)
        case .ownText: (next, status) = ("leave it to another agent", 409)
        case .englishSections: (next, status) = ("the English is put right in the module's review", 409)
        case .checkFailed: (next, status) = ("put these right and write again", 400)
        case .tooLong, .notText: (next, status) = ("shorten or clean the text", 400)
        case .noModule: (next, status) = ("`description_translations` lists the modules", 404)
        case .unknownLanguage: (next, status) = ("name one of these", 404)
        case .unknownSection: (next, status) = ("`description_translation` lists the sections", 404)
        }
        return GhidraHostError(.refused, "\(said). Next: \(next)", status: status, code: code.rawValue)
    }

    private static func few(_ values: [String]) -> String {
        let shown = values.prefix(8).map { $0.count > 120 ? $0.prefix(120) + "…" : $0 }
        return "[" + shown.joined(separator: " | ") + (values.count > 8 ? " | and \(values.count - 8) more" : "") + "]"
    }

    // MARK: - Reading

    private func translatedModule(_ request: TranslationRequest) throws -> SHA256Digest {
        guard let digest = SHA256Digest(hex: (request.module ?? "").trimmingCharacters(in: .whitespaces).lowercased()),
              isOfTheStore(digest) else {
            throw Self.refusal(.noModule, "this server holds no module \(request.module ?? "")")
        }
        return digest
    }

    private func readTranslation(_ request: TranslationRequest) throws -> [String: Any] {
        let module = try translatedModule(request)
        let translation = try store.translations(of: module)?.languages[request.language] ?? DescriptionTranslation()
        var answer: [String: Any] = ["module": module.hex, "language": request.language]
        answer["name"] = (try? store.analysis(module: module))?.module.name

        // An English text that cannot be cut or read still leaves the
        // translation to be read: it may have to be withdrawn.
        var english: TranslationSource?
        do {
            english = try store.translationSource(of: module)
        } catch let refusal as TranslationRefusal {
            guard refusal.code == .englishSections else { throw refusal }
            answer["english_sections"] = refusal.text
        } catch {
            answer["english_unreadable"] = true
            configuration.log("translations: \(error)")
        }
        answer["english_digest"] = english?.sections.digest.hex
        answer.merge(Self.standing(translation, english?.sections.sections.map { ($0.name, $0.digest) })) { $1 }

        let place = request.place ?? (translation.draft != nil ? .draft : translation.confirmed != nil ? .confirmed : nil)
        let sections: [String: DescriptionTranslation.Section]
        switch place {
        case .draft:
            guard let draft = translation.draft else { throw Self.refusal(.noDraft, "there is no draft") }
            sections = draft.sections
        case .confirmed:
            guard let confirmed = translation.confirmed else { throw Self.refusal(.noConfirmed, "there is no confirmed text") }
            sections = confirmed.sections
        case nil: sections = [:]
        }
        answer["place"] = place?.rawValue ?? NSNull()

        let order = english?.sections.sections.map(\.name) ?? []
        var names = order + DescriptionSections.names.filter { sections[$0] != nil && !order.contains($0) }
        if let section = request.section {
            guard names.contains(section) else {
                throw Self.refusal(.unknownSection, "neither the English nor the translation has a section `\(section)`")
            }
            names = [section]
        }
        answer["sections"] = try names.map { name -> [String: Any] in
            let original = english?.sections[name], held = sections[name]
            var row: [String: Any] = ["section": name]
            row["source"] = original?.digest.hex
            row["english"] = original?.text
            row["text"] = held?.text
            if let held { row["made_from"] = held.source.hex }
            if request.changes == true, let original, let held, held.source != original.digest {
                row["changes"] = try changes(of: name, from: held, to: original.text) ?? NSNull()
            }
            return row
        }
        return answer
    }

    /// The lines of an English section that have changed since it was
    /// translated; nil when the earlier text is no longer kept.
    private func changes(of name: String, from held: DescriptionTranslation.Section, to present: String) throws -> [String]? {
        guard store.hasObject(held.englishObject),
              let earlier = try DescriptionSections(try store.descriptionText(held.englishObject))[name] else { return nil }
        return LineDiff.between(earlier.text, present).rows.compactMap { row in
            switch row {
            case .same: return nil
            case .removed(_, let text): return "- " + text
            case .added(_, let text): return "+ " + text
            }
        }
    }

    /// Where a language of a module stands: the state, and each text there is.
    /// `english` is nil when the English cannot be cut into its sections.
    private static func standing(_ translation: DescriptionTranslation,
                                 _ english: [(name: String, digest: SHA256Digest)]?) -> [String: Any] {
        func lists(_ sections: [String: DescriptionTranslation.Section]) -> [String: Any] {
            guard let english else { return [:] }
            let lists = DescriptionTranslation.lists(sections, english)
            return ["missing": lists.missing, "outdated": lists.outdated, "extra": lists.extra]
        }
        var answer: [String: Any] = [
            "state": (english.map(translation.state(of:)) ?? (translation.confirmed == nil ? .missing : .stale)).rawValue
        ]
        if let draft = translation.draft {
            var row: [String: Any] = ["text_digest": draft.textDigest.hex, "by": draft.by, "at": draft.at,
                                      "writers": Array(draft.writers.suffix(20))]
            if let returned = draft.returned {
                row["returned"] = returned.map { ["by": $0.by, "at": $0.at, "note": $0.note] }
            }
            answer["draft"] = row.merging(lists(draft.sections)) { $1 }
        }
        if let confirmed = translation.confirmed {
            answer["confirmed"] = ["text_digest": confirmed.textDigest.hex, "by": confirmed.by, "at": confirmed.at,
                                   "writers": Array(confirmed.writers.suffix(20)), "confirmed_by": confirmed.confirmedBy,
                                   "confirmed_at": confirmed.confirmedAt].merging(lists(confirmed.sections)) { $1 }
        }
        if let withdrawn = translation.withdrawn {
            answer["withdrawn"] = ["text_digest": withdrawn.textDigest.hex, "by": withdrawn.by, "at": withdrawn.at,
                                   "note": withdrawn.note]
        }
        return answer
    }

    // MARK: - Writing

    private func changeTranslation(_ request: TranslationRequest) throws -> [String: Any] {
        let module = try translatedModule(request)
        let author = TranslationAuthor(name: try Self.agentName(request.agent), publisher: Self.publisher, at: Self.catalogNow)
        func needed(_ digest: SHA256Digest?, _ name: String) throws -> SHA256Digest {
            guard let digest else { throw GhidraHostError(.refused, "give `\(name)`, the digest a read answered", status: 400) }
            return digest
        }
        let dryRun = request.dryRun ?? false
        let (result, record) = try store.changeTranslation(of: module, language: request.language, dryRun: dryRun) {
            translation, english -> (outcome: DescriptionTranslation.Outcome, note: String?) in
            switch request.action {
            case .write:
                guard let body = request.body else { throw GhidraHostError(.refused, "give the `text`", status: 400) }
                let source = try needed(request.source, "source")
                if let section = request.section {
                    return (try translation.write(section: section, text: body, source: source, base: request.base,
                                                  english: try english(), by: author), nil)
                }
                return (try translation.write(text: body, source: source, base: request.base, english: try english(), by: author), nil)
            case .delete:
                let text = try needed(request.text ?? request.base, "base")
                guard let section = request.section else {
                    try translation.deleteDraft(text: text)
                    return (.init(), nil)
                }
                return (try translation.delete(section: section, text: text, by: author), nil)
            case .confirm:
                return (try translation.confirm(text: try needed(request.text, "text"), english: try needed(request.english, "english"),
                                                english: try english(), by: author), nil)
            case .sendBack:
                let note = try Self.note(request.note)
                return (try translation.sendBack(text: try needed(request.text, "text"), note: note, by: author), note)
            case .withdraw:
                let note = try Self.note(request.note)
                return (try translation.withdraw(text: try needed(request.text, "text"), note: note, by: author), note)
            case .list, .read:
                throw GhidraHostError(.refused, "not a write", status: 400)
            }
        }
        if !dryRun, !result.outcome.unchanged { translationReads[module] = nil }

        var answer: [String: Any] = ["module": module.hex, "language": request.language]
        // The write is done: an English that cannot be read is a mark, no error.
        var english: EnglishOutline?
        do {
            english = try store.descriptionObject(of: module).map { try outline(of: $0) }
        } catch {
            answer["english_unreadable"] = true
            configuration.log("translations: \(error)")
        }
        answer.merge(Self.standing(record.languages[request.language] ?? DescriptionTranslation(),
                                   english.flatMap { $0.problem == nil ? $0.sections : nil })) { $1 }
        // The answer to a write that is done has to fit: the notes are the read's.
        if var draft = answer["draft"] as? [String: Any], let returned = draft["returned"] as? [Any] {
            draft["returned"] = nil
            draft["returned_count"] = returned.count
            answer["draft"] = draft
        }
        answer["withdrawn"] = nil
        if result.outcome.unchanged { answer["unchanged"] = true }
        if dryRun { answer["dry_run"] = true }
        if !result.outcome.warnings.isEmpty {
            func short(_ values: [String]) -> [String] {
                values.prefix(5).map { $0.count > 80 ? $0.prefix(80) + "…" : $0 } + (values.count > 5 ? ["… and \(values.count - 5) more"] : [])
            }
            answer["warnings"] = result.outcome.warnings.prefix(20).map {
                ["section": $0.section, "kind": $0.kind.rawValue, "english": short($0.english), "translation": short($0.translation)] as [String: Any]
            }
            if result.outcome.warnings.count > 20 { answer["warnings_left_out"] = result.outcome.warnings.count - 20 }
        }
        if !result.outcome.notes.isEmpty { answer["notes"] = Array(result.outcome.notes.suffix(2)) }
        if let note = result.note { answer["note"] = note }
        return answer
    }

    /// Agents of one account are told apart by the name each gives.
    private static func agentName(_ name: String?) throws -> String {
        let name = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100, !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw GhidraHostError(.refused, "give `agent`: your own name, in one line of 100 characters at most", status: 400)
        }
        return name
    }

    private static func note(_ note: String?) throws -> String {
        let note = (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...2_000).contains(note.count), !note.utf8.contains(0) else {
            throw GhidraHostError(.refused, "give a `note` of 1 to 2,000 characters, with no zero byte", status: 400)
        }
        return note
    }

    // MARK: - The list

    private func listTranslations(_ request: TranslationRequest) async throws -> [String: Any] {
        let limit = min(max(request.limit ?? 50, 1), 200)
        if let after = request.after, SHA256Digest(hex: after) == nil {
            throw GhidraHostError(.refused, "`after` is not a `next` this tool gave", status: 400)
        }
        var only: SHA256Digest?
        if request.module != nil { only = try translatedModule(request) }
        _ = await catalogStatesNow()
        readChangedTranslations()

        var states: [String: Int] = ["missing": 0, "confirmed": 0, "stale": 0]
        var without = 0
        var rows: [[String: Any]] = []
        var described: Set<SHA256Digest> = []
        for (module, read) in catalogStates.sorted(by: { $0.key.hex < $1.key.hex }) {
            if let object = read.description { described.insert(object) }
            if let only, only != module { continue }
            if let kind = request.kind, read.state.kind?.lowercased() != kind.lowercased() { continue }
            guard let object = read.description else { without += 1; continue }
            // It stands nowhere until it is repaired, whatever was asked for.
            if translationsUnreadable.contains(module) {
                rows.append(["module": module.hex, "name": read.state.name, "store_unreadable": "translations/\(module.hex).json"])
                continue
            }
            guard let english = try? outline(of: object) else {
                rows.append(["module": module.hex, "name": read.state.name, "store_unreadable": "objects/\(object.hex)"])
                continue
            }
            let translation = translationReads[module]?.record.languages[request.language] ?? DescriptionTranslation()
            let standing = Self.standing(translation, english.problem == nil ? english.sections : nil)
            let state = standing["state"] as? String ?? ""
            let draft: TranslationRequest.DraftFilter = translation.draft.map { $0.returned == nil ? .draft : .returned } ?? .none
            if let wanted = request.draft, wanted != draft { continue }
            states[state, default: 0] += 1
            if let wanted = request.state, wanted.rawValue != state { continue }
            var row: [String: Any] = ["module": module.hex, "name": read.state.name, "state": state, "english_size": english.size]
            row["kind"] = read.state.kind
            row["english_sections"] = english.problem
            if draft != .none { row["draft"] = draft.rawValue }
            // The lists of the text a write goes over.
            if let text = (standing["draft"] ?? standing["confirmed"]) as? [String: Any] {
                for list in ["missing", "outdated", "extra"] {
                    if let names = text[list] as? [String], !names.isEmpty { row[list] = names }
                }
            }
            if let sections = translation.draft?.sections ?? translation.confirmed?.sections {
                row["text_size"] = sections.values.reduce(0) { $0 + $1.text.utf8.count }
            }
            rows.append(row)
        }
        englishOutlines = englishOutlines.filter { described.contains($0.key) }

        let rest = rows.filter { row in request.after.map { (row["module"] as? String ?? "") > $0.lowercased() } ?? true }
        let page = Array(rest.prefix(limit))
        return ["language": request.language, "states": states, "without_description": without, "total": rows.count,
                "modules": page, "next": rest.count > limit ? page.last?["module"] ?? NSNull() : NSNull()]
    }

    /// An English description's sections by digest, read once.
    private func outline(of object: SHA256Digest) throws -> EnglishOutline {
        if let kept = englishOutlines[object] { return kept }
        let text = try store.descriptionText(object)
        var outline = EnglishOutline(size: text.utf8.count)
        do {
            outline.sections = try TranslationSource(description: text, object: object).sections.sections.map { ($0.name, $0.digest) }
        } catch let refusal as TranslationRefusal {
            outline.problem = refusal.text
        }
        englishOutlines[object] = outline
        return outline
    }

    /// For the tests: the outlines are read again.
    func forgetOutlines() { englishOutlines = [:] }

    /// The records in memory brought to what the folder holds: only one that
    /// changed is read.
    private func readChangedTranslations() {
        translationsUnreadable = []
        let modules = store.translatedModules()
        for module in modules {
            let url = store.translationsURL.appendingPathComponent("\(module.hex).json", isDirectory: false)
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let changed = "\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0):\(values?.fileSize ?? -1)"
            if let kept = translationReads[module], kept.changed == changed { continue }
            do {
                translationReads[module] = try store.translations(of: module).map { TranslationRead(changed: changed, record: $0) }
            } catch {
                translationReads[module] = nil
                translationsUnreadable.insert(module)
                configuration.log("translations: \(error)")
            }
        }
        let held = Set(modules)
        translationReads = translationReads.filter { held.contains($0.key) }
    }
}
