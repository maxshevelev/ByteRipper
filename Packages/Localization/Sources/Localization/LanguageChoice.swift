import LocalizedText

/// What the user chose in Settings: a language, or the Mac's own.
///
/// `.system` is a choice, not the absence of one — it means "follow the Mac",
/// and it keeps following it when the Mac's language changes. A bench that
/// sets its Mac to German and its tools to English is a real arrangement, and
/// so is the reverse, which is why the override exists at all.
public enum LanguageChoice: Equatable, Sendable {
    case system
    case fixed(AppLanguage)

    /// How the choice is stored. `"system"` rather than an empty string, so
    /// what is written down reads as the decision it is.
    public var storedValue: String {
        switch self {
        case .system: return "system"
        case .fixed(let language): return language.rawValue
        }
    }

    public init(storedValue: String?) {
        guard let storedValue, storedValue != "system",
              let language = AppLanguage(rawValue: storedValue)
        else {
            self = .system
            return
        }
        self = .fixed(language)
    }

    /// The language this choice comes out as, given what the Mac reads.
    ///
    /// The Mac's list is asked in order, and a regional name matches the plain
    /// language behind it: `de-AT` is German, because the region says nothing
    /// about which of three translations to show. A Mac set to a language the
    /// app does not have falls back to English rather than to its own first
    /// choice.
    public func resolve(preferred languages: [String]) -> AppLanguage {
        switch self {
        case .fixed(let language):
            return language
        case .system:
            for wanted in languages {
                if let exact = AppLanguage(rawValue: wanted) { return exact }
                let plain = String(wanted.prefix(while: { $0 != "-" && $0 != "_" }))
                if let language = AppLanguage(rawValue: plain) { return language }
            }
            return .fallback
        }
    }
}
