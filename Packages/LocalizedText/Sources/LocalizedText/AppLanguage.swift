import Foundation

/// A language the app ships, or the decision to follow the Mac.
///
/// A few cases and no `Locale`: what the app has is a small closed set of
/// translations, and a language it has not been translated into is not a
/// choice a user can usefully make. The raw value is the directory and the
/// `.lproj` the words are read from, so a language and its files cannot drift
/// apart.
public enum AppLanguage: String, CaseIterable, Sendable, Equatable {
    case english = "en"
    case russian = "ru"
    case german = "de"
    case ukrainian = "uk"

    /// What the language is called **in itself** — a list of languages that
    /// names them in the language the reader is currently *not* reading is a
    /// list they have to translate before they can use it.
    public var ownName: String {
        switch self {
        case .english: return "English"
        case .russian: return "Русский"
        case .german: return "Deutsch"
        case .ukrainian: return "Українська"
        }
    }

    /// The language everything falls back to, word by word: every key exists
    /// in it, because the key *is* the English text.
    public static let fallback = AppLanguage.english
}

public extension AppLanguage {
    /// The language the app speaks to the person: English where there is no
    /// app, and no translations.
    static var current: AppLanguage { Words.source?.language ?? .fallback }
}
