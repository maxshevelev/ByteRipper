import Foundation
// What says a word in the app needs both halves: the sentence and its
// translation.
@_exported import LocalizedText

/// Which language the app speaks, and the words it says in it.
///
/// One catalogue, loaded once per language, held behind a lock because the
/// words are read from wherever a string is built — the curator's tree is
/// built off the main actor, and a panel's rows on it.
public enum Localization {
    /// Posted when the language changes. The menu bar is rebuilt from it; a
    /// view that is already on screen is not, which is why the Settings tab
    /// offers to relaunch (`Design/LOCALIZATION.md`).
    public static let didChange = Notification.Name("dev.maxik.ByteRipper.languageDidChange")

    /// Where the choice is kept. The app's own defaults, under the key the
    /// Settings tab writes.
    public static let choiceKey = "AppLanguage"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var catalogue = Catalogue.empty
    nonisolated(unsafe) private static var loaded = false

    /// The catalogues of the languages other than the app's, loaded the
    /// first time a word is asked for in one (`L(_:in:)`).
    nonisolated(unsafe) private static var otherCatalogues: [AppLanguage: Catalogue] = [:]

    /// This package's resources, found without `Bundle.module`, whose generated
    /// accessor stops the process when it cannot find them. A word is not worth
    /// that: with no bundle every key is its own correct English, and the one
    /// line on stderr says why. Beside the app's resources, beside the binary,
    /// or beside a test bundle.
    static let resources: Bundle? = {
        let name = "Localization_Localization.bundle"
        let code = Bundle(for: ResourcesToken.self)
        let places = [Bundle.main.resourceURL, Bundle.main.bundleURL, code.resourceURL, code.bundleURL,
                      code.bundleURL.deletingLastPathComponent()]
        for case let place? in places {
            if let found = Bundle(url: place.appendingPathComponent(name)) { return found }
        }
        FileHandle.standardError.write(Data("Localization: \(name) not found; speaking English\n".utf8))
        return nil
    }()
    private final class ResourcesToken {}

    /// The app's catalogue, loading it on the first word asked for.
    static var current: Catalogue {
        lock.lock()
        defer { lock.unlock() }
        if !loaded {
            catalogue = Catalogue.load(language: resolvedLanguage(), bundle: resources)
            loaded = true
        }
        return catalogue
    }

    /// The language the app speaks to the person.
    public static var appLanguage: AppLanguage { current.language }

    /// The catalogue of `language`, loaded once.
    static func catalogue(for language: AppLanguage) -> Catalogue {
        if language == appLanguage { return current }
        lock.lock()
        defer { lock.unlock() }
        if let cached = otherCatalogues[language] { return cached }
        let loaded = Catalogue.load(language: language, bundle: resources)
        otherCatalogues[language] = loaded
        return loaded
    }

    /// What the user has chosen, as stored. `.system` until they choose
    /// otherwise.
    public static var choice: LanguageChoice {
        LanguageChoice(storedValue: defaults.string(forKey: choiceKey))
    }

    /// Where the choice is read from and written to. Replaceable so a test can
    /// drive the whole resolution without touching the user's own settings —
    /// the suite runs under its own domain, and this keeps even that honest.
    nonisolated(unsafe) public static var defaults: UserDefaults = .standard

    /// What the Mac reads, asked of the system unless a test says otherwise.
    nonisolated(unsafe) public static var preferredLanguages: [String] = Locale.preferredLanguages

    public static func resolvedLanguage() -> AppLanguage {
        choice.resolve(preferred: preferredLanguages)
    }

    /// Records the user's choice and reloads the words.
    ///
    /// Everything built after this speaks the new language; everything already
    /// on screen does not, and nothing here pretends otherwise — the change is
    /// announced and the Settings tab offers the relaunch that makes it whole.
    public static func set(_ newChoice: LanguageChoice) {
        guard newChoice != choice else { return }
        defaults.set(newChoice.storedValue, forKey: choiceKey)
        reload()
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// Reads the catalogue for whatever the choice now resolves to, and gives
    /// the words to every sentence said from here on (`Words.source`). Called
    /// at launch, by `set`, and by a test that changed the inputs behind it.
    public static func reload() {
        lock.lock()
        catalogue = Catalogue.load(language: resolvedLanguage(), bundle: resources)
        loaded = true
        lock.unlock()
        Words.source = Translations()
    }

    /// Every key the catalogue of `language` holds — what the coverage script
    /// and its tests compare against the keys the code asks for.
    public static func keys(in language: AppLanguage) -> Set<String> {
        Set(Catalogue.load(language: language, bundle: resources).entries.keys)
    }
}

/// The catalogues as the sentences read them.
private struct Translations: WordSource {
    var language: AppLanguage { Localization.appLanguage }
    func word(for key: String, in language: AppLanguage) -> String? {
        Localization.catalogue(for: language).entries[key]
    }
}

/// One language's words: a flat map from the English text to the translation.
struct Catalogue: Sendable {
    let language: AppLanguage
    let entries: [String: String]

    static let empty = Catalogue(language: .fallback, entries: [:])

    /// The word for `key`, or the key itself — which is the English text, so
    /// an untranslated string reads correctly rather than reading as a key.
    func string(_ key: String) -> String {
        entries[key] ?? key
    }

    static func load(language: AppLanguage, bundle: Bundle?) -> Catalogue {
        // English is the keys themselves: shipping a file that maps every
        // string to itself would be a file nobody can ever get wrong, and
        // 1200 lines of it.
        guard language != .fallback else { return Catalogue(language: language, entries: [:]) }
        guard let url = bundle?.url(forResource: "Resources", withExtension: nil)?
            .appendingPathComponent("\(language.rawValue).lproj/Localizable.strings"),
            let text = try? String(contentsOf: url, encoding: .utf8)
        else {
            return Catalogue(language: language, entries: [:])
        }
        return Catalogue(language: language, entries: StringsFile.parse(text))
    }
}
