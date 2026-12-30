import Foundation
import LocalizedText

/// The language a reader wants module descriptions in: one choice for every
/// module and every place that shows one — the Code panel, the catalogue's
/// card, the summary beside a module's file. Until they choose, it is the
/// app's. A module without a text in it is shown in English
/// (`DescriptionTexts.language(for:)`).
public enum DescriptionLanguage {
    /// The `UserDefaults` key of the choice.
    public static let key = "DescriptionLanguage"

    /// Posted after a choice, so a description on screen is drawn again.
    public static let didChange = Notification.Name("DescriptionLanguageDidChange")

    /// The language code wanted.
    public static var wanted: String {
        ToolPanelFont.defaults.string(forKey: key) ?? AppLanguage.current.rawValue
    }

    public static func choose(_ language: String) {
        ToolPanelFont.defaults.set(language, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// What a language is called in itself; one the app does not speak, as
    /// the system names it.
    public static func name(of language: String) -> String {
        if let known = AppLanguage(rawValue: language) { return known.ownName }
        let locale = Locale(identifier: language)
        return locale.localizedString(forLanguageCode: language)?.capitalized(with: locale) ?? language
    }
}
