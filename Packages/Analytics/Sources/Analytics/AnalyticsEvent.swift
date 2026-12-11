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
    /// matches of one already found). `masked` for a search of bytes: whether
    /// the pattern has `??` in it. `smartAs` and `encoding` for Smart Search:
    /// what the text was taken as, and the encoding the first match was found
    /// in (`none` when nothing was).
    case findUsed(kind: FindKind, masked: Bool? = nil, smartAs: SmartAs? = nil, encoding: FoundEncoding? = nil)
    /// ‹ › or ⌘G stepped through the matches of the search in hand.
    case findStep(direction: StepDirection)
    /// The Find bar's results table: shown, or a row of it clicked.
    case searchResults(action: ResultsAction)
    /// Something done with the annotations by hand.
    case noteAction(action: NoteAction)
    /// How many times an agent called one tool since the last summary
    /// (`calls`), and through which client.
    case mcpToolCalls(tool: String, calls: Int, client: AgentClient)
    /// The settings in force, once a launch.
    case settingsState(SettingsState)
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
        /// A button of the window's toolbar.
        case toolbar
    }

    /// What Smart Search took its text as.
    public enum SmartAs: String, Sendable {
        case hex
        case guid
        case text
    }

    /// The encoding a search found its first match in.
    public enum FoundEncoding: String, Sendable {
        case hex
        case guid
        case ascii
        case utf8
        case utf16le
        case utf16be
        /// Nothing was found.
        case none
    }

    /// Which way a step went.
    public enum StepDirection: String, Sendable {
        case next
        case previous
    }

    /// What was done with the results table.
    public enum ResultsAction: String, Sendable {
        case shown
        case rowClicked = "row_clicked"
    }

    /// What was done with the annotations.
    public enum NoteAction: String, Sendable {
        /// An annotation made by hand.
        case add
        /// A card moved to another place in the list.
        case move
        case delete
        /// A card's place in the file shown.
        case reveal
        /// The Annotations window opened from its button or the menu.
        case windowOpened = "window_opened"
    }

    /// The MCP client an agent works through, by what it calls itself.
    public enum AgentClient: String, Sendable {
        case claudeCode = "claude-code"
        case codex
        case cursor
        case other

        /// The client a name names; anything not one of the three is
        /// `other` — the name itself is never sent.
        public init(clientName: String?) {
            let name = clientName?.lowercased() ?? ""
            if name.contains("claude-code") || name.contains("claude code") {
                self = .claudeCode
            } else if name.contains("codex") {
                self = .codex
            } else if name.contains("cursor") {
                self = .cursor
            } else {
                self = .other
            }
        }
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
        case .findStep: return "find_step"
        case .searchResults: return "search_results"
        case .noteAction: return "note_action"
        case .mcpToolCalls: return "mcp_tool_calls"
        case .settingsState: return "settings_state"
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
        case .findUsed(let kind, let masked, let smartAs, let encoding):
            var result: [String: AnalyticsValue] = ["kind": .string(kind.rawValue)]
            if let masked { result["masked"] = .bool(masked) }
            if let smartAs { result["smart_as"] = .string(smartAs.rawValue) }
            if let encoding { result["encoding"] = .string(encoding.rawValue) }
            return result
        case .findStep(let direction):
            return ["direction": .string(direction.rawValue)]
        case .searchResults(let action):
            return ["action": .string(action.rawValue)]
        case .noteAction(let action):
            return ["action": .string(action.rawValue)]
        case .mcpToolCalls(let tool, let calls, let client):
            return ["tool": .string(tool), "calls": .int(calls), "client": .string(client.rawValue)]
        case .settingsState(let state):
            return state.properties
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
        case .mcpToolCalls(let tool, let calls, _):
            return Self.isIdentifier(tool) && calls > 0
        case .fileOpened, .findUsed, .findStep, .searchResults, .noteAction, .settingsState:
            return true
        }
    }

    /// What makes a repeat of this event within `Analytics.repeatInterval`
    /// count once — a key held or tapped in a run — or nil for an event that
    /// always counts.
    var foldKey: String? {
        switch self {
        case .commandUsed(let command, _): return "command:" + command
        case .findStep(let direction): return "find_step:" + direction.rawValue
        case .searchResults(.rowClicked): return "search_results:row_clicked"
        default: return nil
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
    case int(Int)

    /// The value as a Foundation object, for a sink that sends dictionaries.
    public var object: Any {
        switch self {
        case .string(let value): return value
        case .bool(let value): return value
        case .int(let value): return value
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

/// A count as the statistics send it: the number itself up to 10, and
/// `over_10` above — fine where most users are, one bucket for the rest.
public enum CountBucket {
    public static func value(_ count: Int) -> String {
        count > 10 ? "over_10" : String(max(count, 0))
    }
}

/// The settings in force, sent once a launch (`settings_state`): flags, the
/// app's own choices, and counts as `CountBucket`s — never a path, a server's
/// address or a font's name.
public struct SettingsState: Equatable, Sendable {
    public enum Theme: String, Sendable { case system, light, dark }
    public enum Appearance: String, Sendable { case light, dark }
    public enum Layout: String, Sendable { case leftRight = "left_right", topBottom = "top_bottom" }
    public enum PatternsScope: String, Sendable { case local, shared }

    public var languageExplicit: Bool
    public var theme: Theme
    public var appearance: Appearance
    public var sessionRestore: Bool
    public var agentEnabled: Bool
    public var agentEdits: Bool
    public var agentLaunchesApp: Bool
    public var agentKeptDumps: Int
    public var reviewReadiness: Bool
    public var newMarks: Bool
    public var layout: Layout
    public var wordSize: Int
    public var warnShiftingEdits: Bool
    public var undoHistoryMiB: Int
    public var undoSteps: Int
    public var patternsScope: PatternsScope
    public var patternsCount: Int
    public var notesByPerson: Int
    public var notesByAgent: Int
    public var projectOpen: Bool

    public init(languageExplicit: Bool, theme: Theme, appearance: Appearance, sessionRestore: Bool,
                agentEnabled: Bool, agentEdits: Bool, agentLaunchesApp: Bool, agentKeptDumps: Int,
                reviewReadiness: Bool, newMarks: Bool, layout: Layout, wordSize: Int,
                warnShiftingEdits: Bool, undoHistoryMiB: Int, undoSteps: Int,
                patternsScope: PatternsScope, patternsCount: Int,
                notesByPerson: Int, notesByAgent: Int, projectOpen: Bool) {
        self.languageExplicit = languageExplicit
        self.theme = theme
        self.appearance = appearance
        self.sessionRestore = sessionRestore
        self.agentEnabled = agentEnabled
        self.agentEdits = agentEdits
        self.agentLaunchesApp = agentLaunchesApp
        self.agentKeptDumps = agentKeptDumps
        self.reviewReadiness = reviewReadiness
        self.newMarks = newMarks
        self.layout = layout
        self.wordSize = wordSize
        self.warnShiftingEdits = warnShiftingEdits
        self.undoHistoryMiB = undoHistoryMiB
        self.undoSteps = undoSteps
        self.patternsScope = patternsScope
        self.patternsCount = patternsCount
        self.notesByPerson = notesByPerson
        self.notesByAgent = notesByAgent
        self.projectOpen = projectOpen
    }

    var properties: [String: AnalyticsValue] {
        [
            "language_explicit": .bool(languageExplicit),
            "theme": .string(theme.rawValue),
            "appearance": .string(appearance.rawValue),
            "session_restore": .bool(sessionRestore),
            "agent_enabled": .bool(agentEnabled),
            "agent_edits": .bool(agentEdits),
            "agent_launches_app": .bool(agentLaunchesApp),
            "agent_kept_dumps": .int(agentKeptDumps),
            "review_readiness": .bool(reviewReadiness),
            "new_marks": .bool(newMarks),
            "layout": .string(layout.rawValue),
            "word_size": .int(wordSize),
            "warn_shifting_edits": .bool(warnShiftingEdits),
            "undo_history_mib": .int(undoHistoryMiB),
            "undo_steps": .int(undoSteps),
            "patterns_scope": .string(patternsScope.rawValue),
            "patterns_count": .string(CountBucket.value(patternsCount)),
            "notes_by_person": .string(CountBucket.value(notesByPerson)),
            "notes_by_agent": .string(CountBucket.value(notesByAgent)),
            "project_open": .bool(projectOpen),
        ]
    }
}
