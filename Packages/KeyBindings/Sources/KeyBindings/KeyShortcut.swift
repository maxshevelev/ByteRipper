/// The modifiers of a shortcut.
///
/// `primary` is the modifier the platform's own commands are made with —
/// Command on a Mac, Ctrl on Windows — so that "Paste is primary+V" is one
/// fact on both. `control` is the Mac's ⌃, a modifier of its own there; on
/// Windows it has no key to stand for, and a shortcut that needs it is
/// reported unavailable (`problem(on:)`).
public struct KeyModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let primary = KeyModifiers(rawValue: 1 << 0)
    public static let shift = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let control = KeyModifiers(rawValue: 1 << 3)

    /// Every modifier with its name in the stored form, in the order the Mac
    /// draws them (⌃⌥⇧⌘) — which is also the order they are written in.
    static let named: [(KeyModifiers, String)] = [
        (.control, "control"), (.option, "option"), (.shift, "shift"), (.primary, "primary"),
    ]
}

/// The key of a shortcut, without its modifiers.
public enum Key: Hashable, Sendable {
    /// A key that types a character. The character is the one the key types
    /// with Shift applied where Shift changes it — `?`, not `/` — and a
    /// lowercase letter for a letter, whose Shift is a modifier of the
    /// shortcut instead. That is how the Mac's menus spell a key, and it is
    /// what keeps ⇧⌘/ and ⌘? from being two shortcuts for one chord.
    case character(Character)
    /// F1 to F20.
    case function(Int)
    /// ⌦ on a Mac, Del on a PC keyboard.
    case forwardDelete
    case left, right, up, down

    public var isArrow: Bool {
        switch self {
        case .left, .right, .up, .down: return true
        default: return false
        }
    }
}

/// One key with its modifiers: what a menu command answers to.
public struct KeyShortcut: Hashable, Sendable, CustomStringConvertible {
    public let key: Key
    public let modifiers: KeyModifiers

    /// A shortcut in its normal form: a letter lowercase, and Shift kept only
    /// where it is not already in the character (see `Key.character`).
    public init(_ key: Key, _ modifiers: KeyModifiers = []) {
        if case .character(let character) = key {
            let lower = Character(character.lowercased())
            if character.isLetter {
                self.key = .character(lower)
                // An uppercase letter is how AppKit writes ⇧ into a key
                // equivalent ("S" for ⇧⌘S); the normal form says it outright.
                self.modifiers = character.isUppercase ? modifiers.union(.shift) : modifiers
            } else {
                self.key = key
                self.modifiers = modifiers.subtracting(.shift)
            }
        } else {
            self.key = key
            self.modifiers = modifiers
        }
    }

    // MARK: - The stored form

    /// The shortcut as it is written down: modifier names and the key, joined
    /// by `+` — `primary+shift+s`, `shift+F3`, `forward-delete`. The settings
    /// keep it in this form and the profiles are written in it, so a table of
    /// shortcuts reads the same in Swift, in a preferences file and in the
    /// web edition.
    public var storageString: String {
        let names = KeyModifiers.named.filter { modifiers.contains($0.0) }.map(\.1)
        return (names + [Self.token(for: key)]).joined(separator: "+")
    }

    public var description: String { storageString }

    /// Reads `storageString` back; nil for anything that is not one —
    /// `shift` with a character that is not a letter included: such a key
    /// is written as the character Shift makes (`primary+?`), and silently
    /// reading `shift+primary+/` as ⌘/ would be a different shortcut from the
    /// one written.
    public init?(storage: String) {
        // The key is the last component, and `+` is a key of its own spelled
        // `plus`, so splitting on `+` is unambiguous.
        let parts = storage.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let last = parts.last, let key = Self.key(for: last) else { return nil }
        var modifiers: KeyModifiers = []
        for name in parts.dropLast() {
            guard let modifier = KeyModifiers.named.first(where: { $0.1 == name })?.0,
                  !modifiers.contains(modifier) else { return nil }
            modifiers.insert(modifier)
        }
        if case .character(let character) = key, !character.isLetter, modifiers.contains(.shift) { return nil }
        self.init(key, modifiers)
    }

    private static let namedKeys: [(Key, String)] = [
        (.forwardDelete, "forward-delete"),
        (.left, "left"), (.right, "right"), (.up, "up"), (.down, "down"),
        (.character("+"), "plus"),
    ]

    private static func token(for key: Key) -> String {
        if let name = namedKeys.first(where: { $0.0 == key })?.1 { return name }
        switch key {
        case .character(let character): return String(character)
        case .function(let number): return "F\(number)"
        default: return ""
        }
    }

    private static func key(for token: String) -> Key? {
        if let key = namedKeys.first(where: { $0.1 == token })?.0 { return key }
        if token.count > 1, token.first == "F", let number = Int(token.dropFirst()),
           functionKeys.contains(number) {
            return .function(number)
        }
        guard token.count == 1, let character = token.first,
              !character.isWhitespace, !character.isNewline else { return nil }
        return .character(character)
    }

    /// The function keys a shortcut may use.
    public static let functionKeys = 1...20
}
