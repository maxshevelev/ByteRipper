import Foundation

/// The translations of one module's description: `translations/<module>.json`
/// in the store. A record of its own, not a field of the reading: a corrected
/// comma makes no revision and has no client read the module again.
public struct ModuleTranslations: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version = currentVersion
    public var module: SHA256Digest
    /// By language code ("ru").
    public var languages: [String: DescriptionTranslation] = [:]

    public init(module: SHA256Digest) { self.module = module }

    /// Every English text a section here was read in.
    var englishObjects: Set<SHA256Digest> {
        Set(languages.values.flatMap { language in
            [language.confirmed?.sections, language.draft?.sections].compactMap { $0 }.flatMap { $0.values.map(\.englishObject) }
        })
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        guard version <= Self.currentVersion else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: container,
                                                   debugDescription: "a newer build's record, version \(version)")
        }
        module = try container.decode(SHA256Digest.self, forKey: .module)
        languages = try container.decode([String: DescriptionTranslation].self, forKey: .languages)
    }
}

/// Who writes: the name an agent gives, and the account or token it came with.
public struct TranslationAuthor: Equatable, Sendable {
    public var name: String
    public var publisher: RevisionPublisher?
    public var at: String

    public init(name: String, publisher: RevisionPublisher? = nil, at: String) {
        self.name = name
        self.publisher = publisher
        self.at = at
    }
}

/// The description a translation is made from: its sections, and the digest of
/// the whole text's object in the store.
public struct TranslationSource: Equatable, Sendable {
    public var sections: DescriptionSections
    public var object: SHA256Digest

    public init(description: String, object: SHA256Digest) throws {
        do { sections = try DescriptionSections(description) } catch let problem as DescriptionSections.Problem {
            throw TranslationRefusal(.englishSections, problem.said)
        }
        self.object = object
    }
}

extension DescriptionSections.Problem {
    var said: String {
        switch self {
        case .unknownHeading(let name): return "the heading `## \(name)` is none of the fixed ones"
        case .repeatedHeading(let name): return "the heading `## \(name)` occurs twice"
        case .secondTitle(let line): return "a second title line: \(line)"
        }
    }
}

/// Why a call changed nothing. Code reads `code`, never `text`.
public struct TranslationRefusal: Error, Equatable, Sendable {
    public enum Code: String, Sendable, CaseIterable {
        case noDescription = "no_description", noDraft = "no_draft", noConfirmed = "no_confirmed"
        case sourceChanged = "source_changed", draftChanged = "draft_changed", confirmedChanged = "confirmed_changed"
        case sectionsOutdated = "sections_outdated", ownText = "own_text", englishSections = "english_sections"
        case checkFailed = "check_failed", tooLong = "too_long", notText = "not_text"
        case noModule = "no_module", unknownLanguage = "unknown_language", unknownSection = "unknown_section"
    }

    public var code: Code
    public var text: String
    /// The digest to name instead, for the three `…_changed`.
    public var present: SHA256Digest?
    public var lists: DescriptionTranslation.Lists?
    public var differences: [TranslationCheck.Difference] = []

    init(_ code: Code, _ text: String, present: SHA256Digest? = nil, lists: DescriptionTranslation.Lists? = nil,
         differences: [TranslationCheck.Difference] = []) {
        self.code = code
        self.text = text
        self.present = present
        self.lists = lists
        self.differences = differences
    }
}

/// One language of a module's description: the text readers get, the draft
/// beside it, and what was last taken from the readers.
///
/// Every change is a function on this value, so a refusal changes nothing and
/// a dry run is the same code with the value thrown away.
public struct DescriptionTranslation: Codable, Equatable, Sendable {
    /// The most a whole text may take, in bytes.
    public static let limit = 256 * 1024

    public struct Section: Codable, Equatable, Sendable {
        public var text: String
        /// The digest of the English section it was made from.
        public var source: SHA256Digest
        /// The store's object of the whole English text that section was read
        /// in, for showing what has changed since. No digest a call names.
        public var englishObject: SHA256Digest

        enum CodingKeys: String, CodingKey { case text, source, englishObject = "english_object" }
    }

    public struct Confirmed: Codable, Equatable, Sendable {
        public var sections: [String: Section]
        public var by: String
        public var at: String
        public var publisher: RevisionPublisher?
        public var writers: [String]
        public var confirmedBy: String
        public var confirmedAt: String
        public var confirmedPublisher: RevisionPublisher?

        public var textDigest: SHA256Digest { DescriptionTranslation.digest(sections) }

        enum CodingKeys: String, CodingKey {
            case sections, by, at, publisher, writers
            case confirmedBy = "confirmed_by", confirmedAt = "confirmed_at", confirmedPublisher = "confirmed_publisher"
        }
    }

    public struct Draft: Codable, Equatable, Sendable {
        public var sections: [String: Section]
        /// The last writer, and everyone who has written to it.
        public var by: String
        public var at: String
        public var publisher: RevisionPublisher?
        public var writers: [String]
        /// Why it was sent back, all that was said since the last write.
        public var returned: [Remark]?

        public var textDigest: SHA256Digest { DescriptionTranslation.digest(sections) }
    }

    public struct Remark: Codable, Equatable, Sendable {
        public var by: String
        public var at: String
        public var publisher: RevisionPublisher?
        public var note: String
    }

    public struct Withdrawal: Codable, Equatable, Sendable {
        public var textDigest: SHA256Digest
        public var by: String
        public var at: String
        public var publisher: RevisionPublisher?
        public var note: String

        enum CodingKeys: String, CodingKey { case textDigest = "text_digest", by, at, publisher, note }
    }

    public var confirmed: Confirmed?
    public var draft: Draft?
    public var withdrawn: Withdrawal?

    public init() {}

    static func digest(_ sections: [String: Section]) -> SHA256Digest {
        DescriptionSections.digest(of: sections.mapValues { SHA256Digest(data: Data($0.text.utf8)) })
    }

    // MARK: States

    public enum State: String, Codable, Sendable { case missing, confirmed, stale }

    /// The sections that keep a text from being the present English one's.
    public struct Lists: Codable, Equatable, Sendable {
        public var missing: [String] = [], outdated: [String] = [], extra: [String] = []
        public var isEmpty: Bool { missing.isEmpty && outdated.isEmpty && extra.isEmpty }
    }

    /// Worked out at each read, never stored.
    public func state(of english: DescriptionSections) -> State { state(of: Self.digests(english)) }

    /// The same of the English sections' digests alone, in their order.
    public func state(of english: [(name: String, digest: SHA256Digest)]) -> State {
        guard let confirmed else { return .missing }
        return Self.lists(confirmed.sections, english).isEmpty ? .confirmed : .stale
    }

    public static func lists(_ sections: [String: Section], _ english: DescriptionSections) -> Lists {
        lists(sections, digests(english))
    }

    public static func lists(_ sections: [String: Section], _ english: [(name: String, digest: SHA256Digest)]) -> Lists {
        var lists = Lists()
        for section in english {
            guard let held = sections[section.name] else { lists.missing.append(section.name); continue }
            if held.source != section.digest { lists.outdated.append(section.name) }
        }
        lists.extra = DescriptionSections.names.filter { name in
            sections[name] != nil && !english.contains { $0.name == name }
        }
        return lists
    }

    private static func digests(_ english: DescriptionSections) -> [(name: String, digest: SHA256Digest)] {
        english.sections.map { ($0.name, $0.digest) }
    }

    /// The whole text, in the English order; a section the English no longer
    /// has comes last.
    public static func text(_ sections: [String: Section], order english: DescriptionSections) -> String {
        let order = english.sections.map(\.name)
        let names = order + DescriptionSections.names.filter { !order.contains($0) }
        return DescriptionSections.joined(names.compactMap { name in sections[name].map { (name, $0.text) } })
    }

    /// Every difference of a text from the present English, where both have
    /// the section.
    public static func differences(_ sections: [String: Section], _ english: DescriptionSections) -> [TranslationCheck.Difference] {
        english.sections.flatMap { section in
            sections[section.name].map {
                TranslationCheck.differences(section: section.name, english: section.text, translation: $0.text)
            } ?? []
        }
    }

    // MARK: Writing

    public struct Outcome: Equatable, Sendable {
        public var unchanged = false
        /// What the check only warns of.
        public var warnings: [TranslationCheck.Difference] = []
        /// What a confirmed draft had been returned with.
        public var notes: [String] = []

        public init() {}
        init(unchanged: Bool = false, warnings: [TranslationCheck.Difference] = [], notes: [String] = []) {
            self.unchanged = unchanged
            self.warnings = warnings
            self.notes = notes
        }
    }

    /// The text a write goes over: the draft, or the confirmed one.
    private var place: [String: Section]? { draft?.sections ?? confirmed?.sections }
    private var placeDigest: SHA256Digest? { draft?.textDigest ?? confirmed?.textDigest }

    /// Writes one section. `source` is the English section it was made from,
    /// `base` the text its author read, nil when there was none.
    public mutating func write(section name: String, text: String, source: SHA256Digest, base: SHA256Digest?,
                               english: TranslationSource, by author: TranslationAuthor) throws -> Outcome {
        guard DescriptionSections.names.contains(name) else {
            throw TranslationRefusal(.unknownSection, "there is no section `\(name)`")
        }
        let body = try Self.checkedText(text)
        if let body, let held = place?[name], held.text == body, held.source == source { return Outcome(unchanged: true) }
        guard let original = english.sections[name] else {
            throw TranslationRefusal(.unknownSection, "the English description has no section `\(name)`")
        }
        guard original.digest == source else {
            throw TranslationRefusal(.sourceChanged, "the English section `\(name)` has changed", present: original.digest)
        }
        try checkBase(base)
        guard let body else { throw Self.empty(name) }
        try Self.checkIsOneSection(body, name: name)
        let found = TranslationCheck.differences(section: name, english: original.text, translation: body)
        try Self.refuse(found)
        var sections = place ?? [:]
        sections[name] = Section(text: body, source: source, englishObject: english.object)
        try keep(sections, by: author)
        return Outcome(warnings: found)
    }

    /// Writes the whole text, with the headings in English. `source` is the
    /// digest of the whole English text (`DescriptionSections.digest`).
    public mutating func write(text: String, source: SHA256Digest, base: SHA256Digest?,
                               english: TranslationSource, by author: TranslationAuthor) throws -> Outcome {
        _ = try Self.checkedText(text)
        let written: DescriptionSections
        do { written = try DescriptionSections(text) } catch let problem as DescriptionSections.Problem {
            throw TranslationRefusal(.checkFailed, problem.said)
        }
        let present = english.sections.digest
        if source == present, let place, Self.lists(place, english.sections).isEmpty, Self.digest(place) == written.digest {
            return Outcome(unchanged: true)
        }
        guard source == present else {
            throw TranslationRefusal(.sourceChanged, "the English description has changed", present: present)
        }
        try checkBase(base)
        let names = (english.sections.sections.map(\.name), written.sections.map(\.name))
        guard names.0 == names.1 else {
            throw TranslationRefusal(.checkFailed, "the sections are not the English ones in their order", differences: [
                .init(section: "", kind: .headings, english: names.0, translation: names.1)])
        }
        var sections: [String: Section] = [:]
        for (original, section) in zip(english.sections.sections, written.sections) {
            sections[section.name] = Section(text: section.text, source: original.digest, englishObject: english.object)
        }
        let found = Self.differences(sections, english.sections)
        try Self.refuse(found)
        try keep(sections, by: author)
        return Outcome(warnings: found)
    }

    /// Takes a section out of the draft; over a confirmed text it starts one.
    public mutating func delete(section name: String, text: SHA256Digest, by author: TranslationAuthor) throws -> Outcome {
        guard DescriptionSections.names.contains(name) else {
            throw TranslationRefusal(.unknownSection, "there is no section `\(name)`")
        }
        guard var sections = place else { throw Self.noDraft }
        guard sections[name] != nil else { return Outcome(unchanged: true) }
        try checkBase(text)
        sections[name] = nil
        try keep(sections, by: author)
        return Outcome()
    }

    public mutating func deleteDraft(text: SHA256Digest) throws {
        guard draft != nil else { throw Self.noDraft }
        try checkBase(text)
        draft = nil
    }

    // MARK: Confirming

    /// Gives the draft to the readers. `english` is the digest of the whole
    /// English text its reader has read.
    public mutating func confirm(text: SHA256Digest, english read: SHA256Digest, english: TranslationSource,
                                 by author: TranslationAuthor) throws -> Outcome {
        guard let draft, draft.textDigest == text else {
            if let confirmed, confirmed.textDigest == text, confirmed.confirmedBy == author.name { return Outcome(unchanged: true) }
            guard let draft else { throw Self.noDraft }
            throw Self.changed(draft.textDigest)
        }
        let present = english.sections.digest
        guard read == present else {
            throw TranslationRefusal(.sourceChanged, "the English description has changed", present: present)
        }
        let lists = Self.lists(draft.sections, english.sections)
        guard lists.isEmpty else {
            throw TranslationRefusal(.sectionsOutdated, "the draft is not of the present English text", lists: lists)
        }
        guard !draft.writers.contains(author.name) else {
            throw TranslationRefusal(.ownText, "\(author.name) has written to this text; another agent confirms it")
        }
        let found = Self.differences(draft.sections, english.sections)
        try Self.refuse(found)
        confirmed = Confirmed(sections: draft.sections, by: draft.by, at: draft.at, publisher: draft.publisher,
                              writers: draft.writers, confirmedBy: author.name, confirmedAt: author.at,
                              confirmedPublisher: author.publisher)
        self.draft = nil
        return Outcome(warnings: found, notes: draft.returned?.map(\.note) ?? [])
    }

    /// Sends the draft back to its writers.
    public mutating func sendBack(text: SHA256Digest, note: String, by author: TranslationAuthor) throws -> Outcome {
        guard let draft else { throw Self.noDraft }
        guard draft.textDigest == text else { throw Self.changed(draft.textDigest) }
        let said = draft.returned ?? []
        if said.contains(where: { $0.by == author.name && $0.note == note }) { return Outcome(unchanged: true) }
        self.draft?.returned = Self.last(said + [Remark(by: author.name, at: author.at, publisher: author.publisher, note: note)])
        return Outcome()
    }

    /// Takes the confirmed text from the readers, who get the English at once.
    /// The confirmed place is looked at first: a text withdrawn before and
    /// confirmed again unchanged has the same digest.
    public mutating func withdraw(text: SHA256Digest, note: String, by author: TranslationAuthor) throws -> Outcome {
        guard let confirmed, confirmed.textDigest == text else {
            if let withdrawn, withdrawn.textDigest == text, withdrawn.by == author.name { return Outcome(unchanged: true) }
            guard let confirmed else { throw TranslationRefusal(.noConfirmed, "there is no confirmed text") }
            throw TranslationRefusal(.confirmedChanged, "another text is confirmed now", present: confirmed.textDigest)
        }
        let remark = Remark(by: author.name, at: author.at, publisher: author.publisher, note: note)
        if draft == nil {
            draft = Draft(sections: confirmed.sections, by: confirmed.by, at: confirmed.at,
                          publisher: confirmed.publisher, writers: confirmed.writers, returned: [remark])
        } else {
            // It probably began from the same mistake: its writers are told,
            // and nobody confirms their own sections that way.
            let said = draft?.returned ?? []
            draft?.returned = Self.last(said + [remark])
            let writers = Self.joined(draft?.writers ?? [], confirmed.writers)
            draft?.writers = writers
        }
        self.confirmed = nil
        withdrawn = Withdrawal(textDigest: text, by: author.name, at: author.at, publisher: author.publisher, note: note)
        return Outcome()
    }

    // MARK: Parts

    private mutating func keep(_ sections: [String: Section], by author: TranslationAuthor) throws {
        let size = sections.reduce(0) { $0 + $1.key.utf8.count + $1.value.text.utf8.count + 8 }
        guard size <= Self.limit else {
            throw TranslationRefusal(.tooLong, "the text would take \(size) bytes, over \(Self.limit)")
        }
        // The confirmed text's writers do not pass to a draft begun from it.
        draft = Draft(sections: sections, by: author.name, at: author.at, publisher: author.publisher,
                      writers: Self.joined(draft?.writers ?? [], [author.name]))
    }

    /// The newest notes are kept; one more never stops a withdrawal.
    private static func last(_ remarks: [Remark]) -> [Remark] { Array(remarks.suffix(50)) }

    private static func joined(_ one: [String], _ other: [String]) -> [String] {
        one + other.filter { !one.contains($0) }
    }

    private func checkBase(_ base: SHA256Digest?) throws {
        guard base == placeDigest else { throw Self.changed(placeDigest) }
    }

    private static func changed(_ present: SHA256Digest?) -> TranslationRefusal {
        TranslationRefusal(.draftChanged, present == nil ? "there is no text yet: `base` is null" : "the text is another now",
                           present: present)
    }

    private static let noDraft = TranslationRefusal(.noDraft, "there is no draft")

    private static func empty(_ name: String) -> TranslationRefusal {
        TranslationRefusal(.checkFailed, "the section is empty", differences: [
            .init(section: name, kind: .empty, english: [], translation: [])])
    }

    private static func checkedText(_ text: String) throws -> String? {
        guard text.utf8.count <= limit else {
            throw TranslationRefusal(.tooLong, "the text takes \(text.utf8.count) bytes, over \(limit)")
        }
        guard !text.utf8.contains(0) else { throw TranslationRefusal(.notText, "the text holds a zero byte") }
        return DescriptionSections.normalized(text)
    }

    /// A section's body with a heading in it would be two sections.
    private static func checkIsOneSection(_ body: String, name: String) throws {
        let whole = name == DescriptionSections.summary ? body : "## \(name)\n\n\(body)"
        do {
            guard try DescriptionSections(whole).sections.map(\.name) == [name] else {
                throw TranslationRefusal(.checkFailed, "the text holds more than the section `\(name)`")
            }
        } catch let problem as DescriptionSections.Problem {
            throw TranslationRefusal(.checkFailed, problem.said)
        }
    }

    private static func refuse(_ found: [TranslationCheck.Difference]) throws {
        let refused = found.filter(\.isRefusal)
        guard refused.isEmpty else {
            throw TranslationRefusal(.checkFailed, "the text differs from the English where it may not", differences: refused)
        }
    }
}
