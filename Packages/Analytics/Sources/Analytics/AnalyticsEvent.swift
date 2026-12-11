import Foundation

/// One thing the app may report about how it is used — the whole list
/// (`Design/ANALYTICS.md`, which the web edition ports word for word).
///
/// Every value an event carries is one of the app's own identifiers or a
/// bucket. Nothing here can hold a file name, a path, a byte, an address, a
/// search text or anything else the user typed: a case that could would be a
/// breach of what the Settings caption and the help promise.
public enum AnalyticsEvent: Equatable, Sendable {
    /// A command of the menu bar was given, by its `MenuCommandID`
    /// (`menu.edit.find`), from the menu or by its key.
    case commandUsed(command: String, via: CommandRoute)
    /// A file was opened into a pane; `comparing` when both panes hold a file
    /// afterwards.
    case fileOpened(size: FileSizeBucket, comparing: Bool)
    /// A tool-module was chosen for a tab, by its identifier
    /// (`dev.maxik.tool.fit`), from the Tools menu, by its key, or from the
    /// Tools pull-down in the window's toolbar.
    case toolOpened(tool: String, via: ToolRoute)
    /// Something done inside a tool-module: `action` is the module's own name
    /// for it (`node_search`), `option` which of several (`summary`, a
    /// filter), `on` what a switch was set to.
    case toolAction(tool: String, action: String, option: String?, on: Bool?)
    /// A new search was started from the Find bar (not a step through the
    /// matches of one already found).
    case findUsed(kind: FindKind)
    /// A page of the help was shown in its window — a topic by its id
    /// (`usage-statistics`), a glossary entry as `term.<id>` — and how the
    /// user got there.
    case helpPageViewed(page: String, via: HelpRoute)
    /// A glossary entry was shown in a popover by the `?` beside a panel's
    /// detail list, by its id (`fpt`).
    case helpTermViewed(term: String)

    /// How a command reached the app.
    public enum CommandRoute: String, Sendable {
        case menu
        case key
    }

    /// How a tool was chosen.
    public enum ToolRoute: String, Sendable {
        case menu
        case key
        case toolbar
    }

    /// How a page of the help was reached.
    public enum HelpRoute: String, Sendable {
        /// A `?` in a panel, a form or a dialog.
        case button
        /// The Help menu.
        case menu
        /// A term's popover: its Open in Help, or a link in it.
        case popover
        /// The help window's contents list.
        case contents
        /// A result of the help window's search.
        case search
        /// A link in a page.
        case link
        /// Back or Forward.
        case history
    }

    /// What the Find bar was asked for — its kind, never its text.
    public enum FindKind: String, Sendable {
        /// Hex bytes, with or without a mask.
        case pattern
        /// Smart Search: text tried in the encodings the dump may hold.
        case smart
        /// Text in the code panel.
        case code
    }

    /// The event's name, as the analytics service lists it.
    public var name: String {
        switch self {
        case .commandUsed: return "command_used"
        case .fileOpened: return "file_opened"
        case .toolOpened: return "tool_opened"
        case .toolAction: return "tool_action"
        case .findUsed: return "find_used"
        case .helpPageViewed: return "help_page_viewed"
        case .helpTermViewed: return "help_term_viewed"
        }
    }

    /// The event's properties.
    public var properties: [String: AnalyticsValue] {
        switch self {
        case .commandUsed(let command, let via):
            return ["command": .string(command), "via": .string(via.rawValue)]
        case .fileOpened(let size, let comparing):
            return ["size": .string(size.rawValue), "comparing": .bool(comparing)]
        case .toolOpened(let tool, let via):
            return ["tool": .string(tool), "via": .string(via.rawValue)]
        case .toolAction(let tool, let action, let option, let on):
            var result: [String: AnalyticsValue] = ["tool": .string(tool), "action": .string(action)]
            if let option { result["option"] = .string(option) }
            if let on { result["on"] = .bool(on) }
            return result
        case .findUsed(let kind):
            return ["kind": .string(kind.rawValue)]
        case .helpPageViewed(let page, let via):
            return ["page": .string(page), "via": .string(via.rawValue)]
        case .helpTermViewed(let term):
            return ["term": .string(term)]
        }
    }

    /// Whether the event may be sent: the identifiers it carries look like the
    /// app's own. A guard against a caller passing something else — a title, a
    /// path — in the place of an identifier; such an event is dropped.
    public var isWellFormed: Bool {
        switch self {
        case .commandUsed(let command, _):
            return command.hasPrefix("menu.") && Self.isIdentifier(command)
        case .toolOpened(let tool, _):
            return Self.isIdentifier(tool)
        case .toolAction(let tool, let action, let option, _):
            return Self.isIdentifier(tool) && Self.isIdentifier(action) && option.map(Self.isIdentifier) ?? true
        case .helpPageViewed(let page, _):
            return Self.isIdentifier(page)
        case .helpTermViewed(let term):
            return Self.isIdentifier(term)
        case .fileOpened, .findUsed:
            return true
        }
    }

    /// Lower-case ASCII letters, digits, `.`, `-` and `_`, at most 64.
    static func isIdentifier(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= 64 else { return false }
        return text.utf8.allSatisfy { byte in
            (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39)
                || byte == 0x2E || byte == 0x2D || byte == 0x5F
        }
    }
}

/// A property value: a string or a flag — what any analytics service takes,
/// and nothing richer.
public enum AnalyticsValue: Equatable, Sendable {
    case string(String)
    case bool(Bool)

    /// The value as a Foundation object, for a sink that sends dictionaries.
    public var object: Any {
        switch self {
        case .string(let value): return value
        case .bool(let value): return value
        }
    }
}

/// The size of an opened file, by the sizes flash chips come in: an EC or a
/// small SPI chip, then 4, 8, 16 and 32 MiB BIOS chips, then anything larger.
/// A bound is inclusive, so a 16 MiB dump is `upTo16MB`.
public enum FileSizeBucket: String, Sendable, CaseIterable {
    case upTo1MB = "up_to_1mb"
    case upTo4MB = "up_to_4mb"
    case upTo8MB = "up_to_8mb"
    case upTo16MB = "up_to_16mb"
    case upTo32MB = "up_to_32mb"
    case over32MB = "over_32mb"

    public init(bytes: UInt64) {
        let mib: UInt64 = 1024 * 1024
        switch bytes {
        case ...mib: self = .upTo1MB
        case ...(4 * mib): self = .upTo4MB
        case ...(8 * mib): self = .upTo8MB
        case ...(16 * mib): self = .upTo16MB
        case ...(32 * mib): self = .upTo32MB
        default: self = .over32MB
        }
    }
}
