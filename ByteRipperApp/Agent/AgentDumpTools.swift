import Cocoa
import Analytics
import AgentKit
import ByteRipperCore
import HexText
import UEFITool

/// Work across many dumps (`Design/AGENT_PLAN.md`, "Background documents and
/// surveys"): opening a file by path with no window, asking one question of a
/// folder of them, and putting one on screen.
@MainActor
final class AgentDumpTools {
    let desk: AgentDesk
    /// The server's tools by name, for `survey` to call. Set by the service
    /// once the list is built.
    var toolNamed: (String) -> AgentTool? = { _ in nil }
    /// Opens a file in a tab of its own. The app's is the key tab's "open in
    /// new tab"; a test hands its own.
    var openInNewTab: (URL) -> Void
    /// The last survey run, which the pages after its first are cut from.
    private var lastSurvey: SurveyRun?

    nonisolated static let maxSurveyFiles = 200
    nonisolated static let dumpExtensions: Set<String> = ["bin", "rom", "fd", "cap", "dump", "img", "scap"]

    init(desk: AgentDesk) {
        self.desk = desk
        openInNewTab = { [weak desk] url in
            // The agent's open, not the user's: not a `file_opened`.
            Analytics.shared.withoutRecording {
                guard let controller = desk?.keyTab() else {
                    // No dump window open — only the Annotations window, say: a
                    // dump tab is made beside it.
                    (NSApp.delegate as? AppDelegate)?.openInNewTab(url)
                    return
                }
                controller.openFilesInNewTab([url])
            }
        }
    }

    nonisolated func tools() -> [AgentTool] {
        [openDumpTool, closeDumpTool, showTool, surveyTool]
    }

    // MARK: - open_dump / close_dump

    private nonisolated var openDumpTool: AgentTool {
        AgentTool(
            name: "open_dump",
            title: "Open a dump in the background",
            description: """
                Opens a file by path without putting it on screen, read-only, and returns its document id — \
                for the tools that take `document` (`read`, `uefi_tree`, `uefi_find`…), but not for the ones \
                that show things (`reveal`, `annotate`, panels); `show` puts it on screen. A file already open in a \
                tab answers with that tab's id. The last eight are kept parsed; older ones are closed and opened \
                again when asked for. A file changed on disk is read again and keeps its id.
                """,
            inputSchema: AgentSchema.object([
                "path": AgentSchema.string("An absolute path, or one starting with ~/.")
            ], required: ["path"]),
            annotations: AgentTool.Annotations(readOnly: true, idempotent: true)
        ) { call in
            try await self.openDump(call.arguments)
        }
    }

    private func openDump(_ arguments: AgentArguments) async throws -> AgentAnswer {
        let url = try Self.fileURL(try arguments.string("path"))
        try await Self.probe(url)
        if let place = desk.onScreenPlace(of: url) {
            return .json(["document": .string(place.id), "on_screen": true, "size": .string(place.pane.fileSize.hexNumber)])
        }
        let entry = try openBackground(url)
        return .json(["document": .string(desk.id(of: entry)), "on_screen": false,
                      "size": .string(entry.pane.fileSize.hexNumber)])
    }

    private func openBackground(_ url: URL) throws -> AgentBackgroundDocuments.Entry {
        do {
            return try desk.background.open(url)
        } catch {
            throw AgentToolError("Could not open \(url.path): \(error.localizedDescription)")
        }
    }

    private nonisolated var closeDumpTool: AgentTool {
        AgentTool(
            name: "close_dump",
            title: "Close a background dump",
            description: "Closes a document `open_dump` opened. Files open in a tab are the person's and are not closed.",
            inputSchema: AgentSchema.object([
                "document": AgentSchema.string("The background document's id.")
            ], required: ["document"]),
            annotations: AgentTool.Annotations(readOnly: false, idempotent: true)
        ) { call in
            try await self.closeDump(call.arguments)
        }
    }

    private func closeDump(_ arguments: AgentArguments) async throws -> AgentAnswer {
        let place = try resolve(arguments.string("document"))
        guard !place.isOnScreen else {
            throw AgentToolError("\(place.named) is open in a tab; only the person closes it.")
        }
        desk.background.close(place.pane)
        return .json(["closed": .string(place.id)])
    }

    // MARK: - show

    private nonisolated var showTool: AgentTool {
        AgentTool(
            name: "show",
            title: "Put a dump on screen",
            description: """
                Opens a background document in a new tab — or brings forward the tab that already has the \
                file — and shows `offset` there, selecting `length` bytes when given. Returns the on-screen \
                document's id, which replaces the background one. Never opens into a pane that holds a file. A tab is a change of context: to look inside a \
                node or a stretch of a dump that is already on screen, use `open_part`, which opens a panel \
                in the same window instead.
                """,
            inputSchema: AgentSchema.object([
                "document": AgentSchema.string("The document's id."),
                "offset": AgentSchema.offset("Where to show. Default: the start."),
                "length": AgentSchema.offset("How many bytes to select. Default 0.")
            ], required: ["document"]),
            annotations: .view
        ) { call in
            try await self.show(call.arguments)
        }
    }

    private func show(_ arguments: AgentArguments) async throws -> AgentAnswer {
        let place = try resolve(arguments.string("document"))
        let offset = try arguments.optionalOffset("offset") ?? 0
        let length = try arguments.optionalOffset("length") ?? 0
        let asked = try AgentArguments.range(at: offset, length: length)
        let onScreen: AgentDesk.Place
        var replaced: String?
        if place.isOnScreen {
            onScreen = place
        } else {
            guard let url = place.pane.document?.url else { throw AgentToolError("\(place.named) has no file.") }
            if let existing = desk.onScreenPlace(of: url) {
                onScreen = existing
            } else {
                openInNewTab(url)
                guard let opened = desk.onScreenPlace(of: url) else {
                    throw AgentToolError("ByteRipper could not open \(url.lastPathComponent) in a tab.")
                }
                onScreen = opened
            }
            replaced = place.id
            desk.background.close(place.pane)
        }
        let size = onScreen.pane.fileSize
        guard offset <= size else {
            throw AgentToolError("Offset \(offset.hexNumber) is past the end of \(onScreen.id).")
        }
        let end = min(asked.upperBound, size)
        let controller = try onScreen.onScreen()
        desk.bringForward(onScreen)
        controller.recordJump(in: onScreen.pane)
        controller.revealForTool(offset..<end, in: onScreen.pane, select: end > offset)
        var answer: [String: JSONValue] = ["document": .string(onScreen.id), "shown": AgentHostTools.range(offset..<end)]
        if let replaced { answer["replaces"] = .string(replaced) }
        return .json(.object(answer))
    }

    // MARK: - survey

    private nonisolated var surveyTool: AgentTool {
        AgentTool(
            name: "survey",
            title: "Ask one question of many dumps",
            description: """
                Runs one tool that reads and takes `document` (`uefi_find`, `uefi_node`, `uefi_at`, `read`…; \
                never one that changes something) on every \
                file in `folder` (or in `paths`), opening each in the background, and returns the answers \
                grouped by the value at `group_by` — a dotted path into the tool's answer, e.g. "total", \
                "matches.0.start", "values.0", "chain.-1.name" (a negative index counts from the end). Each \
                group: the value, how many files gave it, and up to ten of the files; the largest groups \
                first. A file is named by its path from `root` — the `folder`, or the folder all the `paths` \
                share — so files of one name in different subfolders are told apart, and `root` joined to the \
                name is the path to open. Files a tool refused are listed under `failed`. Takes a while on many large images; \
                reports progress. At most \(Self.maxSurveyFiles) files. Pages: `limit` is the most groups on \
                one page, a ceiling — a page also stops before the answer passes the size bound and then says \
                `truncated: "size"`; pass `next` back as `after`, with the same other arguments, until it is \
                null. The next page is answered from the same run, not a new one. A group whose value is too \
                large alone gives it as the start of its JSON text, marked `truncated: "item"`.
                """,
            inputSchema: AgentSchema.object([
                "folder": AgentSchema.string("A folder of dumps: files ending in .bin, .rom, .fd, .cap, .dump, .img, .scap."),
                "recursive": AgentSchema.boolean("Look in subfolders too. Default false."),
                "paths": AgentSchema.strings("Files to survey, instead of a folder."),
                "tool": AgentSchema.string("The tool to run on each file."),
                "arguments": ["type": "object", "description": "The tool's arguments, without `document`."],
                "group_by": AgentSchema.string("Where in the answer the value to group by is. Default: the whole answer."),
                "limit": AgentSchema.limit(default: 20, maximum: 100),
                "after": AgentSchema.after
            ], required: ["tool"]),
            annotations: .readOnly
        ) { call in
            try await self.survey(call)
        }
    }

    private func survey(_ call: AgentCall) async throws -> AgentAnswer {
        let arguments = call.arguments
        let toolName = try arguments.string("tool")
        guard let tool = toolNamed(toolName),
              tool.inputSchema["properties"]?["document"] != nil, toolName != "survey" else {
            throw AgentToolError("`\(toolName)` is not a tool that answers about one document.")
        }
        // `survey` is a read: an edit, a tab put on screen or a file closed
        // over a folder of dumps would be done under a read's name.
        guard tool.annotations.readOnly else {
            throw AgentToolError("`\(toolName)` changes something; `survey` runs only tools that read.")
        }
        let toolArguments = arguments["arguments"]?.objectValue ?? [:]
        if arguments["arguments"] != nil, arguments["arguments"]?.objectValue == nil {
            throw AgentToolError("Argument `arguments` must be an object.")
        }
        let path = try arguments.optionalString("group_by").map(Self.parsePath)
        let limit = try arguments.limit(default: 20, maximum: 100)
        // A page after the first is answered from the run that made the first:
        // running every file again would take as long and could answer
        // differently.
        var question = arguments.values
        question["after"] = nil
        question["limit"] = nil
        let key = JSONValue.object(question).jsonText
        let run: SurveyRun
        if arguments.has("after") {
            // Never run again for a page: a cursor of another question, or of
            // a run since replaced, is refused at once.
            guard let last = lastSurvey, last.key == key else {
                throw AgentToolError("That page is of another survey; ask again without `after`.")
            }
            run = last
        } else {
            run = try await surveyRun(call, key: key, tool: tool, toolName: toolName, toolArguments: toolArguments,
                                      path: path)
            lastSurvey = run
        }
        let paging = try AgentPage(arguments, fingerprint: run.fingerprint,
                                   changed: "That page is of another survey; ask again without `after`.")
        var envelope: [String: JSONValue] = ["root": .string(run.root), "files": .count(run.files),
                                             "groups_total": .count(run.groups.count)]
        if !run.failed.isEmpty { envelope["failed"] = .array(run.failed) }
        let items = run.groups.dropFirst(paging.first).prefix(limit).map { group -> JSONValue in
            ["value": group.value, "count": .count(group.files.count),
             "files": .array(group.files.prefix(10).map { .string($0) })]
        }
        return .json(try paging.answer(envelope, key: "groups", items: Array(items), total: run.groups.count,
                                       bound: arguments.answerBound) { item in
            guard case .object(var members) = item, let value = members["value"] else { return nil }
            members["value"] = .string(String(value.jsonText.prefix(Self.surveyValueShortened)))
            members["truncated"] = "item"
            return .object(members)
        })
    }

    /// One survey's answers, grouped: what a page of it is cut from.
    struct SurveyRun {
        var key: String
        /// The folder the files' names are paths from.
        var root: String
        var files: Int
        /// Largest first, then in the order the files gave them.
        var groups: [(value: JSONValue, files: [String])]
        var failed: [JSONValue]
        var fingerprint: String
    }

    /// How much of a value too large for one answer a group keeps, as JSON
    /// text.
    nonisolated static let surveyValueShortened = 2000

    private func surveyRun(_ call: AgentCall, key: String, tool: AgentTool, toolName: String,
                           toolArguments: [String: JSONValue], path: [String]?) async throws -> SurveyRun {
        var toolArguments = toolArguments
        let (files, folder) = try await surveyFiles(call.arguments)
        guard !files.isEmpty else { throw AgentToolError("No dump files to survey there.") }
        let (root, names) = Self.surveyNames(of: files, root: folder)

        var groups: [String: (value: JSONValue, files: [String])] = [:]
        var order: [String] = []
        var failed: [JSONValue] = []
        for (index, url) in files.enumerated() {
            try Task.checkCancellation()
            let name = names[index]
            await call.progress(Double(index), Double(files.count), name)
            do {
                let document: String
                if let place = desk.onScreenPlace(of: url) {
                    document = place.id
                } else {
                    try await Self.probe(url)
                    document = desk.id(of: try openBackground(url))
                }
                toolArguments["document"] = .string(document)
                // Not sent anywhere — only the value at `group_by` is kept —
                // so the answer is not cut to the bound.
                let answer = try await tool.run(AgentCall(tool: toolName,
                                                          arguments: AgentArguments(toolArguments, answerBound: .max)))
                let whole: JSONValue
                switch answer {
                case .json(let value): whole = value
                case .text(let text): whole = .string(text)
                }
                let value = path.map { Self.value(at: $0, in: whole) ?? .null } ?? whole
                let key = value.jsonText
                if groups[key] == nil { order.append(key) }
                groups[key, default: (value, [])].files.append(name)
            } catch let error as AgentToolError {
                if failed.count < 20 { failed.append(["file": .string(name), "error": .string(error.message)]) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if failed.count < 20 { failed.append(["file": .string(name), "error": .string("\(error)")]) }
            }
        }
        await call.progress(Double(files.count), Double(files.count), nil)

        // A stable order, so a page boundary falls in one place: the largest
        // first, a tie in the order the files first gave it.
        let sorted = order.enumerated().sorted { a, b in
            let (left, right) = (groups[a.element]!.files.count, groups[b.element]!.files.count)
            return left != right ? left > right : a.offset < b.offset
        }.map { groups[$0.element]! }
        return SurveyRun(key: key, root: root.path, files: files.count, groups: sorted, failed: failed,
                         fingerprint: AgentPage.fingerprint([key, UUID()]))
    }

    /// The files to survey, and the folder asked about — nil for `paths`.
    private func surveyFiles(_ arguments: AgentArguments) async throws -> (urls: [URL], folder: URL?) {
        var urls: [URL] = []
        var folderURL: URL?
        let paths = try arguments.strings("paths")
        if !paths.isEmpty {
            urls = try paths.map(Self.fileURL)
        } else if let folder = try arguments.optionalString("folder") {
            let root = try Self.fileURL(folder)
            folderURL = root
            let recursive = try arguments.bool("recursive", default: false)
            // Off the main actor: the first listing of a folder macOS guards
            // (Desktop, Documents, Downloads) waits in the kernel until the
            // person answers the system's question about access — and on the
            // main thread that wait is the whole app frozen.
            urls = await Task.detached(priority: .userInitiated) {
                Self.dumpFiles(in: root, recursive: recursive)
            }.value
        } else {
            throw AgentToolError("Give a `folder` or a list of `paths`.")
        }
        guard urls.count <= Self.maxSurveyFiles else {
            throw AgentToolError("\(urls.count) files; at most \(Self.maxSurveyFiles) in one survey. Narrow it with `paths`.")
        }
        return (urls, folderURL)
    }

    /// What a survey calls each file: its path from `root`, or — for a list
    /// of `paths` — from the deepest folder they all share. A file's name
    /// alone is not enough: dumps of one board are often all `bios.bin`, one
    /// to a folder.
    nonisolated static func surveyNames(of urls: [URL], root: URL?) -> (root: URL, names: [String]) {
        // Links resolved on both sides: a folder given as /tmp lists its files
        // as /private/tmp, and a prefix of one is no prefix of the other.
        let files = urls.map { $0.resolvingSymlinksInPath().pathComponents }
        var base = root.map { $0.resolvingSymlinksInPath().pathComponents }
            ?? files.first.map { Array($0.dropLast()) } ?? ["/"]
        if root == nil {
            for file in files.dropFirst() {
                let folder = file.dropLast()
                base = Array(zip(base, folder).prefix { $0 == $1 }.map(\.0))
            }
        }
        let names = zip(urls, files).map { url, file -> String in
            guard file.count > base.count, Array(file.prefix(base.count)) == base else { return url.path }
            return file.dropFirst(base.count).joined(separator: "/")
        }
        return (URL(fileURLWithPath: NSString.path(withComponents: base), isDirectory: true), names)
    }

    // MARK: - Helpers

    /// The dump files in `root`, sorted as Finder sorts them.
    nonisolated static func dumpFiles(in root: URL, recursive: Bool) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        let found: [URL]
        if recursive {
            let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                      options: [.skipsHiddenFiles])
            found = walk?.compactMap { $0 as? URL } ?? []
        } else {
            found = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys,
                                                                   options: [.skipsHiddenFiles])) ?? []
        }
        return found.filter { url in
            dumpExtensions.contains(url.pathExtension.lowercased())
                && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Opens and closes `url` off the main actor before the document reads it
    /// on it, for the same reason the folder is listed off it: a file in a
    /// folder macOS guards waits for the person's answer the first time.
    nonisolated static func probe(_ url: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            do {
                let handle = try FileHandle(forReadingFrom: url)
                try handle.close()
            } catch {
                throw AgentToolError("Could not read \(url.path): \(error.localizedDescription)")
            }
        }.value
    }

    private func resolve(_ id: String?) throws -> AgentDesk.Place {
        do {
            return try desk.place(named: id)
        } catch let error as AgentDeskError {
            throw AgentToolError(error.description)
        }
    }

    static func fileURL(_ path: String) throws -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw AgentToolError("`\(path)` is not an absolute path.") }
        return URL(fileURLWithPath: expanded).standardizedFileURL
    }

    /// `"matches.0.start"` → the steps into an answer; a number is an index,
    /// negative from the end.
    static func parsePath(_ text: String) -> [String] {
        text.split(separator: ".").map(String.init)
    }

    static func value(at path: [String], in value: JSONValue) -> JSONValue? {
        var current = value
        for step in path {
            if let index = Int(step), let items = current.arrayValue {
                let resolved = index < 0 ? items.count + index : index
                guard items.indices.contains(resolved) else { return nil }
                current = items[resolved]
            } else if let next = current[step] {
                current = next
            } else {
                return nil
            }
        }
        return current
    }
}
