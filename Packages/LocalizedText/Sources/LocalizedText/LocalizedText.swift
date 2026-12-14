import Foundation

/// The word for `key` in the language the app is currently speaking.
///
/// The key is the English text, so a site is localized by wrapping the literal
/// it already had:
///
///     titleLabel.stringValue = L("Drop files here")
///
/// A key with no translation yet comes back as itself, which is correct
/// English — never a blank label and never `settings.language.caption`. That
/// is the whole reason the key is the text.
public func L(_ key: String) -> String {
    Words.string(key, in: .current)
}

/// The word for `key` **in a particular context**, for the cases where one
/// English word is two words in another language.
///
///     L("Edit", context: "menu")     // Правка — the menu on the bar
///     L("Edit")                      // Изменить — the button in a form
///
/// English has one "Edit" and Russian has two, and the key is the English
/// text, so without this the two uses of the word fight over one entry and one
/// of them is wrong wherever it appears. The context is part of the key in the
/// catalogue — `"menu|Edit"` — and a language that does not need the
/// distinction simply does not write that entry: the lookup falls back to the
/// plain key, and then to the English text.
public func L(_ key: String, context: String) -> String {
    Words.string(key, context: context, in: .current)
}

/// The same, for a sentence with something in it.
///
///     L("Merge %1$@ into %2$@", piece, neighbour)
///
/// The placeholders are **positional**, and that is the whole point: a German
/// or a Russian sentence puts the subject and the object where its own grammar
/// wants them, not where English put them, and a translation that cannot
/// reorder what is poured into it is a translation that reads like a machine.
///
/// Substituted here rather than by `String(format:)`, which wants every
/// argument to be a `CVarArg` and formats an `Int` differently from a
/// `String`. What a call site passes is whatever it used to interpolate — an
/// offset, a count, a name — and interpolation is exactly what
/// `String(describing:)` does, so that is what this does. One rule, no types
/// to get right, and a migration of a few hundred sites that cannot silently
/// print `(null)`.
public func L(_ key: String, _ arguments: Any...) -> String {
    Words.format(Words.string(key, in: .current), arguments)
}

/// The word for `key` in `language`, whatever the app is speaking — for a
/// sentence meant for one reader in particular: an agent answered in English
/// while the window speaks Russian, or the undo step an agent's change leaves
/// in the person's Edit menu, in the person's language.
///
/// The one way to speak another language than the app's. There is no switch
/// that makes a stretch of work speak it: a window built while one was on
/// came out in the wrong language, and a reader of the code could not see it.
///
///     L("Update from %1$@", in: .current, name)
public func L(_ key: String, in language: AppLanguage) -> String {
    Words.string(key, in: language)
}

/// The same, with something in it.
public func L(_ key: String, in language: AppLanguage, _ arguments: Any...) -> String {
    Words.format(Words.string(key, in: language), Words.texts(of: arguments, in: language))
}

/// The same, in a context (`L(_:context:)`).
public func L(_ key: String, context: String, in language: AppLanguage) -> String {
    Words.string(key, context: context, in: language)
}

/// The sentence for `key`, not yet in any language: where the expected type is
/// `LocalizedText` — an error made off the main actor, a note handed on —
/// the sentence is put into words by whoever shows it, in that reader's
/// language. The same `L("…")` at the site, so the catalogue checks see the key.
@_disfavoredOverload
public func L(_ key: String) -> LocalizedText {
    LocalizedText(key: key, context: nil, arguments: [])
}

@_disfavoredOverload
public func L(_ key: String, context: String) -> LocalizedText {
    LocalizedText(key: key, context: context, arguments: [])
}

@_disfavoredOverload
public func L(_ key: String, _ arguments: Any...) -> LocalizedText {
    LocalizedText(key: key, context: nil, arguments: Words.pieces(of: arguments))
}

/// A sentence kept as its key and what goes into it, put into words when it is
/// shown and in the language of whoever shows it (`L(_:in:)`). `verbatim` for
/// words that have no key — a parser's own English. `Codable`, so a text kept
/// between launches is still put into words in the language of the day.
public struct LocalizedText: Hashable, Sendable, Codable, CustomStringConvertible {
    let key: String
    let context: String?
    /// What goes into it: a sentence of its own put into words in the same
    /// language as this one, anything else as it was given.
    let arguments: [LocalizedText]
    var isVerbatim = false
    /// `arguments` put one after another with `key` between them.
    var isJoin = false

    public static func verbatim(_ text: String) -> LocalizedText {
        LocalizedText(key: text, context: nil, arguments: [], isVerbatim: true)
    }

    /// `parts` one after another, `separator` between them — a list of names,
    /// each in the language the whole is shown in.
    public static func joined(_ parts: [LocalizedText], separator: String) -> LocalizedText {
        LocalizedText(key: separator, context: nil, arguments: parts, isJoin: true)
    }

    /// The sentence in `language`.
    public func text(in language: AppLanguage) -> String {
        guard !isVerbatim else { return key }
        if isJoin { return arguments.map { $0.text(in: language) }.joined(separator: key) }
        return Words.format(Words.string(key, context: context, in: language), arguments.map { $0.text(in: language) })
    }

    /// The sentence in the app's language.
    public var text: String { text(in: .current) }

    public var description: String { text }
}
