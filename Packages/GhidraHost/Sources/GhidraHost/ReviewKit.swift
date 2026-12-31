import AgentKit
import CodeAnalysis
import Foundation

/// The review kit: what an agent on another Mac needs to review on this
/// server — the roles (`Skills/review-roles`) and the review rules
/// (`Skills/ghidra-review`, `ghidra-uefi`, `ghidra-ec`) — served by the server
/// that runs the tools the rules describe, so the two never drift apart.
///
/// Only Markdown goes out: the roles, and each rules folder's `SKILL.md` and
/// `reference/`. A file is named by its path under the skills folder
/// (`ghidra-review/reference/description.md`), and the kit's version is a
/// digest of every path and its content, so a client knows by one string
/// whether its copy is current.
public struct ReviewKit: Equatable, Sendable {
    /// The prompts: the file under `review-roles/roles/` by the prompt's name.
    /// One, the session a person starts; it starts the others as subagents.
    public static let roles: [(name: String, title: String, description: String)] = [
        ("review", "Review",
         "Start this session as the lead of this Mac's firmware reviews: it gives each module to a reviewer subagent, checks the result and reports to the person. Choose the module afterwards.")
    ]
    /// The roles a subagent is held to: it reads its own as a resource.
    static let subagentRoles = ["reviewer", "verifier"]
    static let roleFolder = "review-roles/roles"
    /// The rules every review follows, and a UEFI module's.
    static let commonRules = "ghidra-review"
    static let rulesFolders = [commonRules, "ghidra-uefi"]
    /// The rules of the other kinds of module: an EC firmware's. Served when
    /// the skills folder has them.
    static let otherRulesFolders = ["ghidra-ec"]
    /// The URI a file is offered at as an MCP resource.
    public static let resourceScheme = "byteripper://kit/"

    public struct File: Codable, Equatable, Sendable {
        public let path: String
        public let sha256: String
        public let size: Int
    }

    public struct Manifest: Codable, Equatable, Sendable {
        public let version: String
        public let files: [File]

        public init(files: [File]) {
            let sorted = files.sorted { $0.path < $1.path }
            self.files = sorted
            let lines = sorted.map { "\($0.path) \($0.sha256)\n" }.joined()
            self.version = String(SHA256Digest(data: Data(lines.utf8)).hex.prefix(16))
        }
    }

    public let manifest: Manifest
    /// Each file's text, by its path.
    public let texts: [String: String]

    public init(texts: [String: String]) {
        self.texts = texts
        manifest = Manifest(files: texts.map { path, text in
            let data = Data(text.utf8)
            return File(path: path, sha256: SHA256Digest(data: data).hex, size: data.count)
        })
    }

    // MARK: - On the server

    /// The kit a skills folder holds. A folder without the roles or the rules
    /// is no kit: the server then answers 404, and a client offers nothing.
    public static func read(skills root: URL) throws -> ReviewKit {
        var texts: [String: String] = [:]
        let manager = FileManager.default
        func add(_ relative: String) throws {
            let url = root.appendingPathComponent(relative)
            texts[relative] = try String(contentsOf: url, encoding: .utf8)
        }
        func addRules(_ folder: String) throws {
            try add("\(folder)/SKILL.md")
            let reference = root.appendingPathComponent("\(folder)/reference", isDirectory: true)
            for name in (try? manager.contentsOfDirectory(atPath: reference.path)) ?? [] where name.hasSuffix(".md") {
                try add("\(folder)/reference/\(name)")
            }
        }
        for role in roles.map(\.name) + subagentRoles { try add("\(roleFolder)/\(role).md") }
        for folder in rulesFolders { try addRules(folder) }
        for folder in otherRulesFolders
        where manager.fileExists(atPath: root.appendingPathComponent("\(folder)/SKILL.md").path) {
            try addRules(folder)
        }
        return ReviewKit(texts: texts)
    }

    /// The skills folder resolved when the server starts, in order:
    /// `$BYTERIPPER_SKILLS`, `skills/` beside the binary's folder (the
    /// distribution's layout), and the checkout this package was built from.
    public static func resolvedSkills() -> URL {
        if let named = ProcessInfo.processInfo.environment["BYTERIPPER_SKILLS"], !named.isEmpty {
            return URL(fileURLWithPath: named, isDirectory: true)
        }
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let beside = executable.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("skills", isDirectory: true)
            if FileManager.default.fileExists(atPath: beside.appendingPathComponent("\(roleFolder)/review.md").path) {
                return beside
            }
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // GhidraHost
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // GhidraHost package
            .deletingLastPathComponent()   // Packages
            .deletingLastPathComponent()   // the repository
            .appendingPathComponent("Skills", isDirectory: true)
    }

    // MARK: - As an agent sees it

    /// The prompts this kit can give: none from a server older than the role,
    /// whose kit has the roles of two sessions.
    public var prompts: [AgentPrompt] {
        Self.roles.filter { texts["\(Self.roleFolder)/\($0.name).md"] != nil }
            .map { AgentPrompt(name: $0.name, title: $0.title, description: $0.description) }
    }

    /// A role's text for this Mac: `{{mac}}` is the Mac's name, so the agents
    /// of different Macs are told apart on the server's console.
    public func prompt(named name: String, mac: String) -> AgentPromptText? {
        guard let role = Self.roles.first(where: { $0.name == name }),
              let text = texts["\(Self.roleFolder)/\(name).md"] else { return nil }
        return AgentPromptText(description: role.description, text: Self.given(text, at: "\(Self.roleFolder)/\(name).md", mac: mac))
    }

    /// A file's text as an agent on this Mac is given it: with the Mac's name,
    /// and the lead's role with the rules' tool, which a server from before
    /// the tool does not name.
    private static func given(_ text: String, at path: String, mac: String) -> String {
        var text = text.replacingOccurrences(of: "{{mac}}", with: mac)
        if path == "\(roleFolder)/review.md", !text.contains(rulesTool) { text += toolNote }
        return text
    }

    /// The tool that reads the kit (`ReviewKitContent.rulesTool`).
    public static let rulesTool = "ghidra_review_rules"

    private static let toolNote = """


        ## Subagents and the rules

        A subagent may have no tool that reads MCP resources. The tool
        `\(rulesTool)` of `byteripper` gives the same texts: `path` is the
        address after `byteripper://kit/`, and `next` goes back as `after` until it
        is null. Name it in every brief, a reviewer's and a checker's, beside the
        full addresses. A subagent that reads the rules with it has read them.

        """

    /// Every file of the kit, as an MCP resource: the rules, and the roles —
    /// a subagent reads its own, and the lead its own again after its context
    /// was compacted.
    public func resources(mac: String) -> [AgentResource] {
        manifest.files.map { file in
            AgentResource(uri: Self.resourceScheme + file.path, name: (file.path as NSString).lastPathComponent,
                          title: file.path, description: Self.describe(file.path),
                          size: texts[file.path].map { Self.given($0, at: file.path, mac: mac).utf8.count } ?? file.size)
        }
    }

    public func resource(uri: String, mac: String) -> AgentResourceText? {
        guard uri.hasPrefix(Self.resourceScheme) else { return nil }
        let path = String(uri.dropFirst(Self.resourceScheme.count))
        guard let text = texts[path] else { return nil }
        return AgentResourceText(uri: uri, text: Self.given(text, at: path, mac: mac))
    }

    private static func describe(_ path: String) -> String {
        switch path {
        case "\(commonRules)/SKILL.md":
            return "The rules every review follows, whatever the module. Read first."
        case "ghidra-uefi/SKILL.md":
            return "The rules of a UEFI module (a PE32 or TE image). Read once such a module is chosen, after the common rules."
        case "ghidra-ec/SKILL.md":
            return "The rules of an embedded controller's firmware (kind EC). Read once such a module is chosen, after the common rules."
        case "\(roleFolder)/review.md": return "The lead session's role."
        case "\(roleFolder)/reviewer.md": return "What a reviewer subagent is held to."
        case "\(roleFolder)/verifier.md": return "How a review is checked and closed."
        default: break
        }
        return "Reference of the review rules: \((path as NSString).lastPathComponent)."
    }
}

/// The kit as the app keeps it: fetched from the analysis server, checked
/// file by file against the manifest, and kept on disk so a session started
/// while the server cannot be reached still has the last copy.
///
/// A fetch is tried at most once a minute; a failure leaves the copy as it
/// was. Nothing is fetched while no server is named.
public actor ReviewKitCache {
    /// Fetches the manifest and a file; nil when no analysis server is named.
    public struct Source: Sendable {
        public var manifest: @Sendable () async throws -> Data
        public var file: @Sendable (String) async throws -> Data

        public init(manifest: @escaping @Sendable () async throws -> Data,
                    file: @escaping @Sendable (String) async throws -> Data) {
            self.manifest = manifest
            self.file = file
        }
    }

    private let folder: URL
    private let source: @Sendable () async -> Source?
    private let interval: TimeInterval
    private var kit: ReviewKit?
    private var lastTry: Date?

    public init(folder: URL, interval: TimeInterval = 60, source: @escaping @Sendable () async -> Source?) {
        self.folder = folder
        self.interval = interval
        self.source = source
    }

    /// The kit to serve now: fetched again when it is time, otherwise the
    /// copy in memory or on disk. Nil when no server is named — a kit kept
    /// from an earlier server would describe tools that are not there.
    public func current(now: Date = Date(), force: Bool = false) async -> ReviewKit? {
        guard let source = await source() else {
            fetched = nil
            return nil
        }
        if kit == nil { kit = load() }
        if force || (lastTry.map({ now.timeIntervalSince($0) >= interval }) ?? true) {
            lastTry = now
            do {
                kit = try await fetch(source)
                fetched = true
            } catch {
                fetched = false
            }
        }
        return kit
    }

    /// Whether the last fetch reached the server and took its kit: false when
    /// it could not be reached or refused — a token without `ghidra.use` —
    /// and the copy served is the last one kept; nil before any fetch.
    public private(set) var fetched: Bool?

    private func fetch(_ source: Source) async throws -> ReviewKit {
        let manifest = try JSONDecoder().decode(ReviewKit.Manifest.self, from: try await source.manifest())
        if let kit, kit.manifest.version == manifest.version { return kit }
        var texts: [String: String] = [:]
        for file in manifest.files {
            guard Self.safe(file.path) else { throw GhidraHostError(.refused, "\(file.path): not a path of the kit") }
            let reused = kit?.manifest.files.first { $0.path == file.path && $0.sha256 == file.sha256 }
                .flatMap { kit?.texts[$0.path] }
            let data: Data
            if let reused { data = Data(reused.utf8) } else { data = try await source.file(file.path) }
            guard SHA256Digest(data: data).hex == file.sha256, let text = String(data: data, encoding: .utf8) else {
                throw GhidraHostError(.refused, "\(file.path): the kit's file does not match its manifest")
            }
            texts[file.path] = text
        }
        let fetched = ReviewKit(texts: texts)
        guard fetched.manifest == manifest else { throw GhidraHostError(.refused, "the kit does not match its manifest") }
        try save(fetched)
        return fetched
    }

    /// A relative path of Markdown, with no way out of the folder.
    static func safe(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && path.hasSuffix(".md")
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0 == "." || $0.isEmpty }
    }

    private var manifestFile: URL { folder.appendingPathComponent("manifest.json") }

    private func save(_ kit: ReviewKit) throws {
        let manager = FileManager.default
        let staged = folder.deletingLastPathComponent()
            .appendingPathComponent(".\(folder.lastPathComponent)-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staged, withIntermediateDirectories: true)
        for (path, text) in kit.texts {
            let url = staged.appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(kit.manifest).write(to: staged.appendingPathComponent("manifest.json"))
        // Aside and not `replaceItemAt`, which refuses a folder on Linux. Cut
        // short between the two moves, the cache is empty and is fetched again.
        let old = staged.appendingPathExtension("old")
        if manager.fileExists(atPath: folder.path) { try manager.moveItem(at: folder, to: old) }
        try manager.moveItem(at: staged, to: folder)
        try? manager.removeItem(at: old)
    }

    private func load() -> ReviewKit? {
        guard let data = try? Data(contentsOf: manifestFile),
              let manifest = try? JSONDecoder().decode(ReviewKit.Manifest.self, from: data) else { return nil }
        var texts: [String: String] = [:]
        for file in manifest.files where Self.safe(file.path) {
            guard let text = try? String(contentsOf: folder.appendingPathComponent(file.path), encoding: .utf8) else { return nil }
            texts[file.path] = text
        }
        let kit = ReviewKit(texts: texts)
        return kit.manifest == manifest ? kit : nil
    }
}

/// The kit as an MCP server's prompts and resources: the lead's role for this
/// Mac as a prompt, the subagents' roles and the rules as resources, of the server the app is connected to.
public struct ReviewKitContent: AgentContent {
    private let cache: ReviewKitCache
    private let mac: @Sendable () async -> String

    public init(cache: ReviewKitCache, mac: @escaping @Sendable () async -> String) {
        self.cache = cache
        self.mac = mac
    }

    public func prompts() async -> [AgentPrompt] {
        await cache.current()?.prompts ?? []
    }

    public func prompt(named name: String, arguments: [String: String]) async throws -> AgentPromptText {
        guard let kit = await cache.current() else { throw AgentToolError(Self.noKit) }
        guard let text = kit.prompt(named: name, mac: await mac()) else {
            let names = kit.prompts.map(\.name)
            throw AgentToolError("No prompt named \(name). " + (names.isEmpty
                ? "The analysis server is older than this ByteRipper and offers none it can use: update the server."
                : "The analysis server's kit has: " + names.joined(separator: ", ") + "."))
        }
        return text
    }

    public func resources() async -> [AgentResource] {
        guard let kit = await cache.current() else { return [] }
        return kit.resources(mac: await mac())
    }

    public func resource(uri: String) async throws -> AgentResourceText {
        guard let kit = await cache.current() else { throw AgentToolError(Self.noKit) }
        guard let text = kit.resource(uri: uri, mac: await mac()) else {
            throw AgentToolError("No resource \(uri). resources/list names the review kit's files.")
        }
        return text
    }

    // MARK: - Through a tool

    /// The kit for an agent that cannot read resources, as a subagent of Claude
    /// Code cannot (`Design/TOOL_CONTRACTS.md` §9.7).
    public func rulesTool() -> AgentTool {
        AgentTool(
            name: ReviewKit.rulesTool,
            title: "Read the review rules",
            description: """
                Reads the rules and roles of a review in Ghidra: the same texts as the resources at \
                `\(ReviewKit.resourceScheme)…`, for an agent that has no tool to read MCP resources, as a \
                subagent often has not. A reviewer reads its role and the rules before its first call on the module: \
                `review-roles/roles/reviewer.md`, `ghidra-review/SKILL.md`, \
                `ghidra-review/reference/description.md`, then the rules of the module's kind, \
                `ghidra-uefi/SKILL.md` or `ghidra-ec/SKILL.md`. Without `path` it lists every file. A long \
                file comes in pages: pass `next` back as `after`, with the same `path`, until it is null; \
                a file read in part is not read. Changes nothing and needs no module.
                """,
            inputSchema: AgentSchema.object([
                "path": AgentSchema.string("A file of the list, e.g. \"ghidra-review/SKILL.md\", or its whole address."),
                "after": AgentSchema.string("The `next` of the page before.")
            ]),
            annotations: .readOnly
        ) { call in
            let path = try call.arguments.optionalString("path"), after = try call.arguments.optionalString("after")
            guard let kit = await cache.current() else { throw AgentToolError(Self.noKit) }
            let mac = await mac()
            guard let path else {
                guard after == nil else { throw AgentToolError("`after` goes with the `path` it was given for.") }
                return .json(["kit": .string(kit.manifest.version),
                              "files": .array(kit.resources(mac: mac).map { file in
                                  ["path": .string(String(file.uri.dropFirst(ReviewKit.resourceScheme.count))),
                                   "description": .string(file.description ?? ""), "size": .count(file.size ?? 0)]
                              })])
            }
            let name = path.hasPrefix(ReviewKit.resourceScheme) ? String(path.dropFirst(ReviewKit.resourceScheme.count)) : path
            guard let text = kit.resource(uri: ReviewKit.resourceScheme + name, mac: mac)?.text else {
                throw AgentToolError("The review kit has no \(name). Without `path` this tool lists its files.")
            }
            return .json(try Self.page(of: text, name: name, version: kit.manifest.version, after: after))
        }
    }

    static let pageBytes = 24_000

    /// Whole lines from where `after` says, up to `pageBytes`.
    static func page(of text: String, name: String, version: String, after: String?) throws -> JSONValue {
        // The cursor holds for this file of this kit alone.
        let bound = ":" + String(SHA256Digest(data: Data("\(version) \(name)".utf8)).hex.prefix(16))
        let bytes = Array(text.utf8), newline = UInt8(ascii: "\n")
        var first = 0
        if let after {
            // A page starts where a line does.
            guard after.hasSuffix(bound), let place = Int(after.dropLast(bound.count)),
                  bytes.indices.contains(place), place > 0, bytes[place - 1] == newline else {
                throw AgentToolError("`after` is no `next` of this text: it is another file's, or the rules have changed "
                    + "since. Read \(name) again from the start, without `after`.")
            }
            first = place
        }
        var end = bytes.count
        if end - first > pageBytes {
            let within = bytes[first..<first + pageBytes].lastIndex(of: newline)
            end = (within ?? bytes[first...].firstIndex(of: newline)).map { $0 + 1 } ?? end
        }
        return ["path": .string(name), "kit": .string(version), "text": .string(String(decoding: bytes[first..<end], as: UTF8.self)),
                "next": end < bytes.count ? .string("\(end)\(bound)") : .null]
    }

    static let noKit = "The review kit comes from the analysis server, and Settings ▸ Code Analysis names none, "
        + "or it has not been reached yet, or the account's level there gives no review."
}
