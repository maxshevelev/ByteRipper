import Foundation

/// A module's description in every language a reader can have it in: the
/// English original, and the confirmed translations (`TOOL_CONTRACTS.md` §21.5).
public struct DescriptionTexts: Equatable, Sendable {
    public struct Translation: Equatable, Sendable {
        /// Its headings are the English ones: the reader's side draws them in
        /// the language (`markdown(in:heading:)`).
        let sections: [ServedTranslations.Named]
        /// The English has changed since it was made.
        public let isStale: Bool
    }

    /// The original's language code.
    public static let original = "en"

    public let english: String?
    /// By language code.
    public let translations: [String: Translation]

    public init(english: String?, translations: [String: ServedTranslations.Language] = [:]) {
        self.english = english
        // A translation of nothing has nothing to stand for.
        guard let english, !english.isEmpty else { self.translations = [:]; return }
        let sections = try? DescriptionSections(english)
        self.translations = translations.compactMapValues { language in
            language.named(order: sections).map {
                Translation(sections: $0, isStale: sections.map(language.isStale) ?? true)
            }
        }
    }

    /// What there is to choose from, the original first.
    public var languages: [String] {
        (english ?? "").isEmpty ? [] : [Self.original] + translations.keys.sorted()
    }

    /// The language shown to someone who wants `wanted`.
    public func language(for wanted: String) -> String { translations[wanted] == nil ? Self.original : wanted }

    /// The text in `language`, each fixed heading as `heading` says it.
    public func markdown(in language: String, heading: (String) -> String = { $0 }) -> String? {
        guard let translation = translations[language] else { return english }
        return DescriptionSections.joined(translation.sections.map { ($0.name, $0.text) }, heading: heading)
    }
}

extension ContentStore {
    /// The description a manifest names, with the module's translations. One
    /// that cannot be read is not offered: the original is there.
    ///
    /// `asking` false gives what is here at once: a copy of a served store asks
    /// its server for a translation not read before, and one out of reach
    /// answers only after its time limit. A reader's side shows that first,
    /// and then the whole.
    public func descriptionTexts(for manifest: AnalysisManifest, asking: Bool) throws -> DescriptionTexts {
        guard let english = try moduleDescription(for: manifest) else { return DescriptionTexts(english: nil) }
        return DescriptionTexts(english: english,
                                translations: (try? confirmedTranslations(of: manifest.module.sha256, asking: asking)) ?? [:])
    }
}
