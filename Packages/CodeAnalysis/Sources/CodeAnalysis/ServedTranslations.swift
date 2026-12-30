import Foundation

/// A module's translated description as readers get it (`TOOL_CONTRACTS.md`
/// §21.5): the confirmed texts and nothing else. No draft, no word that one
/// exists, no note, and no names, to whoever asks.
public struct ServedTranslations: Codable, Equatable, Sendable {
    public struct Section: Codable, Equatable, Sendable {
        /// The digest of the English section it was made from.
        public var source: SHA256Digest
        /// Nil in the list of all modules, which gives no texts.
        public var text: String?
    }

    public struct Language: Codable, Equatable, Sendable {
        public var textDigest: SHA256Digest
        public var confirmedAt: String
        /// By the English heading, `summary` for what stands before the first.
        public var sections: [String: Section]

        enum CodingKeys: String, CodingKey {
            case textDigest = "text_digest", confirmedAt = "confirmed_at", sections
        }

        /// Whether the English has moved since the text was made.
        public func isStale(against english: DescriptionSections) -> Bool {
            english.sections.count != sections.count
                || english.sections.contains { sections[$0.name]?.source != $0.digest }
        }

        /// The whole text, its headings in English and in the English text's
        /// order, a section that one no longer has last; nil without the texts.
        public func text(order english: DescriptionSections?) -> String? {
            let order = english?.sections.map(\.name) ?? []
            let parts = (order + DescriptionSections.names.filter { !order.contains($0) }).compactMap { name in sections[name]?.text.map { (name: name, text: $0) } }
            return parts.isEmpty || parts.count != sections.count ? nil : DescriptionSections.joined(parts)
        }

        /// Whether the texts are those the digest names.
        var isWhole: Bool {
            let digests = sections.compactMapValues { $0.text.map { SHA256Digest(data: Data($0.utf8)) } }
            return digests.count == sections.count && DescriptionSections.digest(of: digests) == textDigest
        }
    }

    public var module: SHA256Digest
    /// By language code. A language with nothing confirmed is not there.
    public var languages: [String: Language] = [:]

    public init(module: SHA256Digest) { self.module = module }

    init(_ record: ModuleTranslations, texts: Bool) {
        module = record.module
        languages = record.languages.compactMapValues { language in
            language.confirmed.map { confirmed in
                Language(textDigest: confirmed.textDigest, confirmedAt: confirmed.confirmedAt,
                         sections: confirmed.sections.mapValues { Section(source: $0.source, text: texts ? $0.text : nil) })
            }
        }
    }
}

extension ContentStore {
    /// What readers get of one module; empty, never an error, where nothing is
    /// confirmed or nothing is known of the module.
    public func servedTranslations(of module: SHA256Digest, texts: Bool = true) throws -> ServedTranslations {
        try translations(of: module).map { ServedTranslations($0, texts: texts) } ?? ServedTranslations(module: module)
    }

    /// The confirmed text of a module in a language, for the app; nil when
    /// there is none. A copy of a served store asks its server for a text the
    /// first time it is shown, and throws where it cannot: then there is one,
    /// and it is not here.
    public func confirmedTranslation(of module: SHA256Digest, language: String) throws -> ServedTranslations.Language? {
        guard isMirror else { return try servedTranslations(of: module).languages[language] }
        guard let listed = try mirroredTranslations().first(where: { $0.module == module })?.languages[language] else { return nil }
        let url = translationCopyURL(module)
        if let held = try? decoder.decode(ServedTranslations.self, from: readFile(url)).languages[language],
           held.textDigest == listed.textDigest, held.isWhole { return held }
        guard let ask = partSource?.translations else { throw CodeAnalysisError.objectMissing(listed.textDigest.hex) }
        let fetched = try ask(module)
        guard fetched.module == module, fetched.languages.values.allSatisfy(\.isWhole) else {
            throw CodeAnalysisError.objectCorrupt(listed.textDigest.hex)
        }
        // The list may have moved on while the text was asked for: only what
        // it names now is kept.
        try withLock {
            let now = try mirroredTranslations().first { $0.module == module }
            guard now?.languages.mapValues(\.textDigest) == fetched.languages.mapValues(\.textDigest) else { return }
            try placeFile(try encoder.encode(fetched), at: url)
        }
        return fetched.languages[language]
    }

    // MARK: - The copy of a served store

    /// Beside the store's own records, never in their place: a copy has only
    /// what readers get.
    public var translationCopiesURL: URL { root.appendingPathComponent("served-translations", isDirectory: true) }

    private var translationListURL: URL { translationCopiesURL.appendingPathComponent("list.json") }

    private func translationCopyURL(_ module: SHA256Digest) -> URL {
        translationCopiesURL.appendingPathComponent("\(module.hex).json")
    }

    private func mirroredTranslations() throws -> [ServedTranslations] {
        guard hasFile(translationListURL) else { return [] }
        return try decoder.decode(ServedStoreProtocol.Translations.self, from: readFile(translationListURL)).modules
    }

    /// Takes the server's list, and drops each text it no longer names: one
    /// taken from the readers is not shown from a copy either.
    public func mirrorTranslations(_ list: ServedStoreProtocol.Translations) throws {
        try requireMirror()
        try withLock {
            let data = try encoder.encode(list)
            guard (hasFile(translationListURL) || !list.modules.isEmpty),
                  (try? readFile(translationListURL)) != data else { return }
            let named = Dictionary(list.modules.map { ($0.module, $0.languages.mapValues(\.textDigest)) }) { $1 }
            for url in contents(of: translationCopiesURL) {
                guard let module = SHA256Digest(hex: url.deletingPathExtension().lastPathComponent) else { continue }
                let held = try? decoder.decode(ServedTranslations.self, from: readFile(url)).languages.mapValues(\.textDigest)
                if held == nil || held != named[module] { try removeFile(url) }
            }
            // The list last: until it is there, what is dropped is asked for again.
            try placeFile(data, at: translationListURL)
        }
    }
}
