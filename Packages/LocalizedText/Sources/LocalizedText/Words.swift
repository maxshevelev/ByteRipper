import Foundation

/// The translations, and the language the app is in: what the app has and the
/// analysis server has not (`Localization`).
public protocol WordSource: Sendable {
    /// The language the app speaks to the person.
    var language: AppLanguage { get }
    /// The translation of `key`, nil where nobody has written one.
    func word(for key: String, in language: AppLanguage) -> String?
}

/// Puts a sentence into words.
public enum Words {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var installed: (any WordSource)?

    /// Where the translations come from. Nil, and every sentence is its key,
    /// which is correct English.
    public static var source: (any WordSource)? {
        get { lock.withLock { installed } }
        set { lock.withLock { installed = newValue } }
    }

    static func string(_ key: String, context: String? = nil, in language: AppLanguage) -> String {
        guard let source else { return key }
        return context.flatMap { source.word(for: $0 + "|" + key, in: language) }
            ?? source.word(for: key, in: language) ?? key
    }

    /// Puts `arguments` into `format` at its positional placeholders.
    ///
    /// `%1$@` takes the first, `%2$@` the second, in whatever order the
    /// sentence needs them and however many times each appears — a language
    /// that has to say the file's name twice may. `%%` is a literal percent.
    /// A placeholder with no argument behind it is left as written rather than
    /// swallowed: a visible `%3$@` in a sentence is a translator's mistake
    /// that can be seen and fixed, and a silently dropped one is not.
    public static func format(_ format: String, _ arguments: [Any]) -> String {
        guard !arguments.isEmpty else { return format }
        let texts = texts(of: arguments)
        var result = ""
        var rest = Substring(format)
        while let percent = rest.firstIndex(of: "%") {
            result += rest[rest.startIndex..<percent]
            rest = rest[rest.index(after: percent)...]
            if rest.first == "%" {
                result += "%"
                rest = rest.dropFirst()
                continue
            }
            let digits = rest.prefix(while: \.isNumber)
            guard !digits.isEmpty, rest.dropFirst(digits.count).hasPrefix("$@"),
                  let index = Int(digits), index >= 1, index <= texts.count
            else {
                result += "%"
                continue
            }
            result += texts[index - 1]
            rest = rest.dropFirst(digits.count + 2)
        }
        return result + rest
    }

    /// What each argument reads as, as interpolation would put it.
    /// `arguments` as words: a `LocalizedText` in `language`, anything else
    /// as it reads.
    static func texts(of arguments: [Any], in language: AppLanguage) -> [String] {
        arguments.map { argument -> String in
            if let text = argument as? LocalizedText { return text.text(in: language) }
            if let text = argument as? String { return text }
            if let convertible = argument as? CustomStringConvertible { return convertible.description }
            return String(describing: argument)
        }
    }

    /// `arguments` kept for a `LocalizedText`: a sentence stays a sentence,
    /// to be put into words in the language it is shown in.
    static func pieces(of arguments: [Any]) -> [LocalizedText] {
        arguments.map { argument in
            if let text = argument as? LocalizedText { return text }
            return .verbatim(texts(of: [argument], in: .english)[0])
        }
    }

    static func texts(of arguments: [Any]) -> [String] {
        arguments.map { argument -> String in
            if let text = argument as? LocalizedText { return text.text }
            if let text = argument as? String { return text }
            if let convertible = argument as? CustomStringConvertible { return convertible.description }
            return String(describing: argument)
        }
    }
}
