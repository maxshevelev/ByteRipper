import AgentDocuments
import AgentKit
import CodeAnalysis
import DumpHost
import Foundation
import GhidraHost
import ToolModuleCore
import UEFITool

/// Every tool the server serves (`Design/SERVER_HEADLESS_PLAN.md` §7): the
/// server's own three, the UEFI Structure's queries, the code readings and —
/// with `--ghidra` — Ghidra's review tools with `ghidra_create` by a node.
///
/// What acts on a screen or edits a dump is not here at all
/// (`Design/SERVER_HEADLESS_PLAN.md` decision 7): there is no focus, no
/// panel, no `annotate`, no `reveal`, no `write`. The list is fixed while the
/// server runs.
@MainActor
public enum ServerTools {
    public static func all(documents: DocumentRegistry, store: URL, ghidra: GhidraBackend?) -> [AgentTool] {
        var tools = ServerDocuments.tools(documents)
        tools += queries.map { query in
            ToolQueryTools.tool(for: ServerToolText.query(query), documents: documents,
                                document: ServerDocuments.documentHelp)
        }
        let readings = CodeReadings(documents: documents, wording: wording, store: { store },
                                    catalogue: { .empty })
        if let ghidra {
            // The one fact the store cannot hold: a program modified after
            // the last publish. Nil when the module has no owner open.
            readings.liveState = { module in
                try await ghidra.ownerHasUnpublishedWrites(module)
            }
        }
        tools += readings.tools()
        if let ghidra {
            tools += GhidraNodeOpen.tools(backend: ghidra, documents: documents,
                                          description: ServerToolText.ghidraOpen,
                                          document: ServerDocuments.documentHelp)
        }
        return tools
    }

    /// What an agent gets whose account is at `analyse`: the base of published
    /// analyses, read, and reports about the tools with the answers to them.
    /// The dumps and Ghidra's programs, which hold unpublished work, are a
    /// review's. Named one by one: a new tool is a reader's only when it is
    /// put here.
    nonisolated static let readingNames: Set<String> = [
        "code_query", "library_registry", "guid_registry", "register_registry", "ghidra_modules",
        "ghidra_report_issue", "ghidra_issues", "ghidra_issue_confirm", "code_catalog"
    ]

    public static func reading(of tools: [AgentTool], ghidra: GhidraBackend?) -> [AgentTool] {
        tools.filter { readingNames.contains($0.name) }.map { tool in
            switch tool.name {
            case "code_query": return byModule(tool)
            case "ghidra_modules": return ghidra.map(GhidraTools.publishedModulesTool) ?? tool
            default: return tool
            }
        }
    }

    /// `code_query` with the `module` as the only way in: by a node or a
    /// document it reads the dumps, and its refusals name them.
    private static func byModule(_ tool: AgentTool) -> AgentTool {
        var properties = tool.inputSchema["properties"]?.objectValue ?? [:]
        properties["node"] = nil
        properties["document"] = nil
        properties["module"] = AgentSchema.string("The module by its bytes' SHA-256, as `ghidra_modules` lists it.")
        return AgentTool(name: tool.name, title: tool.title, description: readingQuery,
                         inputSchema: AgentSchema.object(properties, required: ["module"]),
                         annotations: tool.annotations) { call in
            _ = try call.arguments.string("module")
            return try await tool.run(call)
        }
    }

    /// How `code_query` names the module: to a review, and to a reader.
    private static let queryByNode = """
        The module is a PE32/TE image `node` of a dump — `code_modules` lists the ones with an analysis — \
        its bytes hashed to find the analysis; or a `module` SHA-256, read from the store alone.
        """
    static let readingQuery = wording.query
        .replacingOccurrences(of: queryByNode, with: "The module is a `module` SHA-256, as `ghidra_modules` lists it.")
        .replacingOccurrences(of: "notified of, as `code_modules` gives it.", with: "notified of.")

    public static let readingInstructions = """
        This server keeps the published code analyses of firmware modules, and this connection reads them: its \
        account is not at the review level. `ghidra_modules` lists the modules by name and SHA-256, `code_query` with \
        a `module` reads one — functions, C, references, strings, usages — `code_catalog` lists what was reviewed by \
        board and firmware, and `library_registry`, \
        `guid_registry` and `register_registry` read what the modules share. Addresses and sizes are hex \
        strings ("0x7F3000") both ways. A list comes in pages: pass `next` back as `after` until it is null. A tool that \
        answers wrong or fails is reported with `ghidra_report_issue`; `ghidra_issues` reads the answer, and \
        `ghidra_issue_confirm` says whether the fix works.
        """

    /// The UEFI Structure's queries the server serves, in the module's words
    /// (`ServerToolText` rewords some). `region_scan` is not among them: it is
    /// the next stage (`Design/SERVER_HEADLESS_PLAN.md` decision 15).
    static var queries: [ToolAgentQuery] {
        UEFIAgentQueries.all(catalogue: { .empty })
            + UEFIAgentChecksums.all + UEFIAgentDMI.all
            + UEFIAgentVariables.queries + UEFIAgentNodeData.all
    }

    /// `code_query` and `code_modules` in a host's words: the app's name a
    /// Code panel, which this server has not got.
    public static let wording = CodeReadings.Wording(
        query: """
            Read a module's stored code analysis. \(queryByNode) `what` picks the list (default "functions"): \
            "functions"; one function's "instructions" (paged: `limit`, then `next` as `after`, until it is null) or decompiled "c", or with `search` and no `function` the lines of "c" holding that text across the module (`matches`: function, entry, line, text; `total` lines, `functions_matched`); a function's callers and \
            callees ("references"); the instructions that "uses" an address — who calls a function, \
            jumps to a label, or reads a global or a string; "strings"; "symbols", the named data — \
            GUIDs, service tables, interfaces; or "post_codes", the values written to port 0x80 (what a \
            POST card shows), each at the call that supplies it, with the functions it passes through \
            (`via`) — `search` narrows by value — and, last, the writes whose value or port the code does \
            not say (`unresolved`). From the code index the store keeps with the analysis — no function's code is read: \
            "usages" of a `name` (a function, a global, a type, a constant, `Type.field` or `Function:local`), \
            each place a function or a node with its line and text, by kind — defined, called_by, written_by, \
            read_by, used_by — with `counts`; its "definition"; and "nodes", the module's types, tables, groups \
            of variables and peripherals as C, listed, or one node's C by `name`; a library's type names its \
            `library` (`written` when this module wrote it: its level counts for this review), `library_unnamed` \
            marks a shared type with no library named yet, `library_type` an own type withdrawn as that library's. And "description", the module's published description (Markdown), no Ghidra started: `parts`, whose `text` put together in order is the whole, each with its `section`; `sections` with their `bytes`, and the `revision` that published it. A function's `name_source` says where its name came from: DEFAULT is \
            Ghidra's FUN_ placeholder, ANALYSIS a name the UEFI pass read from the module (`name_reason` \
            says from what), IMPORTED the image's own. `review_level` is how far the review has got — full, partial, \
            decompiled, library or no_body; null in an analysis made before it was recorded — and \
            `level` lists one level; `review_levels` in the `functions` answer counts them over every match of `search`, whatever the `limit` or `level`, with `unrecorded` for a null one; \
            `signature_reason` says why the signature is what it is, and `custom_storage` that a review placed its parameters itself; \
            `review_gaps` what keeps it from full: name, plate, comments, params, locals, c (a body that did not decompile), as the last publish recorded them, so a write shows in them only at the next publish; `text: "registry"` on a row or a C says it reads as its registry entry (`text_unavailable` when its entry could not be read), and `publisher_addresses` lists names there that still carry the address of the module the entry came from; `full` is a mechanical bar on those fields, not a judgement of the function: it does not look at a comment on data, at a placeholder on a register or `HASH` (that is `temporaries`), or at whether a type is right; `temporaries` \
            the placeholder names its C still prints (uVar1, in_ECX), reported only: not a gap, and a library \
            function can hold them, so a clean row does not mean the locals are named; a library \
            function's `library_kind` whose library it is — edk2, amd (AGESA) or intel (FSP/RC) — and \
            `library_entry`, the registry entry a link reads from: `id` and `version`; null for a function of the module. `text: "registry"` says the name, signature and C are the entry's. The answer to `what: "functions"` also carries `library`: how many `links` the module holds, of each kind (`edk2`, `amd`, `intel`), how many entries hold this module's body as their source (`installed`), and how many still print a placeholder name (`with_temporaries`). \
            `live` says whether an owner has this module's program open — the `ghidra_*` tools read that program, \
            `code_query` reads the stored analysis — and, while it does, `unpublished_writes` whether the program \
            holds writes the store has not got: publish to bring them across. Addresses come twice: `entry`/`address` is \
            Ghidra's virtual address, `offset` the same byte's offset in the module, the number the hex \
            view shows (none when read by `module` alone). These are stored observations, not a live \
            disassembly; the C is Ghidra's reading of the instructions, not the source. `interfaces` is what it installs, locates and is notified of, as `code_modules` gives it. `origin` is whose code the module is, as its review set it (`ghidra_describe`'s `origin`).
            """,
        modules: """
            The PE32/TE modules of a dump that have a stored code analysis: their image `node`, name, \
            the analyses (`recipes`, newest first), how many functions the newest found, and `origin`, whose code the module is as its review set it (`category`, `confidence`, `vendor`; null while unset); `interfaces`, what the module installs, locates and is notified of as its review recorded it (`ghidra_set_interfaces`: `installs`, `locates`, `notifies`, each null while unanswered, and `unanswered`; null while it has recorded none); and `depex`, the dependency expression of the FFS file that holds the image, read from the dump (`expression`, `guids`; null where the file has none). The modules \
            are found by their bytes — the same module in another dump has the same analysis — including \
            those inside compressed sections, which are opened for it: seconds on a large image the first \
            time. Read one with `code_query`. The list comes in pages, in tree order, `total` modules in all: at most `limit` on a page, fewer when the answer would pass its size bound; pass `next` back as `after` until it is null.
            """,
        queryDocument: ServerDocuments.documentHelp,
        modulesDocument: ServerDocuments.documentHelp,
        missingNode: { named in
            "\(named) is a dump, not a module's code. Give the module's image `node` in it — "
                + "`code_modules` lists the ones with an analysis — or a `module` SHA-256."
        })

    /// What the client is told about the tools together, in `initialize` and
    /// `server/discover`. The review rules of the Ghidra skill follow when
    /// Ghidra is served, so an agent without the skill has them too.
    public static func instructions(ghidra: Bool) -> String {
        let host = """
            This server holds the firmware images its operator opened in the console; `documents` lists \
            them. There is no screen and no focus: when more than one is open, name the `document` a call \
            is about. Addresses and sizes are hex strings ("0x7F3000") both ways; ranges are half-open. \
            A list comes in pages: pass `next` back as `after` until it is null. `read` reads bytes of a \
            document's snapshot, `find_bytes` searches them — with `node`, what the UEFI tree holds there \
            and under it, compressed sections decompressed — the `uefi_` tools read a firmware image's \
            structure, `code_query` and `code_modules` read the code store. A node id belongs to the \
            document it was listed on. To the person, name a file by its `name` and a node by its \
            `label`, never by an id (d1, 0.2.5). Nothing here edits a dump or shows anything on a screen; a tool refuses an \
            argument it does not take.
            """
        return ghidra ? host + "\n\n" + GhidraTools.instructions : host
    }
}
