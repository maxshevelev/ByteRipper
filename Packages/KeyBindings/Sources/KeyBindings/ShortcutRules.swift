/// The platform a shortcut is drawn for and checked against.
public enum ShortcutPlatform: Sendable {
    case mac
    case windows
}

/// Why a shortcut cannot be given to a command.
public enum ShortcutProblem: Equatable, Sendable {
    /// A key that types — a letter, a digit, a sign — or an arrow, pressed
    /// without primary or ⌃. It belongs to whatever has the focus: the dump
    /// takes hex digits and arrows as edits and moves, and a text field takes
    /// every one of them.
    case needsCommandModifier
    /// primary+arrow and primary+Shift+arrow move the caret in the dump to
    /// the row's ends and the file's; they are not menu commands, and a menu
    /// shortcut would take them away.
    case reservedForCaret
    /// ⌃ on Windows, which has no such key apart from Ctrl — and Ctrl is
    /// primary there.
    case unavailableOnPlatform
}

extension KeyShortcut {
    /// What stops this shortcut being given to a command, or nil.
    ///
    /// Function keys and ⌦ are allowed bare: nothing types them, and they are
    /// what HxD's Find Again (F3) and Delete (Del) are on.
    public func problem(on platform: ShortcutPlatform = .mac) -> ShortcutProblem? {
        if platform == .windows, modifiers.contains(.control) { return .unavailableOnPlatform }
        switch key {
        case .function, .forwardDelete:
            return nil
        case .character, .left, .right, .up, .down:
            guard !modifiers.isDisjoint(with: [.primary, .control]) else { return .needsCommandModifier }
            if key.isArrow, modifiers.contains(.primary), modifiers.isSubset(of: [.primary, .shift]) {
                return .reservedForCaret
            }
            return nil
        }
    }
}

/// One shortcut that more than one command is given.
public struct ShortcutConflict: Equatable, Sendable {
    public let shortcut: KeyShortcut
    /// The commands, in menu order. The first is the one that answers the
    /// keys; the others keep the shortcut only on paper, marked in the
    /// editor, until it is resolved.
    public let commands: [String]

    public var responder: String { commands[0] }
}

public enum ShortcutConflicts {
    /// Every shortcut given to more than one command, in the order its first
    /// command comes in `order`. A command missing from `order` counts after
    /// every listed one, by its identifier, so the answer never depends on a
    /// dictionary's order.
    public static func find(in bindings: [String: KeyShortcut], order: [String]) -> [ShortcutConflict] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        func precedes(_ lhs: String, _ rhs: String) -> Bool {
            switch (rank[lhs], rank[rhs]) {
            case let (l?, r?): return l < r
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return lhs < rhs
            }
        }
        var byShortcut: [KeyShortcut: [String]] = [:]
        for (command, shortcut) in bindings { byShortcut[shortcut, default: []].append(command) }
        return byShortcut
            .filter { $0.value.count > 1 }
            .map { ShortcutConflict(shortcut: $0.key, commands: $0.value.sorted(by: precedes)) }
            .sorted { precedes($0.responder, $1.responder) }
    }

    /// The bindings a menu can carry: every conflict resolved in favour of its
    /// responder, the other commands left without a shortcut.
    public static func resolved(_ bindings: [String: KeyShortcut], order: [String]) -> [String: KeyShortcut] {
        var result = bindings
        for conflict in find(in: bindings, order: order) {
            for loser in conflict.commands.dropFirst() { result[loser] = nil }
        }
        return result
    }
}
