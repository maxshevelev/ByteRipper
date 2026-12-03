import Foundation

/// The custom profile: one of the shipped profiles, and the commands whose
/// shortcut differs from it.
///
/// Kept as changes rather than as a full table, so that a command a later
/// version adds — or a key a shipped profile later moves — reaches a custom
/// profile too, wherever its owner has not decided otherwise.
public struct CustomShortcuts: Equatable, Sendable {
    public var base: ShortcutProfileID
    /// A command's own shortcut; nil where its owner took the shortcut away.
    public private(set) var changes: [String: KeyShortcut?]

    public init(base: ShortcutProfileID, changes: [String: KeyShortcut?] = [:]) {
        self.base = base
        self.changes = changes
    }

    public func bindings(toolIdentifiers: [String]) -> [String: KeyShortcut] {
        var result = ShortcutCatalog.bindings(for: base, toolIdentifiers: toolIdentifiers)
        for (command, shortcut) in changes { result[command] = shortcut }
        return result
    }

    /// Gives `command` a shortcut, or none. Setting the base profile's own
    /// shortcut forgets the change, so Restore and setting the same keys by
    /// hand leave the same profile behind.
    public mutating func set(_ shortcut: KeyShortcut?, for command: String, toolIdentifiers: [String]) {
        let inherited = ShortcutCatalog.bindings(for: base, toolIdentifiers: toolIdentifiers)[command]
        if shortcut == inherited {
            changes[command] = nil
        } else {
            changes[command] = .some(shortcut)
        }
    }

    /// Puts the profile on another base and keeps what its owner set: every
    /// command keeps the shortcut it has now if it was changed, and takes the
    /// new base's otherwise. A change that the new base already makes is no
    /// longer a change and is forgotten.
    public mutating func rebase(onto profile: ShortcutProfileID, toolIdentifiers: [String]) {
        guard profile != base else { return }
        let kept = changes
        base = profile
        changes = [:]
        for (command, shortcut) in kept { set(shortcut, for: command, toolIdentifiers: toolIdentifiers) }
    }

    /// Back to the base profile's shortcut.
    public mutating func restore(_ command: String) {
        changes[command] = nil
    }

    // MARK: - The stored form

    /// JSON: `{"base":"hxd","changes":{"menu.edit.find-next":"F3","menu.edit.go-to":""}}`,
    /// an empty string being no shortcut. Sorted keys, so the same profile
    /// is the same bytes.
    public func encoded() -> Data {
        let object: [String: Any] = [
            "base": base.rawValue,
            "changes": changes.mapValues { $0?.storageString ?? "" },
        ]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    /// Reads `encoded()` back. A change that does not read — written by a
    /// later version with a key this one does not know — is dropped rather
    /// than failing the whole profile.
    public init?(encoded data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let baseName = object["base"] as? String,
              let base = ShortcutProfileID(rawValue: baseName) else { return nil }
        var changes: [String: KeyShortcut?] = [:]
        for (command, value) in object["changes"] as? [String: String] ?? [:] {
            if value.isEmpty {
                changes[command] = .some(nil)
            } else if let shortcut = KeyShortcut(storage: value) {
                changes[command] = .some(shortcut)
            }
        }
        self.init(base: base, changes: changes)
    }
}

/// Which profile the menus answer to.
public enum ShortcutChoice: Equatable, Sendable {
    case profile(ShortcutProfileID)
    case custom

    /// The stored form: a shipped profile's identifier, or `custom`.
    public var storageString: String {
        switch self {
        case .profile(let profile): return profile.rawValue
        case .custom: return "custom"
        }
    }

    public init?(storage: String) {
        if storage == "custom" {
            self = .custom
        } else if let profile = ShortcutProfileID(rawValue: storage) {
            self = .profile(profile)
        } else {
            return nil
        }
    }
}
