import AgentKit
import CodeAnalysis
import Foundation

/// The agent's tools for a review in Ghidra (`Design/SERVER_PLAN.md` §6.4):
/// the same list on the server's `/mcp` and on the app's own MCP server, over
/// whichever `GhidraBackend` the host has. An agent takes a module into work
/// with `ghidra_take` and gives it back with `ghidra_done`; the owner's own
/// lease token stays inside the host.
///
/// Names, descriptions and schemas are read by a model and stay in English.
public enum GhidraTools {
    /// How a module is first opened: by its bytes sent with the call (the
    /// server alone), or by a node of a dump open in the app, which reads the
    /// bytes itself and replaces this tool.
    public static func tools(backend: GhidraBackend, includeOpenByImage: Bool = true) -> [AgentTool] {
        var tools = [modulesTool(backend), openTool(backend, byImage: includeOpenByImage)]
        tools += readTools(backend)
        tools += writeTools(backend)
        tools += libraryTools(backend)
        tools += [publishTool(backend), takeTool(backend), doneTool(backend), forgetTool(backend)]
        tools.append(reportIssueTool(backend))
        tools.append(issuesTool(backend))
        tools.append(confirmIssueTool(backend))
        tools += ticketTools(backend)
        tools += translationTools(backend)
        tools += typeProposalTools(backend)
        tools.append(guidAddTool(backend))
        tools += catalogTools(backend)
        // Compact by default, `verbose` for the owner's answer as it is.
        return tools.map { compacted($0) }
    }

    /// A report about a tool, for whoever maintains them: kept on the
    /// analysis server, listed on its console.
    static func reportIssueTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_report_issue",
            title: "Report a problem with a tool",
            description: """
                Reports a problem with one of these tools to the people who maintain them: a call that \
                answered wrong, refused what it should take, or failed. The analysis server keeps the report \
                with who sent it, and its console lists it; nothing is changed in any module, and nobody \
                answers here. Give the `tool`, the `arguments` as you sent them (JSON text), the `answer` that \
                came back (cut to what shows the problem), and what you `expected` instead; `module` when the \
                call was about one, and a `note` for what you tried around it. Report once per problem, \
                not per call, and go on with the review: a report does not wait for a fix. Leave out serial \
                numbers, keys and personal paths. Answers the kept report, with its `id`; \
                `ghidra_issues` reads where it stands and the answer.
                """,
            inputSchema: AgentSchema.object([
                "tool": AgentSchema.string("The tool that showed the problem, e.g. \"ghidra_rename_variable\"."),
                "arguments": AgentSchema.string("The arguments as sent, as JSON text."),
                "answer": AgentSchema.string("What came back, or the part of it that shows the problem."),
                "expected": AgentSchema.string("What should have happened instead."),
                "module": moduleProperty,
                "note": AgentSchema.string("What else was tried, or how the problem shows.")
            ], required: ["tool", "expected"]),
            annotations: .init(readOnly: false, destructive: false, idempotent: false)
        ) { call in
            let arguments = call.arguments
            let report = IssueBook.Report(tool: try arguments.string("tool"),
                                          arguments: try arguments.optionalString("arguments"),
                                          answer: try arguments.optionalString("answer"),
                                          expected: try arguments.string("expected"),
                                          module: try arguments.optionalString("module"),
                                          note: try arguments.optionalString("note"))
            return try await answer { try await backend.reportIssue(report) }
        }
    }

    /// The reporter's own reports and their answers.
    static func issuesTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_issues",
            title: "Read your reports and their answers",
            description: """
                The reports this connection's token sent with `ghidra_report_issue` — on the app, every \
                session of this Mac shares one — newest first, open and closed. Each has its `status` and \
                its `history`, every step with who took it, when, a note and, for an install, the build: \
                `new`, `investigating`, `waiting_for_data` (the maintainers need more from you: the note \
                says what — send it with a new `ghidra_report_issue` naming this id), `fixing`, `testing`, \
                `awaiting_go`, `awaiting_window`, `deployed`, `awaiting_confirmation`, `resolved`, \
                `no_change`. An answered one carries `resolved`: who answered, when, and in `note` what was \
                fixed and in which build, or why nothing changes and what to do instead. Read it before \
                reporting a problem again: a problem already reported, or already answered, is not \
                reported twice. At `awaiting_confirmation`, do what the answer says — call again on the \
                fixed build, read the field the answer names — and say with `ghidra_issue_confirm` whether \
                it works; tell the person. `status: ["awaiting_confirmation"]` lists what waits for you, and \
                `awaiting_confirmation` in every answer counts it. A page is cut by its size too: pass `next` \
                back as `after` until it is null. `texts_left_out` marks a report too large for an answer: the \
                texts you sent are not repeated, its status and history are whole.
                """,
            inputSchema: AgentSchema.object([
                "status": AgentSchema.strings("Only the reports at these statuses."),
                "id": AgentSchema.string("One report, whatever its status."),
                "brief": AgentSchema.boolean("Without the reports' texts: id, time, tool, module, status and the last note."),
                "after": AgentSchema.string("The `next` of the page before."),
                "limit": AgentSchema.integer("How many reports a page has, newest first. Default 50, at most 200.")
            ], required: []),
            annotations: .init(readOnly: true, destructive: false, idempotent: true)
        ) { call in
            let arguments = call.arguments
            let limit = arguments["limit"] == nil ? 50 : Int(clamping: try arguments.integer("limit"))
            let names = arguments["status"] == nil ? [] : try arguments.strings("status")
            let id = arguments["id"] == nil ? nil : try arguments.recordID("id")
            let after = arguments["after"] == nil ? nil : try arguments.recordID("after")
            let brief = try arguments.bool("brief", default: false)
            return try await answer {
                try await backend.myIssues(.init(statuses: try IssueBook.Query.statuses(names), id: id, after: after,
                                                 limit: limit, brief: brief))
            }
        }
    }

    /// `data` with `reports_to_confirm`, how many of the caller's reports wait
    /// for its answer (§9.6). As it is where none does, or where the number
    /// does not come: an older server answers a bare list.
    static func withReportsToConfirm(_ data: Data, _ backend: GhidraBackend) async -> Data {
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let mine = try? await backend.myIssues(.init(statuses: [.awaitingConfirmation], limit: 1, brief: true)),
              let count = ((try? JSONSerialization.jsonObject(with: mine)) as? [String: Any])?["awaiting_confirmation"] as? Int,
              count > 0 else { return data }
        object["reports_to_confirm"] = count
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? data
    }

    /// The reporter's answer to a fix: it works, or it does not and why.
    static func confirmIssueTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_issue_confirm",
            title: "Confirm a fix of your report",
            description: """
                Says whether the fix of one of your reports works, once `ghidra_issues` lists it as \
                `awaiting_confirmation`. Try first what failed — the same call on the same module, on the \
                build the answer names — then `works: true` resolves the report; `works: false` sends it \
                back to the maintainers, with a `note` saying what still goes wrong: the call, its arguments \
                and what came back. Only the token that reported it confirms it. Answers the report with its \
                new `status`.
                """,
            inputSchema: AgentSchema.object([
                "id": AgentSchema.string("The report's id, as `ghidra_issues` lists it."),
                "works": AgentSchema.boolean("Whether what failed now works."),
                "note": AgentSchema.string("What was tried; required when it does not work.")
            ], required: ["id", "works"]),
            annotations: .init(readOnly: false, destructive: false, idempotent: false)
        ) { call in
            let arguments = call.arguments
            let id = try arguments.recordID("id")
            guard arguments["works"] != nil else {
                throw AgentToolError("say `works`: true when what failed now works, false when it does not")
            }
            let works = try arguments.bool("works", default: false)
            let note = try arguments.optionalString("note")
            return try await answer { try await backend.confirmIssue(id, works: works, note: note) }
        }
    }

    /// What the server tells a model about the tools: how a review goes, and
    /// the rules a review keeps (the skill's "What a review makes of the
    /// code"), so an agent without the skill gets them too.
    public static let instructions = """
        These tools review one UEFI module (a PEIM or a DXE driver) in Ghidra: the names, signatures, \
        types and comments a review writes are Ghidra's own and are kept in the module's project between \
        sessions. A module is named by the SHA-256 of its bytes (`module`). Start with `ghidra_modules` \
        or `ghidra_create`; before the first write take the module into work with `ghidra_take` — one \
        holder at a time writes and publishes a module, and reading needs nothing; read with `ghidra_functions`, `ghidra_gaps` (the code between bodies the \
        analysis never cut), `ghidra_function` (decompiled C, parameters and \
        locals with their storage), `ghidra_disassembly`, `ghidra_bytes`, `ghidra_xrefs`, `ghidra_data`, `ghidra_strings`, `ghidra_type_definition`, \
        `ghidra_type_uses` (where every module names a type), `ghidra_description`, `ghidra_interfaces`, `ghidra_records`; write with `ghidra_rename`, `ghidra_function_create`, `ghidra_function_delete`, `ghidra_function_merge`, `ghidra_flow_override`, \
        `ghidra_rename_variable`, `ghidra_function_locals_reset`, `ghidra_redecode`, `ghidra_signature`, \
        `ghidra_type`, `ghidra_set_data`, `ghidra_comment`, `ghidra_describe`, `ghidra_set_interfaces` (what the module installs, \
        locates and is notified of: a review is not complete while a list is unanswered), `ghidra_set_record` (one of the \
        tables the module's profile asks for — an EC module's interrupts, host commands, EC RAM, SMBus peers, GPIO and \
        flash data area — row by row with each row's confidence; a gated record not complete or none keeps the \
        review short of complete), `ghidra_code_mode`, `ghidra_equate`. \
        A library function lives in the shared registry and nowhere else: a module holds a link to its entry. \
        `ghidra_library_candidate` proposes a reviewed function for it — `edk2`, `amd` (AGESA) or `intel` (FSP/RC), by the \
        criteria in the skill's "Library functions" — and `ghidra_publish` decides: the registry takes every candidate, or the publish is refused until that is resolved. A body the registry \
        holds links as a module is created — `library` in `ghidra_create`'s answer; `ghidra_library` lists the \
        matches and `ghidra_library_apply` links or declines one. A GUID has one name for every review, \
        the GUID registry's (`guid_registry`), in EDK2's form `g…Guid`: name a PPI, protocol, HOB, \
        variable GUID, event group or table as it says, and give one it does not hold its name with \
        `ghidra_guid_add`, at the place in the code that shows what it is; `ghidra_set_interfaces` and a \
        name on an `EFI_GUID` datum are refused under any other name. `ghidra_publish` makes the review visible to the app — every \
        ByteRipper that reads this store — as a new revision; publish at coherent checkpoints, not after \
        every rename; a publish keeps the module in work. `ghidra_done` publishes and gives the module \
        back; `ghidra_forget` lets go the \
        kept project of a module never published, for a program that cannot be put right; a \
        published module's is an administrator's to let go. A tool that answers wrong, refuses what it \
        should take, or fails is reported with `ghidra_report_issue`, once per problem: the server keeps \
        it for the people who maintain the tools, `ghidra_issues` reads where it stands and their \
        answer, and `ghidra_issue_confirm` says whether the fix works. What a verifying agent finds wrong in a module's review goes on the review board: one \
        ticket per module, read with `ghidra_tickets`, a remark written with `ghidra_ticket_remark`, \
        answered or verified with `ghidra_ticket_reply`, and the module's review closed with \
        `ghidra_ticket_close` by an agent other than its reviewer. A published description is translated with \
        `description_translate` and given to readers with `description_translation_confirm` by an agent that wrote \
        none of it; `description_translations` lists where each module stands.

        A review aims at decompiled C that reads like the module's source:
        1. Names, not constants: a value of a set becomes an enum member and the parameter, field or return \
        type carries the enum (EFI_STATUS values, DEBUG levels, POST and halt codes, vendor ids). Write the \
        tag of a typedef: `typedef enum _NAME { … } NAME;`. A constant an instruction holds — an I/O port, \
        an MSR, a PCI config address — gets its name with `ghidra_equate`, as a member of an enum that \
        groups it, with a comment saying what it stands for and where that is known from; every port \
        write also gets an end-of-line comment saying what the register and the bits are.
        2. Structures, not pointer arithmetic: define the header, entry or record the code walks and type \
        the pointer with it, so the C says `Entry->Size` and `Entries[Index]`. Lay a type out from what the \
        instructions prove; a field nobody can name is `Unknown08`. Give a type a `description` and its \
        fields `comments` with `ghidra_type`: the reader sees them by clicking the name in the C. Fix signatures first: a typed \
        parameter retypes the locals that follow from it, here and in the callers.
        3. Names for what stays: functions, parameters, locals, in the module's convention (EDK2 \
        CamelCase), a function named for what it does for its caller. A decompiler's temporary (`bVar1`) does not count against `full`, but work out its purpose from its uses and name it; a default name stays only, as an exception, where no definite purpose can be established, or with a comment where the tool refuses the name. After a signature change, read the \
        function again before `ghidra_rename_variable`: Ghidra merges and retypes locals.
        4. Comments a source would have: a plate comment on each function that matters, whose first paragraph, up to the first blank line, says briefly what the function is for, since the app shows that paragraph alone over a call (then what, why, what \
        it expects and returns or halts with); end-of-line comments where the code cannot say it — the \
        hardware or firmware meaning of a value, a path that does not return. Never paraphrase the line; \
        say what is uncertain. A comment replaces the one there: read it first.
        5. Read it again after a publish: the function and its callers. What still reads as a constant, a \
        cast or `local_` is the next round.
        6. Report defects found (an unbounded buffer, a wrong format) in a comment at their place and to \
        the person; never let them shape a name.
        7. The module's description is a result of the review as much as the code: a Markdown document, \
        kept with the project and published with it, that the app shows beside the code. Write its outline \
        early with `ghidra_describe`, fill and correct one section at a time as the review learns, and \
        leave it true to the code at every publish. \
        \(descriptionFormat)
        """

    /// The description's sections, in order, as the skill's
    /// `reference/description.md` sets them; a model reads this.
    static let descriptionFormat = """
        It is an article for a service technician who does not program: plain prose, narrow abbreviations (a vendor's or this technology's own, and the firmware phases DXE, PEI, SMM) \
        expanded in parentheses at their first mention, common ones (ADC, PWM, SMBus, GPIO, USB) left bare, routines by what they do rather than by address; no function inventories, \
        decompiler artefacts, revision history or review status — the app and the store hold those. Its \
        sections, in this order, headed exactly so: `# <ModuleName>` and a short summary; `## What it is` \
        (two to four short bullets: the origin in one line, what is unusual about the module itself, not its behaviour, which goes to `What it does`, and one line `Reviewed in: \
        <machine>, board <board>`; no flash addresses, no dump file); `## What it does`; `## Execution flow` (the main chains as short ordered walks; the events it registers for, when each fires, what it does; each chain and event links its main function or two, helpers left out); `## Interactions`; \
        `## Inside the module`; `## Failures` (codes, messages, what the bench \
        sees); `## Known problems` (with their practical effect); `## Terms` (only the narrow terms specific to this module that the article uses, in full: what each is, where it sits, why it matters here; common terms a technician knows, such as BIOS, USB, CMOS, UEFI, Variable, stay out). A section with nothing to say \
        yet is left out. Only what the module's own bytes prove is stated as a fact; what depends on the \
        firmware around it — a file present or absent, who calls it, NVRAM — is written as a condition. \
        A link `[Name](0xADDRESS)` is optional outside `Execution flow`; a sentence must read without it. Say what \
        is not proven. Markdown: headings, paragraphs, `-` and `1.` lists, tables, fenced code, `code`, \
        **bold**, *italic*, links.
        """

    // MARK: - The tools

    static let moduleProperty = AgentSchema.string("The module: the SHA-256 of its bytes, as `ghidra_modules` lists it.")

    static func modulesTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_modules",
            title: "List the modules kept in Ghidra",
            description: """
                The modules that have a kept Ghidra project: `module` (SHA-256), `name`, whether an owner \
                is `running`, whether the project holds a review of its own (`reviewed`; entries it only links are none), and its last publish \
                (`published`: artifact, recipe, revision, and `at`, when what is stored last changed). \
                `writes` under `published` counts this project's writes up to that \
                publish, for telling what is still unpublished: it moves at a publish that stores \
                nothing new, and is no figure of the publish itself. `leased` says whether the module \
                is in work, `holder` by whom and `since` since when; `closed` is a lease an \
                administrator closed, until its holder takes the module again. `busy: true` answers only \
                the modules that are leased or have an owner running, under `busy`, with `modules`, how \
                many there are in all, and `all_free: true` when none is. Otherwise the rows come in \
                pages under `modules`, with `total`, how many match, and `next`: pass it back as `after` \
                until it is null. `module` answers that module's row alone, `search` the modules whose \
                name holds the text.
                """,
            inputSchema: AgentSchema.object([
                "busy": AgentSchema.boolean("Only the modules in work or with an owner running."),
                "module": AgentSchema.string("Only this module: the SHA-256 of its bytes, or its first characters."),
                "search": AgentSchema.string("Only the modules whose name holds this text, any case."),
                "limit": AgentSchema.integer(
                    "The most rows one page holds — a ceiling: a page stops sooner when the answer would pass the size bound, and says so with `truncated: \"size\"`. Default 100, at most 500."),
                "after": AgentSchema.string("The `next` of the page before.")
            ])
        ) { call in
            let busy = try call.arguments.bool("busy", default: false)
            let module = try call.arguments.optionalString("module")
            let search = try call.arguments.optionalString("search")
            let limit = try call.arguments.limit(default: 100, maximum: 500)
            let after = try call.arguments.optionalString("after")
            return try await answer {
                let data = try await backend.listModules()
                return busy ? busyModules(data)
                    : try pagedModules(data, module: module, search: search, limit: limit, after: after)
            }
        }
    }

    /// `ghidra_modules` for who reads the published analyses only: what is in
    /// work, and by whom, is the reviewers'.
    public static func publishedModulesTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_modules",
            title: "List the modules with a published analysis",
            description: """
                The modules with a published analysis: `module` (SHA-256), `name` and `published` (artifact, recipe, \
                revision, and `at`, when what is stored last changed). The rows come in pages under `modules`, \
                with `total`, how many match, and `next`: pass it back as `after` until it is null. `module` \
                answers that module's row alone, `search` the modules whose name holds the text.
                """,
            inputSchema: AgentSchema.object([
                "module": AgentSchema.string("Only this module: the SHA-256 of its bytes, or its first characters."),
                "search": AgentSchema.string("Only the modules whose name holds this text, any case."),
                "limit": AgentSchema.integer("The most rows one page holds. Default 100, at most 500."),
                "after": AgentSchema.string("The `next` of the page before.")
            ])
        ) { call in
            let module = try call.arguments.optionalString("module")
            let search = try call.arguments.optionalString("search")
            let limit = try call.arguments.limit(default: 100, maximum: 500)
            let after = try call.arguments.optionalString("after")
            return try await answer {
                try pagedModules(publishedModules(try await backend.listModules()),
                                 module: module, search: search, limit: limit, after: after)
            }
        }
    }

    static func publishedModules(_ data: Data) throws -> Data {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return data }
        let published = rows.compactMap { row -> [String: Any]? in
            guard var last = row["published"] as? [String: Any] else { return nil }
            last["writes"] = nil
            return ["module": row["module"] ?? NSNull(), "name": row["name"] ?? NSNull(), "published": last]
        }
        return try JSONSerialization.data(withJSONObject: published, options: [.sortedKeys])
    }

    /// The modules a deploy has to wait for — leased, or with an owner
    /// running — and how many there are in all: before a restart only that
    /// fact is wanted, not every module's row.
    static func busyModules(_ data: Data) -> Data {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return data }
        let busy = rows.filter { ($0["leased"] as? Bool) == true || ($0["running"] as? Bool) == true }
        var answer: [String: Any] = ["all_free": busy.isEmpty, "modules": rows.count]
        if !busy.isEmpty { answer["busy"] = busy }
        return (try? JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])) ?? data
    }

    /// The bound a page of `ghidra_modules` stays under: below what one
    /// answer may carry (96 KiB), with room for what is around the rows.
    static let modulesPageBound = 80_000

    /// The rows of `ghidra_modules` that match, one page of them. Every
    /// module's row in one answer outgrew the bound at about 170 modules.
    static func pagedModules(_ data: Data, module: String?, search: String?, limit: Int, after: String?) throws -> Data {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return data }
        let prefix = module?.lowercased()
        let text = search?.lowercased()
        let matching = rows.filter { row in
            if let prefix, !((row["module"] as? String)?.lowercased().hasPrefix(prefix) ?? false) { return false }
            if let text, !((row["name"] as? String)?.lowercased().contains(text) ?? false) { return false }
            return true
        }
        let start: Int
        if let after {
            guard let value = Int(after), value >= 0 else {
                throw GhidraHostError(.refused, "`after` is the `next` of the page before: \(after)", status: 400)
            }
            start = min(value, matching.count)
        } else {
            start = 0
        }
        var page: [[String: Any]] = []
        var size = 0
        var bySize = false
        for row in matching[start...] {
            guard page.count < limit else { break }
            let rowSize = (try? JSONSerialization.data(withJSONObject: row).count) ?? 0
            if !page.isEmpty && size + rowSize > modulesPageBound { bySize = true; break }
            page.append(row)
            size += rowSize + 1
        }
        let end = start + page.count
        var answer: [String: Any] = ["modules": page, "total": matching.count,
                                     "next": end < matching.count ? String(end) as Any : NSNull()]
        if bySize { answer["truncated"] = "size" }
        return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys])
    }

    static func openTool(_ backend: GhidraBackend, byImage: Bool) -> AgentTool {
        var properties: [String: JSONValue] = ["module": moduleProperty]
        if byImage {
            properties["image_base64"] = AgentSchema.string(
                "Or the module's PE32/TE image — or an ITE or ENE EC firmware image, made a module of kind EC — base64, for a module that has no project yet.")
            properties["name"] = AgentSchema.string("With `image_base64`: what to call the module, e.g. \"CpuPei\".")
        }
        return AgentTool(
            name: "ghidra_create",
            title: "Create a module in Ghidra",
            description: """
                Creates the module's project if it has none, and goes on with the one it has otherwise. Starts \
                the module's owner — Ghidra holding its project open — and answers its `hello`: \
                program, functions, whether there are unpublished changes. The owner saves the program \
                when it idles out, is stopped or gets a signal, so work between publishes survives a \
                server restart. While it runs a write is saved within ten seconds as a rule: an owner killed outright or \
                crashed loses at most those, and `writes_lost` says so (`ghidra_take` names each). \
                `language_patch` names the patches of the languages (x86, NDS32) this Ghidra was compiled with, `decompiler_patch` the patch of its decompiler; a stock Ghidra answers neither. A module seen before is opened \
                by `module`.\(byImage ? " A new one is sent as `image_base64` with a `name`: its project is made first — Ghidra's analysis and the UEFI pass, seconds for a PEIM, a minute for a large DXE driver." : "")
                """,
            inputSchema: AgentSchema.object(properties),
            annotations: AgentTool.Annotations(readOnly: false, idempotent: true)
        ) { call in
            let arguments = call.arguments
            if byImage, let text = try arguments.optionalString("image_base64") {
                guard let image = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else {
                    throw AgentToolError("`image_base64` is not base64.")
                }
                let name = try arguments.optionalString("name") ?? GhidraHost.ecModuleName(image) ?? "module"
                return try await answer {
                    await opened(try await backend.openImage(image, name: name, document: nil, node: nil),
                                 module: GhidraHost.moduleDigest(of: image), backend: backend)
                }
            }
            let module = try module(arguments)
            return try await answer {
                await opened(try await backend.openModule(module), module: module, backend: backend)
            }
        }
    }

    /// `ghidra_create`'s answer: the owner's `hello`, and what the library
    /// registry applied to the module as it opened (`library`) — or why it
    /// could not (`warnings`): the open stands either way.
    public static func opened(_ hello: Data, module: SHA256Digest, backend: GhidraBackend) async -> Data {
        guard var object = (try? JSONSerialization.jsonObject(with: hello)) as? [String: Any] else { return hello }
        do {
            let data = try await backend.library(module, GhidraHost.LibraryRequest(action: .apply))
            if let plan = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               (plan["entries"] as? Int ?? 0) > 0 {
                object["library"] = openSummary(plan)
            }
        } catch {
            object["warnings"] = (object["warnings"] as? [[String: Any]] ?? [])
                + [["code": GhidraHost.PublishWarning.Code.librarySettle.rawValue, "text": "\(error)"]]
        }
        if let ticket = try? await backend.tickets(.init(action: .read, module: module.hex)),
           let review = reviewSummary(ticket) {
            object["review"] = review
        }
        // A module opened with no dump known, or by `module`: `catalog` says
        // what it already has, a `walk` source's firmware too (§20.2); null
        // only with no source and no link.
        if backend.keepsCatalog, object["catalog"] == nil {
            let asked = try? await backend.catalog(Data("{\"module\":\"\(module.hex)\"}".utf8))
            object["catalog"] = asked.flatMap(GhidraHost.openedCatalog) ?? NSNull()
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? hello
    }

    /// The registry's part of an open's answer: what was applied in full,
    /// what changed and what was left, without the functions already current.
    static func openSummary(_ plan: [String: Any]) -> [String: Any] {
        var summary: [String: Any] = ["entries": plan["entries"] ?? 0,
                                      "already_applied": (plan["applied"] as? [Any])?.count ?? 0]
        for key in ["results", "edited", "candidates", "released"] {
            if let list = plan[key] as? [Any], !list.isEmpty { summary[key] = list }
        }
        if let declined = plan["declined"] as? [Any], !declined.isEmpty { summary["declined"] = declined.count }
        return summary
    }

    /// A citation on the registry, as its tool asks for it.
    private static func change(_ arguments: AgentArguments, _ backend: GhidraBackend,
                               _ change: LibraryChange) async throws -> AgentAnswer {
        let module = try module(arguments)
        let request = GhidraHost.LibraryRequest(action: .cite, dryRun: try arguments.bool("dry_run", default: false),
                                                change: change)
        return try await answer { try await backend.library(module, request) }
    }

    static func libraryTools(_ backend: GhidraBackend) -> [AgentTool] {
        [
            AgentTool(
                name: "ghidra_library",
                title: "Match a module against the library registry",
                description: """
                    The module's functions against the shared registry of reviewed library functions, \
                    matched by body (Ghidra's Function ID: the code with relocated addresses masked, and \
                    its constants). `applied`: functions carrying the current version of their entry. \
                    `to_apply`: matches that link by themselves — `ghidra_create` links them, and \
                    `ghidra_library_apply` without `address` does: the function takes the entry's number, \
                    name and signature, and what the project wrote on it stays. A body that differs from an \
                    entry only in the codes an assert routine is called with links as a variant of it. \
                    `edited`: linked and dirty, written on since: the next publish offers it to the entry. \
                    `short_candidate`: a body under four instructions with the same bytes as an entry, the bytes \
                    that encode a reference aside: \
                    nothing links by itself, and a review binds it with `ghidra_library_apply` from how it \
                    is called, or names it and proposes it as a new entry. \
                    `several`: several entries fit the body and nothing it calls or reads tells them apart: \
                    link the one it is by `id`. `waits_for`: the entry fits, and the function links by itself \
                    once the callee `why` names is bound; one linked already is stored as the module's own until then. `calls_unknown`: the registry does not know what \
                    the entry calls: link it if its calls show it is that function. \
                    `candidates`: bodies of an entry's shape with other constants, \
                    each difference listed (`value`, `entry_value`, `assert`): other functions unless a \
                    review says why the values make no difference; `state: callee_differs`, a body that \
                    calls another function where the entry's calls its callee — the body's hash leaves call \
                    targets out, so a ZeroMem wrapper has SetMem's — or whose other constant is in a call (another \
                    EFI_PEI_SERVICES slot, another service) is another function: no apply links \
                    it, and `why` names the call. `state: global`: the entry reads a global of a shared type \
                    where this function's global is untyped or of another type: `why` names both; type the \
                    global and the function links. `refuted`: linked in the project, while its calls, data or body say it is another function: a publish \
                    stores it as the module's own. `duplicates`: a further copy of a routine the module holds twice: it \
                    keeps a name of its own and needs no link. `declined`: entries a review refused \
                    for the function. With `id`: one entry — its index row, its review, its history and \
                    `gaps`, what its review lacks, read from the review itself; `library_registry` reads the \
                    `function_parts` left out of the review. A match's `gaps` are the \
                    function's own missing parts as the last published analysis recorded them, and \
                    `entry_gaps` the entry's, so a decision to link or take can be made without \
                    opening either — and the two are read in the same words.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "id": AgentSchema.string("An entry's id, as `library_registry` or a match lists it: read that entry.")
                ], required: ["module"])
            ) { call in
                let module = try module(call.arguments)
                if let id = try call.arguments.optionalString("id") {
                    return try await answer { try await backend.library(module, .init(action: .entry, id: id)) }
                }
                return try await answer { try await backend.library(module, .init(action: .status)) }
            },
            AgentTool(
                name: "ghidra_library_cite",
                title: "Cite the source of a body's constant",
                description: """
                    A body that refers to data enters the registry only if the data is a constant defined in \
                    its own library's source. Cite the file and line after comparing the bytes with that \
                    source; the registry cannot check it and keeps who said so. Give `id` for an entry's bodies, \
                    or `body` for one, also before its first publish: a publish's `library.not_library` names \
                    the key. A GUID never qualifies. A string an `amd`, `intel`, `ite` or `toolchain` body reads needs no citation: \
                    its bytes enter the entry and are compared byte for byte; an `edk2` body's string does. A body with two constants has two citations: another \
                    file or line adds one, the same file and line replaces it, `remove: true` takes it away. \
                    `citations` says which, with what was replaced; the registry keeps that. `dry_run: true` \
                    answers the same and writes nothing.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "id": AgentSchema.string("The entry; omit when naming a `body`."),
                    "body": AgentSchema.string("One body key."),
                    "file": AgentSchema.string("The source file, by its path in its tree."),
                    "line": AgentSchema.integer("The line that defines the constant."),
                    "note": AgentSchema.string("What was compared."),
                    "remove": AgentSchema.boolean("Take this file and line away."),
                    "dry_run": AgentSchema.boolean("Answer what would be done and write nothing.")
                ], required: ["module", "file", "line"]),
                annotations: .edit
            ) { call in
                try await change(call.arguments, backend, LibraryChange(
                    action: .cite, id: try call.arguments.optionalString("id"),
                    body: try call.arguments.optionalString("body"), reason: try call.arguments.optionalString("note"),
                    file: try call.arguments.string("file"), line: Int(try call.arguments.integer("line")),
                    remove: try call.arguments.bool("remove", default: false) ? true : nil))
            },
            AgentTool(
                name: "ghidra_library_apply",
                title: "Link or decline a library registry entry",
                description: """
                    Links functions to the registry's entries, each in a transaction of its own, and \
                    answers each in `results`: `renamed` (from, to), `filled`, `leftovers`, and `marked`. \
                    A linked function holds the entry's number, and its name and signature for its callers \
                    to print; what the project wrote on it stays in the project, and a reader is shown the \
                    entry. \
                    Without `address`: every match `ghidra_library` lists in `to_apply`. With `address`: \
                    that function — a candidate only with `reason` (why its other constants make no \
                    difference: it becomes a variant of the entry), several entries may fit, and `id` says which. \
                    A function holding text of a review — a dirty one, or one with `own_text` — is refused without \
                    `take_text`. With `take_text: true` the entry's text replaces what the project holds on the \
                    function: do this before adding to a function of the registry, so that an addition stands on \
                    the entry's text. \
                    `dry_run: true` answers the same, with `dry_run: true` at its top, and writes nothing: its `renamed` and `marked` are what an apply would do. `decline: true` refuses the entry \
                    for the function (`id`, or the one matched), and it is not offered again; a function \
                    linked to that entry is unlinked (`unmarked`) and publishes as the module's own, its \
                    names and text as the review wrote them. A caller linked to an entry that calls the declined \
                    one is no longer that entry's: it is unlinked in the same step, and its callers after it, \
                    each listed in `unlinked`: all of them or none, so one that cannot be unlinked refuses the \
                    decline. With `dry_run` they are listed and nothing is written.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "address": AgentSchema.string("The function's entry. Leave out to apply every match that applies by itself."),
                    "id": AgentSchema.string("The entry, where several match the function."),
                    "reason": AgentSchema.string("Why a candidate's other constants make no difference, or why an entry is declined."),
                    "dry_run": AgentSchema.boolean("Answer what the apply would do, and write nothing."),
                    "decline": AgentSchema.boolean("Refuse the entry for the function at `address`."),
                    "take_text": AgentSchema.boolean("Replace what the project holds on the function at `address` with the entry's text."),
                    "full": AgentSchema.boolean(
                        "Answer with the functions already carrying their entry before this call (`applied`); by default only their count, `already_applied`. What this call applied is `results`.")
                ], required: ["module"]),
                annotations: .edit
            ) { call in
                let arguments = call.arguments
                let module = try module(arguments)
                let address = try arguments.optionalString("address")
                let request = GhidraHost.LibraryRequest(
                    action: try arguments.bool("decline", default: false) ? .decline : .apply,
                    address: address, id: try arguments.optionalString("id"),
                    reason: try arguments.optionalString("reason"),
                    dryRun: try arguments.bool("dry_run", default: false),
                    takeText: try arguments.bool("take_text", default: false))
                if request.action == .apply, request.takeText == true, address == nil {
                    throw AgentToolError("`take_text` names the function by `address`.")
                }
                if request.action == .decline, address == nil {
                    throw AgentToolError("`decline` names the function by `address`.")
                }
                // Without `address` an apply links every match: an `id` or a
                // `reason` meant for one would be dropped while all were linked.
                if address == nil, request.id != nil || request.reason != nil {
                    throw AgentToolError("`id` and `reason` are for one function: name it by `address`. "
                        + "Without `address` every match in `to_apply` is linked.")
                }
                let full = try arguments.bool("full", default: false)
                let reply = try await answer { try await backend.library(module, request) }
                return full ? reply : Self.compactPlan(reply)
            },
            AgentTool(
                name: "ghidra_library_candidate",
                title: "Propose functions for the library registry",
                description: """
                    Proposes reviewed functions for the shared registry: code the module statically links in, \
                    and whose — `edk2` (EDK2's MdePkg libraries: `CopyMem`, HobLib, PeiServicesLib, BaseLib's \
                    math), `amd` (AGESA's own libraries: LibAmd I/O, assert, IDS debug print) or `intel` (FSP \
                    and Reference Code libraries), or for an EC module `ite` (ITE's chip support code) or \
                    `toolchain` (the NDS32 compiler's runtime: memcpy, division helpers), by the criteria in the skill's "Library functions". This \
                    decides nothing and is kept in the project only. `ghidra_publish` decides, for all of them \
                    at once: either the registry takes every one, and the publish stores the module with \
                    links to the new entries, one revision; or it is refused whole, naming each function and \
                    why — short of the bar of a finished function, no body (a thunk or an external), data or \
                    a callee the registry does not hold, a name another entry holds, a change to what an entry \
                    says, a global not of the type the entry reads there — and nothing is stored. A module \
                    global a review named and typed with a type of the EDK2 or the shared archive (`gBS` as \
                    `EFI_BOOT_SERVICES *`) is no data: the entry keeps its type, and binds another module's \
                    body only where that module's global has the same; type and name such a global first. \
                    So is a global typed `EFI_GUID` under the GUID registry's name for its value \
                    (`gEfiPcdProtocolGuid`): the entry keeps that name and value, and binds another module's \
                    body only where its global has both. A `data` refusal names each datum by address, name \
                    and type, and the offset of the instruction that reads it. `ghidra_publish` with `dry_run: true` asks the registry without publishing. \
                    A refusal is resolved by bringing the function to the bar, renaming, or `remove`: a \
                    function the registry cannot hold is the module's. A function the registry already holds \
                    takes no candidate mark: if the project holds a review's text of it (`own_text` in \
                    `ghidra_library`), that text is offered as the entry's next version and the function is dirty; \
                    with no such text the call is refused. A change made from then on offers itself at a publish. A new function under a name \
                    the registry holds takes another name; renaming an entry is a proposal's. A body under four instructions is told \
                    by how it is called, not by its bytes: read `short_candidate` in `ghidra_library` first \
                    and bind an entry that fits with `ghidra_library_apply`; propose it only when none does. \
                    Answers `candidates`, the module's list now.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "functions": .object([
                        "type": .string("array"),
                        "description": .string("The functions to propose."),
                        "items": AgentSchema.object([
                            "address": AgentSchema.string("The function's entry."),
                            "kind": AgentSchema.string("Whose library: edk2, amd or intel; for an EC module ite or toolchain."),
                            "assert_routine": AgentSchema.boolean("An assert routine: the codes it is called with make variants of the entries that call it.")
                        ], required: ["address", "kind"])
                    ]),
                    "remove": .object([
                        "type": .string("array"),
                        "description": .string("The entries of functions that are candidates no longer."),
                        "items": AgentSchema.string("The function's entry.")
                    ])
                ], required: ["module"]),
                annotations: .edit
            ) { call in
                let arguments = call.arguments
                let module = try module(arguments)
                let candidates = try (arguments["functions"]?.arrayValue ?? []).map { row -> GhidraHost.LibraryCandidate in
                    guard let address = row["address"]?.stringValue, let kind = row["kind"]?.stringValue else {
                        throw AgentToolError("Argument `functions`: each takes `address` and `kind`.")
                    }
                    return GhidraHost.LibraryCandidate(address: address, kind: kind,
                                                       assertRoutine: row["assert_routine"]?.boolValue)
                }
                let remove = (arguments["remove"]?.arrayValue ?? []).compactMap(\.stringValue)
                let request = GhidraHost.LibraryRequest(action: .candidate, candidates: candidates, remove: remove)
                return try await answer { try await backend.library(module, request) }
            }
        ]
    }

    /// A registry answer without the list of what was already current: the
    /// entries applied from before are noise beside what this call did.
    /// `full: true` asks for the list too. The count is `already_applied`, as
    /// an open's summary says it: it is the module's functions carrying their
    /// entry before this call, never what this call applied — that is
    /// `results`, one item per function, so an apply at one `address`
    /// answers one result beside however many were current already.
    static func compactPlan(_ answer: AgentAnswer) -> AgentAnswer {
        guard case .json(let value) = answer, case .object(var plan) = value else { return answer }
        if let applied = plan.removeValue(forKey: "applied")?.arrayValue {
            plan["already_applied"] = .count(applied.count)
            // Those still ask something of the review.
            let over = applied.filter { $0["own_text"]?.boolValue == true }
            if !over.isEmpty { plan["linked_over_text"] = .array(over) }
        }
        return .json(.object(plan))
    }

    /// Of the calls that can change bodies of functions they do not name.
    static let othersText = "A change to the body of a library function under whose link the project holds a "
        + "review's text (`own_text` in `ghidra_library`) is refused whole, also where the call did not name that "
        + "function: the answer names it and the two ways to decide that text."

    /// A publish's registry part without its unchanged list, which on a
    /// reviewed module is every entry the publish did not touch. `full: true`
    /// asks for it.
    static func compactPublish(_ answer: AgentAnswer) -> AgentAnswer {
        guard case .json(let value) = answer, case .object(var publication) = value,
              case .object(let library)? = publication["library"] else { return answer }
        var compact = library
        if let unchanged = compact.removeValue(forKey: "unchanged")?.arrayValue {
            compact["unchanged_count"] = .count(unchanged.count)
            // A reason the registry did not take is told, not only counted.
            let told = unchanged.filter { $0.objectValue?["dropped"] != nil }
            if !told.isEmpty { compact["unchanged"] = .array(told) }
        }
        publication["library"] = .object(compact)
        return .json(.object(publication))
    }

    /// The reasons a review gives for what it adds to the entries it moves.
    static func entryReasons(_ arguments: AgentArguments) throws -> [String: String] {
        var entryReasons: [String: String] = [:]
        if let given = arguments["entry_reasons"] {
            guard let map = given.objectValue else {
                throw AgentToolError("Argument `entry_reasons`: an object of entry id to reason.")
            }
            for (id, text) in map {
                guard let reason = text.stringValue else {
                    throw AgentToolError("Argument `entry_reasons`: an object of entry id to reason.")
                }
                entryReasons[id] = reason
            }
        }
        return entryReasons
    }

    static func readTools(_ backend: GhidraBackend) -> [AgentTool] {
        let paging: [String: JSONValue] = [
            "module": moduleProperty,
            "offset": AgentSchema.integer("How many to skip. Default 0."),
            "limit": AgentSchema.limit(default: 200, maximum: 1000)
        ]
        func paged(_ name: String, _ call: String, _ title: String, _ description: String) -> AgentTool {
            AgentTool(name: name, title: title, description: description,
                      inputSchema: AgentSchema.object(paging, required: ["module"])) { call_ in
                let arguments = call_.arguments
                let module = try module(arguments)
                var query: [String: String] = ["limit": String(try arguments.limit(default: 200, maximum: 1000))]
                if arguments.has("offset") { query["offset"] = String(try arguments.integer("offset")) }
                return try await answer { try await backend.readCall(module, call, query: query) }
            }
        }
        return [
            AgentTool(
                name: "ghidra_sibling_match",
                title: "Pair two builds of a firmware",
                description: """
                    NDS32 modules only (between two 8051 modules `ghidra_sibling_transfer` carries by `pairs`). \
                    Two builds of one EC firmware, function by function: `source` is the build whose \
                    review was published, `module` the other. The shift between them is read from the \
                    bytes — `shifts` (`start`, `end` half-open, `delta`), and `unsettled`, where the bytes \
                    do not say exactly where it changes. Each of the source's functions, compared at its \
                    own instructions with branches and image addresses taken through the shift, is \
                    `identical`, `relocated` (only what the shift moves moved), `changed` (`differences`: \
                    the source addresses that differ for real) or `unpaired`; `counts` counts them. \
                    `missing_in_target` lists the places of paired functions the target's analysis has no \
                    function at, `target_only` the target's functions nothing was paired with. `data`: \
                    the words outside every function that are pointers the shift moved, and those that \
                    changed. Reads the source's last published revision and both programs; writes \
                    nothing. What `ghidra_sibling_transfer` carries stands on this.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "source": AgentSchema.string("The SHA-256 of the build whose published review is compared.")
                ], required: ["module", "source"])
            ) { call_ in
                let arguments = call_.arguments
                let module = try module(arguments)
                let source = try arguments.string("source")
                return try await answer { try await backend.readCall(module, "sibling/match", query: ["source": source]) }
            },
            AgentTool(
                name: "ghidra_similar_match",
                title: "Match two firmwares for one chip",
                description: """
                    NDS32 modules only (between two 8051 modules `ghidra_sibling_transfer` carries by `pairs`). \
                    Two EC firmwares for one chip that are not builds of one another (two boards, two \
                    compilers): which of `source`'s functions and data are which of `module`'s. Found \
                    from what the code does — the registers and RAM a function touches, its constants, \
                    its place among calls and in tables of function pointers — never from a name. Both \
                    sides are read from their last published revisions — a `module` nobody has reviewed \
                    from what its first `ghidra_publish` stored, with `target_revision` null; the \
                    `source` needs a published review. Nothing is written. The answer \
                    is the pair list `ghidra_sibling_transfer` takes: `functions` (`source_entry`, \
                    `target_entry`, `level`, with `score` 0–1, `found_by` and `evidence`, each feature's \
                    likeness), `data` (`source_address`, `target_address`, `votes`: the paired functions \
                    that use the two alike; 0 for a datum placed between two neighbours that moved \
                    alike), and `counts`, `source_unpaired`, `target_unpaired`; `confirmed_ignored` lists \
                    a confirmed pair that could not be taken, and why. `same_instructions` \
                    pairs are `exact` or `ram`; every other pair is `similar` and is a proposal: read \
                    both functions before carrying more than its name. `found_by`: \
                    `same_instructions`, `features` (the best both ways, clear of the next), `callee`, \
                    `caller`, `table`, `table_rows` (twin bodies told apart by the table rows they \
                    point at), `confirmed`.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "source": AgentSchema.string("The SHA-256 of the firmware whose functions are looked for in `module`."),
                    "confirmed": AgentSchema.strings(
                        "Pairs a reviewer confirmed, as \"source:target\" entries (\"0x2C00:0x2C00\"): fixed "
                        + "before anything is matched, and the matching grows from them."),
                    "rejected": AgentSchema.strings(
                        "Pairs a reviewer rejected, as \"source:target\": never proposed."),
                    "pairs_file": AgentSchema.string(
                        "Also keep the list as this .json file in the server's SiblingPairs folder, for "
                        + "`ghidra_sibling_transfer`'s `pairs_file`. A name, no folder; a name already there is refused. "
                        + "The answer is then the counts and the 20 weakest proposals, not the list."),
                    "summary": AgentSchema.boolean(
                        "Answer the counts and the 20 weakest proposals, not the list: the list of two whole "
                        + "firmwares runs past what one answer carries."),
                    "current": AgentSchema.boolean(
                        "With `pairs_file`: make that list the one `ghidra_sibling_hint` reads for `module`.")
                ], required: ["module", "source"])
            ) { call_ in
                let arguments = call_.arguments
                let module = try module(arguments)
                var query: [String: String] = ["source": try arguments.string("source")]
                for name in ["confirmed", "rejected"] where arguments.has(name) {
                    query[name] = try arguments.strings(name).joined(separator: ",")
                }
                if let file = try arguments.optionalString("pairs_file") { query["pairs_file"] = file }
                if try arguments.bool("summary", default: false) { query["summary"] = "true" }
                if try arguments.bool("current", default: false) { query["current"] = "true" }
                return try await answer { try await backend.readCall(module, "similar/match", query: query) }
            },
            AgentTool(
                name: "ghidra_sibling_hint",
                title: "A function's partner in another firmware",
                description: """
                    The function of another firmware a match paired with this one, to read beside it:                     from the pairs file `ghidra_similar_match` kept and marked `current` for `module` (or                     the one named), the partner's `source_entry`, `level`, `score` and `found_by`, and                     from the source's last published revision its name, signature and plate — with `c`,                     its decompiled C. `address` is the function's entry or any address in it. A function                     no pair names answers `sibling: null`. Reads only; the partner's words describe the                     other board.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "address": AgentSchema.string("The function's entry, or an address in it (\"0xA95E\")."),
                    "pairs_file": AgentSchema.string(
                        "A list in the server's SiblingPairs folder to read in place of the current one."),
                    "c": AgentSchema.boolean("Also answer the partner's decompiled C.")
                ], required: ["module", "address"])
            ) { call_ in
                let arguments = call_.arguments
                let module = try module(arguments)
                var query: [String: String] = ["address": try arguments.string("address")]
                if let file = try arguments.optionalString("pairs_file") { query["pairs_file"] = file }
                if try arguments.bool("c", default: false) { query["c"] = "true" }
                return try await answer { try await backend.readCall(module, "sibling/hint", query: query) }
            },
            AgentTool(
                name: "ghidra_type_uses",
                title: "Find where the modules name a type",
                description: """
                    Where every module's last published analysis names a type, whole identifiers only, by \
                    its name and its tag together: `modules`, each with `module`, `name`, `revision` and \
                    `uses` — `functions` (`entry`, `name`, `in_signature`, `line_count` and the first \
                    `lines` of C, comments included), `data` typed with it or whose comment names it, the \
                    module's other `types` that name it, and `holds_the_type`. For correcting a name across \
                    the modules, before or after `ghidra_type` withdraws it. It reads the store: a module \
                    with no project here is found, and writes not yet published are not seen. `modules` is \
                    every module that names it; analyses are opened until `limit` functions are listed or \
                    30 s have passed, and the rest have `opened: false` and no `uses`, `not_opened` of them. \
                    `functions` counts those of the opened ones, and `truncated` says some were left out. \
                    `unreadable` lists modules whose analysis could not be read: whether they name it is not \
                    known. The server answers one such question at a time: `busy` means send it again.
                    """,
                inputSchema: AgentSchema.object([
                    "name": AgentSchema.string("The type's name or its tag."),
                    "limit": AgentSchema.limit(default: 200, maximum: 1000)
                ], required: ["name"])
            ) { call_ in
                let arguments = call_.arguments
                let name = try arguments.string("name")
                let limit = try arguments.limit(default: 200, maximum: 1000)
                return try await answer { try await backend.typeUses(name: name, limit: limit) }
            },
            AgentTool(
                name: "ghidra_functions",
                title: "List a module's functions",
                description: """
                    The module's functions as Ghidra holds them now: entry, name, name_source, size, \
                    signature and `tags`. `name_contains` and `name_source` (a Ghidra source such as USER_DEFINED) \
                    narrow the list, `address_from`/`address_to` narrow it by entry. `filter: \
                    "unfinished"` keeps what a review has not passed — a parameter or a local Ghidra \
                    still names itself, or one still typed `undefined`, or no plate comment — each with \
                    `leftovers`, and `summary` says how many of how many; that filter decompiles every \
                    function, so it is slow on a large module. `leftovers.local_list` names each \
                    local `leftovers.locals` counts — `name`, `type`, `storage`, `first_use` to rename \
                    or retype it by, and `why`: `unnamed`, or `untyped` for a named one still typed \
                    `undefined`. A stack variable under any name of Ghidra's own (`local_88`, `uStack_c4`, \
                    `local_res10`) is unnamed; one it named after a callee's parameter (`Buffer_00`) is \
                    `named: false` and not counted. `leftovers.fragments` counts the \
                    register and `unique:` pieces the decompiler splits off while a review types a \
                    function — its own artefacts, which do not make a function unfinished, though a \
                    name like `uVar1` among them still prints in the C — and `fragment_names` names \
                    them; `filter: "fragments"` lists every function that has them. Paged by \
                    `offset` and `limit`; `next` says where the next page starts. `library_entry` is \
                    the entry a function links to (`state`: linked, or edited when it is dirty: written on since it was bound). \
                    While the registry reads through, a row at its entry has the entry's name and \
                    signature and `text: "registry"`, or `text_unavailable` saying why not; `leftovers`, \
                    and so `filter: "unfinished"`, stay the project's, and can list a function that \
                    reads as its entry.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "offset": AgentSchema.integer("How many to skip. Default 0."),
                    "limit": AgentSchema.limit(default: 200, maximum: 1000),
                    "filter": AgentSchema.choice(["unfinished", "fragments"], "Only the functions a review has not passed: a placeholder parameter or stored local, or no plate. A decompiler's temporary (`uVar1`) does not count, since some cannot be named; `summary.fragments_only` counts the functions it leaves out with only those left."),
                    "name_contains": AgentSchema.string("Only functions whose name holds this text."),
                    "name_source": AgentSchema.string(
                        "Only functions from this Ghidra source: DEFAULT, ANALYSIS, IMPORTED, USER_DEFINED."),
                    "address_from": AgentSchema.offset("Only functions whose entry is at or after this address."),
                    "address_to": AgentSchema.offset("Only functions whose entry is at or before this address.")
                ], required: ["module"])
            ) { call_ in
                let arguments = call_.arguments
                let module = try module(arguments)
                var query: [String: String] = ["limit": String(try arguments.limit(default: 200, maximum: 1000))]
                if arguments.has("offset") { query["offset"] = String(try arguments.integer("offset")) }
                if let filter = try arguments.optionalString("filter") { query["filter"] = filter }
                if let contains = try arguments.optionalString("name_contains") { query["name_contains"] = contains }
                if let source = try arguments.optionalString("name_source") { query["name_source"] = source }
                if let from = try arguments.optionalOffset("address_from") {
                    query["address_from"] = String(format: "0x%llX", from)
                }
                if let to = try arguments.optionalOffset("address_to") {
                    query["address_to"] = String(format: "0x%llX", to)
                }
                return try await answer { try await backend.readCall(module, "functions", query: query) }
            },
            paged("ghidra_gaps", "gaps", "List the gaps between function bodies", """
                The spans of executable memory between neighbouring function bodies that hold \
                anything but padding (0x00 and 0xFF; on x86 also int3 and nop) — the code the analysis \
                never made a function of, because it \
                cuts a function where a reference points and a body registered in a table, or \
                reached by nothing at all, has none. Each gap says `start`, `end` (half-open: the \
                byte after the gap, `start` + `size`), `size` and \
                `first_bytes` (16); whether its first byte is already an `instruction` or \
                `defined_data`; the `references` into it from outside — `all`, `data`, `code` — with \
                up to eight `reference_targets` and, when something points in with data, `body_at`; \
                whether a body `preceded_by_body` runs into it; \
                and a `verdict`: `data` — what refers in reads a datum that already has its type; \
                `body` — a data reference lands in the gap outside any datum, so something \
                registered it (a callback, a table slot) and `ghidra_function_create` at that \
                target makes it a function, whatever its first bytes look like; `tail` — nothing \
                refers to it and the body before it runs into it, so it is that body's tail and \
                belongs with it, not a function of its own; `unclaimed` — nothing refers to it and \
                no body runs into it; `referenced` — code refers into it, which a function ought to \
                have taken. `count` is how many gaps the module has; paged by `offset` and `limit`.
                """),
            AgentTool(
                name: "ghidra_function",
                title: "Read one function",
                description: """
                    One function as Ghidra holds it now: its signature, its `tags`; its parameters and locals with \
                    their `storage` and `first_use` (what `ghidra_rename_variable` names a local by), its \
                    plate comment, its `comments` — every comment in the body with its `address`, `kind` \
                    (plate, pre, eol, post, repeatable) and `text`, to check against a re-read of the C — \
                    what is left to name or type — a name Ghidra made up, or an \
                    `undefined` type — (`leftovers`, whose `fragments` are the decompiler's register \
                    pieces rather than missing names), and its decompiled C — \
                    fresh after every write, ahead of what the app shows until a publish. \
                    While the registry reads through, a function at its entry answers the entry's name, \
                    signature, plate, comments and C with `text: "registry"`, as the store reads it, and \
                    `publisher_addresses` lists any name that still carries the address of the module \
                    the entry came from; `locals` are the entry's and `parameters` the project's; \
                    `project_c_differs: true` says the project's own decompile reads otherwise than that \
                    text — a temporary named or typed there before the function was bound again — and a \
                    write that changes something makes it `edited`, so the project's C answers and a \
                    publish can offer it. Any write in it \
                    makes it `edited` (`library_entry.state`): it then answers as Ghidra holds it. A \
                    publish that changes its review makes that the entry's next version, for every \
                    module that holds it, from any holder. A name or type on a decompiler temporary \
                    shows only in the C: from the module the entry's C came from it is the entry's next \
                    version when no other module holds the entry, and otherwise stays in this module's \
                    project (`library_kept_in_module` in the publish). From any other module it changes \
                    nothing. A publish binds the function to the entry again as it then reads, so an \
                    edit published before it took effect needs a fresh write to be offered. \
                    `text_unavailable` says why a marked function has no `text`: the entry could not \
                    be read, or this store has no reading of the function. \
                    `summary: true` leaves the C and the equates out, for walking a module without \
                    its text. A function the decompiler refuses answers `decompile_error` and \
                    `suspects`: the parameters, locals and referenced data whose applied type is a \
                    pointer to something that is not a structure — where `PTRSUB off of non \
                    structured pointer type` comes from — so the offending symbol is named rather \
                    than bisected for. A large function reads within the answer bound in parts: \
                    `c_from` and `c_limit` give lines of the C (`c_lines` says which, of how many, and \
                    the `next` line to ask for), and `omit` leaves out lists not needed this time.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "address": AgentSchema.string("The function's entry address, e.g. \"0x68A\"."),
                    "c_from": AgentSchema.integer("The first line of the C to answer, from 1. Default: 1."),
                    "c_limit": AgentSchema.integer("How many lines of the C to answer. Default: all."),
                    "omit": AgentSchema.strings(
                        "Lists to leave out of the answer — locals, leftovers, comments, equates, parameters, "
                        + "data_comments — e.g. [\"locals\", \"leftovers\"] for a body with hundreds of temporaries."),
                    "summary": AgentSchema.boolean(
                        "Leave out the decompiled C and the equates: signature, parameters, locals, "
                        + "plate, leftovers."),
                    "explain": AgentSchema.boolean(
                        "When the C does not come out, bisect the data the body references: each "
                        + "datum is let go in turn inside a transaction that is rolled back, and the "
                        + "ones after which the C decompiles are named under `explained`. Nothing is "
                        + "kept; a rollback that did not take says so and stops.")
                ], required: ["module", "address"])
            ) { call in
                let module = try module(call.arguments)
                let address = try call.arguments.string("address")
                var query: [String: String] = [:]
                if try call.arguments.bool("summary", default: false) { query["summary"] = "1" }
                if try call.arguments.bool("explain", default: false) { query["explain"] = "1" }
                let from = call.arguments.has("c_from") ? Int(try call.arguments.integer("c_from")) : nil
                let limit = call.arguments.has("c_limit") ? Int(try call.arguments.integer("c_limit")) : nil
                let omit = Set(call.arguments.has("omit") ? try call.arguments.strings("omit") : [])
                let unknown = omit.subtracting(functionOmittable)
                if !unknown.isEmpty {
                    throw AgentToolError("`omit` takes \(functionOmittable.sorted().joined(separator: ", ")); not \(unknown.sorted().joined(separator: ", ")).")
                }
                let read = try await answer { try await backend.readCall(module, "function/\(address)", query: query) }
                guard case .json(let value) = read else { return read }
                return .json(functionPart(value, cFrom: from, cLimit: limit, omit: omit))
            },
            AgentTool(
                name: "ghidra_disassembly",
                title: "Read a function's instructions",
                description: "The instructions of the function at `address`, with their bytes, references and "
                    + "the names of their constants (`equates`). At an instruction no function holds, as "
                    + "`ghidra_gaps` lists them, the code from there to the next function, and `gap` in place of "
                    + "`entry`. At bytes nothing has decoded, a reading of them as code with the program left as "
                    + "it was, `undecoded: true`, 64 rows unless `limit` says otherwise, and `stopped_by` for what "
                    + "ended it: not a claim that they are code. A large function comes in pages: `limit` "
                    + "instructions from `from`; `next` is the address to pass as `from` for the rest.",
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "address": AgentSchema.string("An address in the function."),
                    "from": AgentSchema.string("The first instruction of the page. Default: the function's first."),
                    "limit": AgentSchema.integer("The most instructions in the page. Default: all.")
                ], required: ["module", "address"])
            ) { call in
                let module = try module(call.arguments)
                let address = try call.arguments.string("address")
                var query: [String: String] = [:]
                if let from = try call.arguments.optionalString("from") { query["from"] = from }
                if call.arguments.has("limit") { query["limit"] = String(try call.arguments.integer("limit")) }
                return try await answer { try await backend.readCall(module, "disassembly/\(address)", query: query) }
            },
            AgentTool(
                name: "ghidra_xrefs",
                title: "Find references",
                description: "The references `to` an address (who calls a function, reads a global) or `from` one. "
                    + "`to` also answers `held_by`: instructions that hold the address as a constant and have no reference to it, "
                    + "such as `MOV EAX,addr` before `CALL EAX`; in an image based at zero it is empty, a small constant being no address. "
                    + "`function` answers `calls`: every call it makes and every jump that leaves it, in order, each with `at`, `text` and "
                    + "`kind`, \"direct\" or \"indirect\", and `target` and `name` where known; an indirect one traced to its `MOV` gives "
                    + "`held_at`, one with no `target` is not known from here. An empty list means no calls.",
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "to": AgentSchema.string("References to this address."),
                    "from": AgentSchema.string("Or references from this address."),
                    "function": AgentSchema.string("Or the calls this function makes.")
                ], required: ["module"])
            ) { call in
                let arguments = call.arguments
                let module = try module(arguments)
                var query: [String: String] = [:]
                if let to = try arguments.optionalString("to") { query["to"] = to }
                if let from = try arguments.optionalString("from") { query["from"] = from }
                if let function = try arguments.optionalString("function") { query["function"] = function }
                guard query.count == 1 else { throw AgentToolError("Give `to`, `from` or `function`, one of them.") }
                return try await answer { try await backend.readCall(module, "xrefs", query: query) }
            },
            AgentTool(
                name: "ghidra_bytes",
                title: "Read a module's bytes",
                description: "The program's bytes from `address`, at most 4096, as `hex`; with `unit` 2, 4 or 8 also `values` "
                    + "in the program's byte order, and `symbols`: the name at each value that is an address in the program. "
                    + "Initialized memory only; a read past its block's end stops there with `truncated`.",
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "address": AgentSchema.string("The first byte."),
                    "length": AgentSchema.integer("How many bytes, 1 to 4096."),
                    "unit": AgentSchema.integer("1, 2, 4 or 8: the size of each value. Default 1, bytes only.")
                ], required: ["module", "address", "length"])
            ) { call in
                let module = try module(call.arguments)
                var query = ["address": try call.arguments.string("address"),
                             "length": String(try call.arguments.integer("length"))]
                if call.arguments.has("unit") { query["unit"] = String(try call.arguments.integer("unit")) }
                return try await answer { try await backend.readCall(module, "bytes", query: query) }
            },
            paged("ghidra_data", "data", "List a module's defined data",
                  "The defined data — named globals, GUIDs, tables — with address, name and type. Paged."),
            paged("ghidra_strings", "strings", "List a module's strings",
                  "The strings Ghidra found, with address and value. Paged."),
            AgentTool(
                name: "ghidra_description",
                title: "Read the module's description",
                description: """
                    The module's description as the project holds it now: `text` (Markdown, null while \
                    there is none), its `sections` (the `## ` headings, in order), its size in \
                    `bytes`, and its `origin` (`category`, `confidence`, `vendor`; null while unset). `section` answers that section's body alone as `text`; `outline: true` leaves \
                    `text` out. Read what `ghidra_describe` is about to change: one section need not cost \
                    the whole description. This reads the project, writes not yet published among them, and runs the \
                    module's Ghidra for it; to read published descriptions, `code_query` with \
                    `what: "description"` needs none.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "section": AgentSchema.string("The `## ` heading to read alone."),
                    "outline": AgentSchema.boolean("Only the headings and the size.")
                ], required: ["module"])
            ) { call in
                let module = try module(call.arguments)
                var query: [String: String] = [:]
                if let section = try call.arguments.optionalString("section") { query["section"] = section }
                if try call.arguments.bool("outline", default: false) { query["outline"] = "1" }
                let asked = query
                return try await answer { try await backend.readCall(module, "description", query: asked) }
            },
            AgentTool(
                name: "ghidra_interfaces",
                title: "Read the module's interfaces",
                description: """
                    What the module installs, locates and is notified of, as the review recorded it with \
                    `ghidra_set_interfaces`: `installs`, `locates` and `notifies`, each a list — left out \
                    while the review has not answered it — and `unanswered`, the lists not answered yet. A module's \
                    review is not complete while any is unanswered.
                    """,
                inputSchema: AgentSchema.object(["module": moduleProperty], required: ["module"])
            ) { call in
                let module = try module(call.arguments)
                return try await answer { try await backend.readCall(module, "interfaces", query: [:]) }
            },
            AgentTool(
                name: "ghidra_groups",
                title: "Read the module's groups",
                description: """
                    The groups the review made — what a source file would hold: the functions, global \
                    variables, types and enums of one subsystem. `groups`, each with its `name`, \
                    `description` (what the subsystem does), `functions` (entries), `variables` \
                    (addresses) and `types` (names, enums included), and `stale`, the members that are \
                    no longer there — the group's next write drops them. The Code tab lists each group \
                    with its members; what no group holds is listed by kind. The server groups nothing \
                    by itself.
                    """,
                inputSchema: AgentSchema.object(["module": moduleProperty], required: ["module"])
            ) { call in
                let module = try module(call.arguments)
                return try await answer { try await backend.readCall(module, "groups", query: [:]) }
            },
            AgentTool(
                name: "ghidra_records",
                title: "Read the module's records",
                description: """
                    The records the module's analysis profile asks a review to fill (`ghidra_profile`'s \
                    `records`; an EC module's are irq_map, host_commands, ec_ram, smbus_peers, gpio and \
                    eflash_area), as written with `ghidra_set_record`: `records`, each with `status` \
                    (`unanswered` until written, `partial`, `complete`, or `none`), `note`, `rows` in key \
                    order (each with its `confidence` and an optional `note`) and `gate`; `unanswered`, the \
                    gated records neither complete nor none — the review is not complete while any is; \
                    `warnings`, refs that name no row of their record. Without `record` a record's rows are \
                    not listed, only `row_count` (all six would not fit in one answer). With `record`, only \
                    that one, its rows in full, with \
                    its `key`, `columns` (each `id`, `kind`, `required`, and its `values`, `min`, `max`, \
                    `pattern`, `of`, `columns`, `ref`, `compute`) and `parameters`. A long record is read in \
                    parts: `branch` keeps the rows of one branch (a value of the column the list groups by), \
                    `limit` and `after` page the rows; `row_count` is how many rows match, and `next`, when not \
                    null, goes back as `after`.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "record": AgentSchema.string("One record's id: only it, with its columns."),
                    "branch": AgentSchema.string("With `record`: only the rows of this branch."),
                    "after": AgentSchema.string("With `record`: the `next` of the previous page."),
                    "limit": AgentSchema.integer("With `record`: at most this many rows (all when not given).")
                ], required: ["module"])
            ) { call in
                let module = try module(call.arguments)
                var query: [String: String] = [:]
                if let record = try call.arguments.optionalString("record") { query["record"] = record }
                if let branch = try call.arguments.optionalString("branch") { query["branch"] = branch }
                if let after = try call.arguments.optionalString("after") { query["after"] = after }
                if call.arguments.has("limit") { query["limit"] = String(try call.arguments.integer("limit")) }
                let asked = query
                return try await answer { try await backend.readCall(module, "records", query: asked) }
            },
            AgentTool(
                name: "ghidra_unpublished",
                title: "List the writes since the last publish",
                description: """
                    The writes the module's program took since its last publish, by where they went: \
                    `groups`, each a function (`entry` and its current `name`), an `address` outside any \
                    function, or `module: true` for writes of no address (a type, the description, \
                    registry calls); each with `writes`, the kinds of write and how many \
                    (`rename_function`, `rename_label`, `rename_variable`, `set_signature`, `set_comment`, \
                    `set_data`, `set_equate`, `create_function`, `set_code_mode`, `set_description`, `type`, …). \
                    A write counts under the places its call named. `total` adds them up. Survives an owner \
                    restart; a publish empties it. Check before a publish that every write is where it was \
                    meant to go. `publish` says of a publish or done that runs its `phase`, or how the last one \
                    ended: its `revision` and `warnings`, or the refusal's `reason`. `function` or `addresses` keeps only those places' groups (`module` \
                    names the module group).
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "function": AgentSchema.string("An address in one function: only its group."),
                    "addresses": AgentSchema.string("Comma-separated addresses (or `module`): only their groups.")
                ], required: ["module"])
            ) { call in
                let module = try module(call.arguments)
                var query: [String: String] = [:]
                if let function = try call.arguments.optionalString("function") { query["function"] = function }
                if let addresses = try call.arguments.optionalString("addresses") { query["addresses"] = addresses }
                let asked = query
                return try await answer { try await backend.readCall(module, "unpublished", query: asked) }
            },
            AgentTool(
                name: "ghidra_profile",
                title: "Read the module's analysis profile",
                description: """
                    The first call for a new module: which tools, records and gates apply depends on the \
                    module's analysis profile, derived from its kind. Answers `profile` (`id`, `version`, \
                    `skill`, `type_groups`, `library_kinds`, `references`, `records`, `gates`, \
                    `inapplicable_tools` each with a `hint`), `stamp` (`<id>@<version>`), `type_group`, and \
                    `latest_revision_profile`, the profile the latest revision was made under (null when unknown). \
                    `profile` is null, with a `note`, for a kind no profile covers.
                    """,
                inputSchema: AgentSchema.object(["module": moduleProperty], required: ["module"])
            ) { call in
                let module = try module(call.arguments)
                return try await answer { try await backend.readCall(module, "profile", query: [:]) }
            },
            AgentTool(
                name: "ghidra_type_definition",
                title: "Read a type's definition",
                description: """
                    The type `name` three ways: as the module's program holds it (`program`), as the \
                    shared review archive holds it now (`shared`, what another review published), and as \
                    the EDK2 archive holds it (`edk2`); each is null where that place has no such type. \
                    Each has its C, `size`, and for a structure or union every field's `offset`, `size`, \
                    `name`, `type` and `comment`, with `packing` and `packing_value`; for a function type, \
                    or a pointer typedef of one, its calling `convention` (`__cdecl` is EFIAPI on IA32; \
                    `unknown` reads as the program's default). `same` says whether \
                    the program's and the shared one agree. A name and its tag find each other — `NAME` \
                    finds `_NAME` and the other way round; `resolved` gives the name that answered. \
                    `found` says whether any of the three has the type, and `near` lists close names when \
                    none does. For an EC module `shared_from` names the module whose board the shared one \
                    describes, and `shared_note` says to check it against this board. \
                    Read the types `ghidra_publish` reports in `type_conflicts` with it, and \
                    bring yours in line with `ghidra_type`. A shared type names the module that wrote the \
                    archive's version (`shared_writer`, `shared_writer_name`; `unknown` when not recorded) and \
                    whether this program holds it (`held`); `holders: true` also lists the other modules of \
                    its width that hold it, or says in `holders_unknown` why they are not known, which is \
                    not "nobody".
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "name": AgentSchema.string("The type's name, e.g. \"EFI_PEI_SERVICES\" or \"AMD_APOB_HEADER\"."),
                    "holders": AgentSchema.boolean("List the other modules that hold the shared type (`holders`).")
                ], required: ["module", "name"])
            ) { call in
                let module = try module(call.arguments)
                let name = try call.arguments.string("name")
                var query = ["name": name]
                if (try? call.arguments.bool("holders", default: false)) == true { query["holders"] = "true" }
                return try await answer { try await backend.readCall(module, "type", query: query) }
            },
            AgentTool(
                name: "ghidra_types",
                title: "List the module's types",
                description: """
                    The types the program holds — what a review defined and what the module used — with \
                    `kind` (struct, union, enum, typedef, function, pointer, array), `size` and `source` \
                    (the program, or the archive the type came from). `contains` narrows by name, \
                    `kind` by what a type is — one kind, or several separated by commas — `source` by \
                    origin, and `builtin` adds Ghidra's own types, left out by default. `sources` lists \
                    every origin the program's types hold — the reviews' archive included — so `source` \
                    is named rather than guessed. Paged by `offset` and `limit`; `total` is how many \
                    match. With `contains`, `in_archives` lists what the review archive and EDK2 hold under that \
                    name and the program does not yet: it needs no definition, and is taken in when first used. \
                    One with `other_board` does not come by its name: in an EC module read it with \
                    `ghidra_type_definition` and take it with `ghidra_type` and `take_shared`; in a UEFI module, and \
                    where the take is refused, it is another board's or made of one.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "contains": AgentSchema.string("Only types whose name holds this text."),
                    "kind": AgentSchema.string(
                        "Only types of this kind — struct, union, enum, typedef, function, pointer, array — "
                        + "or of several, separated by commas."),
                    "source": AgentSchema.string("Only types from this origin: \"program\", or an archive's name."),
                    "builtin": AgentSchema.boolean("Add Ghidra's own types. Default false."),
                    "offset": AgentSchema.integer("How many to skip. Default 0."),
                    "limit": AgentSchema.limit(default: 200, maximum: 1000)
                ], required: ["module"])
            ) { call in
                let arguments = call.arguments
                let module = try module(arguments)
                var query: [String: String] = ["limit": String(try arguments.limit(default: 200, maximum: 1000))]
                if arguments.has("offset") { query["offset"] = String(try arguments.integer("offset")) }
                if let contains = try arguments.optionalString("contains") { query["contains"] = contains }
                if let kind = try arguments.optionalString("kind") { query["kind"] = kind }
                if let source = try arguments.optionalString("source") { query["source"] = source }
                if try arguments.bool("builtin", default: false) { query["builtin"] = "1" }
                return try await answer { try await backend.readCall(module, "types", query: query) }
            }
        ]
    }

    static func writeTools(_ backend: GhidraBackend) -> [AgentTool] {
        func write(_ name: String, _ call: String, _ title: String, _ description: String,
                   _ properties: [String: JSONValue], required: [String],
                   body: @escaping @Sendable (AgentArguments) throws -> [String: JSONValue]) -> AgentTool {
            var all = properties
            all["module"] = moduleProperty
            // The calls that name a thing put it in its group in the same write.
            let grouping = ["ghidra_rename", "ghidra_set_data", "ghidra_type", "ghidra_equate"].contains(name)
            if grouping {
                all["group"] = AgentSchema.string(
                    "The review's group the named thing joins — the subsystem it belongs to, as a source file "
                    + "would hold it (`ghidra_group`); it leaves the group it was in. A function, a global "
                    + "variable, a type or an enum each joins by this.")
            }
            return AgentTool(name: name, title: title, description: description,
                             inputSchema: AgentSchema.object(all, required: ["module"] + required),
                             annotations: .edit) { call_ in
                let arguments = call_.arguments
                let module = try module(arguments)
                var fields = try body(arguments)
                // A question about a write is no write: it takes no lease, so a
                // later `ghidra_done` has nothing to give back for it.
                if call == "set/equate", fields["dry_run"] == .bool(true) {
                    let payload = JSONValue.object(fields).encoded()
                    return try await answer { try await backend.previewCall(module, "preview/equate", body: payload) }
                }
                if grouping, let group = try arguments.optionalString("group") { fields["group"] = .string(group) }
                let payload = JSONValue.object(fields).encoded()
                return try await answer { try await backend.writeCall(module, call, body: payload) }
            }
        }
        @Sendable func optional(_ arguments: AgentArguments, _ names: [String]) throws -> [String: JSONValue] {
            var found: [String: JSONValue] = [:]
            for name in names {
                if let value = try arguments.optionalString(name) { found[name] = .string(value) }
            }
            return found
        }
        return [
            write("ghidra_rename", "rename/function", "Name a function",
                  "Names the function at `address`. Any address inside a function names that function, "
                  + "and the answer says which it matched (`matched: \"entry\"` or `\"containing\"`); an "
                  + "address that carries a label is refused — a label is named with `ghidra_label`, "
                  + "which is not this call. A name Ghidra would make unique (`Foo_1`) is refused: "
                  + "choose another. `reason` says why, as the app shows it. `stub` marks the function "
                  + "a stub, or not one, over the exporter's rule (a body of only the prologue and the "
                  + "epilogue, or one call of another stub): the app lists stubs in a group of their own, "
                  + "and they do not count as left to review. With `stub` the name may be left out.",
                  ["address": AgentSchema.string("The function's entry address, or any address inside it."),
                   "name": AgentSchema.string("The new name."),
                   "reason": AgentSchema.string("Why this name, in a few words."),
                   "stub": AgentSchema.string("`stub`, `not_stub`, or `auto` to leave it to the rule.")],
                  required: ["address"]) { arguments in
                guard arguments["name"] != nil || arguments["stub"] != nil else {
                    throw AgentToolError("`name` or `stub` is required.")
                }
                var body = try optional(arguments, ["address", "name", "reason", "stub"])
                body["by"] = "agent"
                return body
            },
            write("ghidra_label", "rename/label", "Name a branch label",
                  "Names the label at `address` — a jump target the C prints as `LAB_<address>`, which is a "
                  + "step of the flow: an error exit, a loop's head, the place a structure starts being "
                  + "read. `ghidra_rename` names functions only: given an address inside one it renames the "
                  + "function, so a label needs this call. A function's entry, and an address no "
                  + "instruction starts at, are refused. An empty `name` deletes the label there.",
                  ["address": AgentSchema.string("The label's address, e.g. \"0x9A05373\"."),
                   "name": AgentSchema.string("The new name, e.g. \"ErrorHeaderDoesNotFit\"."),
                   "reason": AgentSchema.string("Why this name, in a few words.")],
                  required: ["address", "name"]) { arguments in
                var body = try optional(arguments, ["address", "name", "reason"])
                body["by"] = "agent"
                return body
            },
            write("ghidra_function_create", "create/function", "Make a function where Ghidra made none",
                  "Makes a function at `address`: code only a table points at — a slot of a services table, "
                  + "a member of a PPI or a protocol — which no call names, so Ghidra left it outside any "
                  + "function and `ghidra_rename` finds nothing there. Disassembles it first if needed. "
                  + "With `name`, names it as `ghidra_rename` would. A function already there is answered as it is. "
                  + "An address inside another function's body is refused, naming that function: a function made "
                  + "there splits the body it belongs to. Undo a split with `ghidra_function_delete` or "
                  + "`ghidra_function_merge` first. On a row of an 8051 image's far-call table it makes the thunk of "
                  + "the row's target, also of an unnamed function already there (`thunk_of`; `row_left_plain` says why not). A function made where another function ends by jumping "
                  + "(`JMP` to this entry) makes that jump a tail call, so the other function's C calls this one "
                  + "instead of holding its body; `tail_calls` lists each jump marked. A neighbour whose body "
                  + "lost bytes to the new function is listed in `bodies_shrunk` with its size before and now. "
                  + "The cases of a switch in it join its body (`switches`); ask it again for a function already there "
                  + "whose C lacks them. One it could not join is in `switches_not_recovered` with the reason: "
                  + "a case in another function, or a flow override on the jump. An entry marked `reviewed` had a "
                  + "name, a plate or comments written without these cases: read the body again and correct them.",
                  ["address": AgentSchema.string("The entry address, e.g. the value in the table's slot."),
                   "name": AgentSchema.string("A name for it, optional."),
                   "reason": AgentSchema.string("Why this name, in a few words.")],
                  required: ["address"]) { arguments in
                var body = try optional(arguments, ["address", "name", "reason"])
                body["by"] = "agent"
                return body
            },
            write("ghidra_function_delete", "delete/function", "Remove a function",
                  "Removes the function at `address` — its entry or any address inside it. The bytes stay "
                  + "disassembled; what the function said about them is gone, and the next publish drops it "
                  + "from the analysis. This is how a split is undone: `ghidra_function_create` refuses to make "
                  + "a function inside another function's body, and a body the analysis split on a conditional "
                  + "jump is removed here and the right one made again. Ghidra removes the thunks that point "
                  + "at the function with it; `thunks_removed` names them.",
                  ["address": AgentSchema.string("The function's entry, or any address inside it.")],
                  required: ["address"]) { arguments in
                try optional(arguments, ["address"])
            },
            write("ghidra_flow_override", "set/flow", "Read a jump as a tail call",
                  "Sets how the jump at `address` is read: `call_return` makes an unconditional jump a tail call — "
                  + "a call of its target that returns for the function — and `none` gives the instruction its "
                  + "own flow back. The correction for a function that ends by jumping to another function's "
                  + "entry while its C holds that function's whole body, often with \"Exceeded maximum "
                  + "restarts\" and broken locals: Ghidra still reads the jump as flow inside the body. "
                  + "`ghidra_function_create` marks such jumps itself when it makes the target; this is for "
                  + "a target made before, and for taking a mark back. Read the C again after it.",
                  ["address": AgentSchema.string("The jump instruction's address, e.g. \"0x9A16DC1\"."),
                   "override": AgentSchema.string("`call_return` or `none`.")],
                  required: ["address", "override"]) { arguments in
                try optional(arguments, ["address", "override"])
            },
            write("ghidra_function_locals_reset", "clear/locals", "Let a function's locals go",
                  "Removes the local variables of the function at `address` — the decompiler's and the "
                  + "review's, or with `names` only those; a name that is not there is refused and nothing goes. "
                  + "A thunk's are its target's and are refused. It decompiles the function again and answers what was cleared "
                  + "(`locals_removed`: each one's name, storage, first use and type, to give back what matters with "
                  + "`ghidra_rename_variable`) and whether the C now decompiles (`decompiles`), with the error "
                  + "when it does not. The candidate for a function the decompiler refuses, such as two symbols "
                  + "assigned to one variable, where names it kept stand in the way: name the two its error names "
                  + "before clearing everything. It is not a guarantee, and what is cleared goes: read the "
                  + "function again and name what matters. While the C still fails, the "
                  + "answer names `suspects` — the parameters, locals and referenced data typed as a pointer "
                  + "to something that is not a structure, which is where such a failure comes from.",
                  ["address": AgentSchema.string("The function's entry address, or any address inside it."),
                   "names": .object(["type": "array", "items": .object(["type": "string"]),
                                     "description": .string("Only these locals. Default: every one.")])],
                  required: ["address"]) { arguments in
                var body = try optional(arguments, ["address"])
                if let names = arguments["names"] { body["names"] = names }
                return body
            },
            write("ghidra_function_merge", "merge/functions", "Make two functions one",
                  "Gives the body of `from` to `into` and removes `from`: the way back from a split the "
                  + "analysis made, where a conditional jump inside a body it took for a function left half "
                  + "of it as a function of its own. Both are named by entry or any address inside them, as "
                  + "`ghidra_function` lists them; the answer gives the survivor's entry, name and size. "
                  + "Merging a function into itself, or one that is already part of the other, is refused, and "
                  + "so is a target's body into its own thunk: Ghidra removes a thunk with its target. "
                  + "The thunks that pointed at `from` go with it; `thunks_removed` names them.",
                  ["into": AgentSchema.string("The function that keeps its entry and name."),
                   "from": AgentSchema.string("The function that becomes part of it.")],
                  required: ["into", "from"]) { arguments in
                try optional(arguments, ["into", "from"])
            },
            AgentTool(
                name: "ghidra_rename_variable",
                title: "Name or type a parameter or a local",
                description: """
                    Names, and perhaps types, a local by its `storage` and, for a register, \
                    `first_use` — as `ghidra_function` lists them — or a parameter by its `ordinal`. \
                    Never by Ghidra's own name for it (`iVar4`): those renumber. Two locals that share \
                    a storage and a first use cannot be told apart — a function holds one variable per \
                    storage — and naming either is refused; say what each is in the plate comment, and \
                    name the slot itself with `shared`: the whole storage takes one name, every use of \
                    it reads by that name, and the plate says which meaning each use carries. Use a \
                    neutral name there (`PcieSizeTooSmall`), never one of the meanings. A slot whose \
                    storage a parameter also holds is refused: name the parameter by ordinal. A slot \
                    that cannot be named whole — one use stays under another name — is refused too, \
                    and nothing is changed, rather than answered as applied. With `shared`, a `HASH:…` or `unique:…` storage is refused: it is the decompiler's own temporary, made afresh by each decompile, not a slot the module holds. Without `shared`, such a local is named and typed by its storage as any other. \
                    `type` alone types it and keeps the name. After any call, read the function again: a local's `storage` \
                    can change, and a type alone gives it a `HASH:` storage. `items` does several in \
                    one call, each in a transaction of its own: the answer lists what applied and why \
                    an entry did not. A name already held is answered with the holder — its kind, \
                    address, `storage` and `first_use` — and those rename the holder, even one the \
                    decompiler no longer shows (the answer then says `shown: false`); freeing the name \
                    is what lets the local take it. A thunk — `thunk_of` in `ghidra_function` — has no variables of its own: Ghidra keeps its target's, so naming one of its locals or parameters is refused; name them in the target. A `first_use` that is no longer the variable's is refused with what the storage holds now, since a retype can merge locals: list them again. A type the decompiler does not take is refused and nothing is changed — and so is one it records but cannot use, which the C marks `WARNING: Unable to use type for symbol` (a zero-hash temporary's, typically) — the refusal then says what to type instead: the call whose return it is, the pointer it is read through, the variable it is copied or cut from, or that it is computed and only a comment can say what it is; such a type already on the local is refused too, not answered `unchanged`. \
                    A wider type on a stack slot takes in the locals that lie wholly inside it: they are its \
                    fields now. `locals_removed` lists each local that went, with its storage, whether a review had \
                    named it (`named`) and `why`; `locals_hidden` lists a review's locals the function still has and \
                    the C printed before this call and prints no more. A named local it would cover only in part is refused. \
                    The answer says what `place` was named (parameter, slot, register, value, storage, leftover) \
                    and whether the C prints it (`shown`); a leftover is a variable of the function's table \
                    the C no longer uses. \
                    The answer gives the `type` the local holds after the call. A type it holds already, by the \
                    same name, is not written again; a call that changes nothing answers `unchanged` — while a typedef over \
                    the same base (`UINT64` for `ulonglong`) is applied, since the C prints its name.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "function": AgentSchema.string(
                        "The function's entry address; with `items`, the function they all belong to."),
                    "name": AgentSchema.string("The new name; leave it out to type only."),
                    "storage": AgentSchema.string("The local's storage, e.g. \"EAX:4\" or \"Stack[-0x18]:4\"."),
                    "first_use": AgentSchema.string("For a register local: the address of its first use."),
                    "ordinal": AgentSchema.integer("Or a parameter by its position, from 0."),
                    "type": AgentSchema.string("A C type for it, e.g. \"EFI_PEI_SERVICES **\"; on an 8051 `BYTE xdata *` says which memory a pointer points into (`xdata`, `idata`, `code`)."),
                    "shared": AgentSchema.boolean(
                        "Name the whole storage once, for a slot the decompiler shows as several "
                        + "variables; with this, `storage` alone names it and `first_use` is not given."),
                    "items": ["type": "array",
                              "items": AgentSchema.object([
                                  "name": AgentSchema.string("The new name; leave it out to type only."),
                                  "storage": AgentSchema.string("The local's storage."),
                                  "first_use": AgentSchema.string(
                                      "For a register local: the address of its first use."),
                                  "ordinal": AgentSchema.integer("Or a parameter by its position, from 0."),
                                  "type": AgentSchema.string("A C type for it.")
                              ]),
                              "description": "Several variables of the function in one call."]
                ], required: ["module", "function"]),
                annotations: .edit
            ) { call_ in
                let arguments = call_.arguments
                let module = try module(arguments)
                let function = try arguments.string("function")
                if let items = arguments["items"] {
                    guard case .array(let list) = items else {
                        throw AgentToolError("`items` is a list of variables.")
                    }
                    var requests: [JSONValue] = []
                    let taken = ["name", "storage", "first_use", "ordinal", "type", "shared"]
                    for (index, item) in list.enumerated() {
                        guard case .object(var fields) = item else {
                            throw AgentToolError("An item of `items` is an object.")
                        }
                        // A key the call does not take would be dropped without
                        // a word — the name sent never written, and an ok answer.
                        let unknown = fields.keys.filter { !taken.contains($0) }.sorted()
                        guard unknown.isEmpty else {
                            throw AgentToolError("Item \(index) of `items` has "
                                + unknown.map { "`\($0)`" }.joined(separator: ", ")
                                + ", which this tool does not take; an item takes "
                                + taken.map { "`\($0)`" }.joined(separator: ", ") + ". Nothing was written.")
                        }
                        fields["function"] = .string(function)
                        requests.append(.object(fields))
                    }
                    let payload = JSONValue.object(["items": .array(requests)]).encoded()
                    return try await answer {
                        try await backend.writeCall(module, "rename/variables", body: payload)
                    }
                }
                guard try arguments.optionalString("name") != nil || arguments.has("type") else {
                    throw AgentToolError("Give `name`, `type`, or both — or `items` for several variables.")
                }
                var body = try optional(arguments, ["function", "name", "storage", "first_use", "type"])
                if arguments.has("ordinal") { body["ordinal"] = .int(try arguments.integer("ordinal")) }
                if try arguments.bool("shared", default: false) { body["shared"] = .bool(true) }
                let payload = JSONValue.object(body).encoded()
                return try await answer { try await backend.writeCall(module, "rename/variable", body: payload) }
            },
            write("ghidra_signature", "set/signature", "Set a function's signature",
                  "Sets the C prototype of the function at `address`, the EDK2 way if wanted (`EFI_STATUS EFIAPI "
                  + "Foo (IN CONST EFI_PEI_SERVICES **PeiServices)`). Types the module lacks come from the EDK2 "
                  + "archive or from types a review defined. The name, the result and the parameters are what the "
                  + "text says; everything the call does not say stays as it was: the convention, places given by "
                  + "hand, the registers kept, `no_return`. The answer has the whole prototype twice, `before` and "
                  + "`after`, and `unchanged` where nothing had to be written. A convention is set by its word in "
                  + "the text; `EFIAPI` in a 32-bit module is `__cdecl`, as EDK2 defines it there. A function "
                  + "analysis left at `unknown` moves to the first convention that agrees with what its own RET "
                  + "takes off the stack, `convention_stays_unknown` says why none does, and `convention_disagrees` "
                  + "that the one it has does not. Places: without `storage` the parameters are where the module's "
                  + "compiler puts them. A 32-bit stack has no hole before a UINT64. In an 8051 module they are Keil "
                  + "C51's: the first three parameters by position, a byte in R7, R5, R3, two bytes in R6R7, R4R5, "
                  + "R2R3, a generic pointer in R1R2R3, four bytes in R4R5R6R7; the result in R7, R6R7, R1R2R3 or "
                  + "R4R5R6R7. What Keil passes in memory is refused with `storage_needed`, which names the "
                  + "parameter: read its place in the function's code and give `storage`, where a place in XDATA is "
                  + "its address and size (`0xF00787:1`). For a function no rule fits (a linker's clone that takes "
                  + "an argument in EDX, or returns through a pointer in ECX) give `storage`, one place per "
                  + "parameter as `ghidra_function` lists them (`[\"ECX:4\", \"Stack[0x4]:4\"]`), and `return_storage` "
                  + "(`EDX:4,EAX:4` for 64 bits, high part first, `void`); no dummy parameter is needed for a "
                  + "register the function does not read. Places given by hand stay at the next signature while the "
                  + "number and the sizes of the parameters are the same; otherwise the rule gives them again, and "
                  + "`storage_reset` says so. A convention that does not give such places is dropped (`convention_dropped` names one the text asked for), so the C "
                  + "prints none against them. `unaffected` names registers the function leaves as they were beyond "
                  + "what its convention keeps (`[\"EDX\"]` for a helper that never writes EDX): every caller's C then "
                  + "reads the value across the call. Claim it only from the function's instructions, every path, "
                  + "and the helpers it calls; `[]` takes it back. A function that never returns (a reset, a halt, a "
                  + "loop that waits for the watchdog) says so in the text (`__noreturn`, `_Noreturn`, "
                  + "`__attribute__((noreturn))`) or with `no_return`; its callers' C then stops at the call, and "
                  + "`callers_running_on` lists those whose body goes on. A thunk, one jump to another function, has "
                  + "its target's prototype: signing it signs the target, which `thunk_of` names; the name in the "
                  + "text is the thunk's own. A named local that lay where a parameter now is goes, and is in "
                  + "`locals_removed`. Refusals, after which nothing is changed: `invalid` (the text does not parse; "
                  + "the unknown type is named), `wrong_storage` (not one place per parameter, a size that is not "
                  + "its type's, one place twice), `storage_needed`, `name_taken` (a local or another function holds "
                  + "the name), `not_kept` (read back, the program does not hold what was asked).",
                  ["address": AgentSchema.string("The function's entry address."),
                   "signature": AgentSchema.string("The C prototype. On an 8051 Keil's word before the `*` says which memory a pointer points into: `BYTE xdata *Index` (`xdata`, `idata`, `data`, `code`); without one it is code, and `points_into` in the answer says so."),
                   "storage": .object(["type": "array", "items": .object(["type": "string"]),
                                       "description": "Where each parameter is, in order: \"EDX:4\", \"Stack[0x4]:4\"."]),
                   "return_storage": AgentSchema.string("Where the result is: \"EAX:4\", \"EDX:4,EAX:4\", \"void\"."),
                   "reason": AgentSchema.string("Why the signature is this one. Kept as `signature_reason`, apart from the name's reason."),
                   "unaffected": .object(["type": "array", "items": .object(["type": "string"]),
                                          "description": "Registers the function leaves unchanged beyond its convention: [\"EDX\"]; [] for none."]),
                   "no_return": AgentSchema.boolean("The function never returns to its caller; false takes it back.")],
                  required: ["address", "signature"]) { arguments in
                var body = try optional(arguments, ["address", "signature", "return_storage", "reason"])
                if arguments.has("storage") {
                    guard case .array(let places)? = arguments["storage"],
                          places.allSatisfy({ $0.stringValue != nil }) else {
                        throw AgentToolError("`storage` is a list of places, one string per parameter.")
                    }
                    body["storage"] = .array(places)
                }
                if arguments.has("unaffected") {
                    guard case .array(let registers)? = arguments["unaffected"],
                          registers.allSatisfy({ $0.stringValue != nil }) else {
                        throw AgentToolError("`unaffected` is a list of register names, e.g. [\"EDX\"].")
                    }
                    body["unaffected"] = .array(registers)
                }
                if arguments.has("no_return") { body["no_return"] = .bool(try arguments.bool("no_return", default: false)) }
                body["by"] = "agent"
                return body
            },
            AgentTool(
                name: "ghidra_comment",
                title: "Write a comment",
                description: """
                    Sets the comment of `kind` at `address`, replacing the one there; empty `text` \
                    clears it. A plate comment heads a function in the C; pre and eol comments show in \
                    the C too. A comment is printed where the decompiler prints the instruction it sits \
                    on: a step folded into one expression (`&&`, a nested call) may show at the start of \
                    that block, or not at all — so a step is safest at the first instruction of its block, \
                    and the plate carries what the body cannot show. `items` writes several in one call, \
                    each in a transaction of its own.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "address": AgentSchema.string("The address."),
                    "text": AgentSchema.string("The comment; empty clears it."),
                    "kind": AgentSchema.choice(["pre", "post", "eol", "plate", "repeatable"], "Default \"pre\"."),
                    "items": ["type": "array",
                              "items": AgentSchema.object([
                                  "address": AgentSchema.string("The address."),
                                  "text": AgentSchema.string("The comment; empty clears it."),
                                  "kind": AgentSchema.choice(["pre", "post", "eol", "plate", "repeatable"],
                                                             "Default \"pre\".")
                              ], required: ["address", "text"]),
                              "description": "Several comments in one call."]
                ], required: ["module"]),
                annotations: .edit
            ) { call_ in
                let arguments = call_.arguments
                let module = try module(arguments)
                if let items = arguments["items"] {
                    guard case .array(let list) = items else {
                        throw AgentToolError("`items` is a list of comments.")
                    }
                    for item in list {
                        guard case .object = item else {
                            throw AgentToolError("An item of `items` is an object.")
                        }
                    }
                    let payload = JSONValue.object(["items": .array(list)]).encoded()
                    return try await answer { try await backend.writeCall(module, "set/comments", body: payload) }
                }
                guard arguments.has("address"), arguments.has("text") else {
                    throw AgentToolError("Give `address` and `text` — or `items` for several comments.")
                }
                let body = try optional(arguments, ["address", "text", "kind"])
                let payload = JSONValue.object(body).encoded()
                return try await answer { try await backend.writeCall(module, "set/comment", body: payload) }
            },
            write("ghidra_function_extend", "function/extend", "Extend a body cut short",
                  "Extends the body of `function` to `end` (exclusive), for a body the analysis ended at an "
                  + "instruction it took for the end of the flow, such as INT1: the last instruction is set "
                  + "to fall through and the following instructions join the body. Refused when a function "
                  + "holds part of the range or the range is not whole decoded instructions.",
                  ["function": AgentSchema.string("The function, by entry or any address inside it."),
                   "end": AgentSchema.string("The first address past the new body.")],
                  required: ["function", "end"]) { arguments in
                try optional(arguments, ["function", "end"])
            },
            write("ghidra_redecode", "redecode", "Decode a range of code again",
                  "Decodes the instructions in [`start`, `end`) again from `start`, in the mode already "
                  + "there: the correction for a boundary the analysis got wrong, where it decoded from a "
                  + "byte inside an instruction. An instruction reaching into the range goes too. The answer "
                  + "lists the `instructions` now there and the `functions` whose bodies were fixed. A "
                  + "function whose entry now falls inside an instruction was cut at a false boundary: one "
                  + "Ghidra named is removed (`functions_removed`), one a review named stays and is reported "
                  + "(`entries_inside_instructions`) for `ghidra_function_delete` or `ghidra_function_merge`. "
                  + "Defined data in the range is refused: clear it first. The equates and the flow and "
                  + "fall-through overrides on the instructions there are put back on each instruction decoded "
                  + "again at the same address with the same mnemonic; `marks_lost` lists what had no such "
                  + "instruction to go back on. For 16-bit code in a 32-bit module use `ghidra_code_mode`. "
                  + Self.othersText,
                  ["start": AgentSchema.string("The address the true instruction starts at."),
                   "end": AgentSchema.string("The first address past the range: [start, end)."),
                   "reason": AgentSchema.string("What shows the boundary was wrong.")],
                  required: ["start", "end"]) { arguments in
                try optional(arguments, ["start", "end", "reason"])
            },
            write("ghidra_code_mode", "set/code-mode", "Read a range as 16-, 32- or 64-bit code",
                  "Reads the code in [`start`, `end`) as 16-bit, 32-bit or (in an X64 module) 64-bit x86. "
                  + "A 32-bit module holds 16-bit code at its reset vector (real mode, before the switch "
                  + "to protected mode), which Ghidra decodes as 32-bit and so gets wrong: overlapping "
                  + "instructions, nonsense C. An X64 module holds 16- and 32-bit code where a processor "
                  + "starts or resumes (an AP's startup, S3 resume) and decodes it in long mode; 64 reads "
                  + "a range as long mode again. The instructions in the range are cleared and decoded again from `start` in the "
                  + "given size, without leaving the range; functions there get their bodies fixed, and the "
                  + "bytes an instruction reaching past `end` held are decoded again in the mode there. "
                  + "Equates and flow overrides come back as with `ghidra_redecode`; `marks_lost` lists "
                  + "what could not. "
                  + "Addresses stay offsets: real-mode segments are not modelled, so a `cs:[F490h]` "
                  + "operand names F490h, not where it lands. `ghidra_disassembly` marks an instruction "
                  + "decoded in another size than the module's with `bits`. Defined data in the range is refused: clear it first. "
                  + Self.othersText,
                  ["start": AgentSchema.string("The first address of the code, e.g. \"0x9DFE6E0\"."),
                   "end": AgentSchema.string("The first address past it: the range is [start, end)."),
                   "bits": ["type": "integer", "enum": [16, 32, 64],
                            "description": "The operand and address size; 64 only in an X64 module."],
                   "reason": AgentSchema.string("Why, in a few words: what shows the code is 16-bit.")],
                  required: ["start", "end", "bits"]) { arguments in
                var body = try optional(arguments, ["start", "end", "reason"])
                let bits = try arguments.integer("bits")
                guard bits == 16 || bits == 32 || bits == 64 else { throw AgentToolError("`bits` is 16, 32 or 64.") }
                body["bits"] = .int(bits)
                body["by"] = "agent"
                return body
            },
            write("ghidra_equate", "set/equate", "Name a constant in an instruction",
                  "Names a constant an instruction holds — an I/O port (`PCI_CONFIG_ADDRESS` for 0xCF8), "
                  + "an MSR or register index, a magic value — as a Ghidra equate on that operand; the "
                  + "disassembly and the C show the name instead of the number, also where the number "
                  + "reaches an `out()` through a register. `value` picks the immediate operand that holds it, never a displacement in `[reg+1]`; "
                  + "`operand` picks one by index instead, and is how a displacement is named. Empty `name` removes it. One name stands for "
                  + "one value: a name already used for another is refused. A number the code computes "
                  + "(`ADD DL,4` to reach 0xCFC) is in no operand and gets a comment instead. "
                  + "Give every name an `enum` that groups it (`FCH_IO_PORT`, `AMD_MSR`, `LPC_DECODE_BITS`) "
                  + "and a `comment`: what the name stands for and where that is known from (a spec and "
                  + "its section, a coreboot or EDK2 header, the PPR, or `not confirmed`). The app shows "
                  + "the comment when the reader clicks the name, and the enum is shared with the next "
                  + "module reviewed, so a name given once brings its comment along: later, `name` and "
                  + "`enum` are enough. One value has one name in an enum. Instead of `address`, `functions` with "
                  + "`value` names that value wherever those functions hold it as an immediate operand; the answer "
                  + "lists `applied`, each address with its instruction, `skipped` operands, which keep another name they already have, `not_immediate`, where those functions hold the value as an address, and `stack_adjust`, where an immediate only sizes the stack frame (`push25 s0,0x0`, `sub esp,0x20`); neither is named. A small value is held by unrelated instructions too: "
                  + "`dry_run: true` answers the same and writes nothing, so read the instructions first and name by `address` where only some are meant. `items` takes several operands in one call, each `address` with its own `operand`, `value` or `name` over the call's own, all or none; that is the way to name a displacement in many places. `in_c` says whether the function's C now prints the name, `not_in_c` lists the names of `items` it does not: an equate stands on the instruction, and the C can print something else, such as an enum member the operand's type chose. A constant the decompiler made of several operands — a UINT64 compared as two 32-bit halves, which the C prints as one 64-bit number — is held by no operand: give its whole `value` at either instruction and the name goes on the C's constant itself, the answer saying `in_c_only: true`; an empty `name` with that `value` takes it off.",
                  ["address": AgentSchema.string("The instruction's address."),
                   "functions": .object(["type": "array", "items": .object(["type": "string"]),
                                         "description": .string("Functions by entry address, instead of `address`; needs `value`.")]),
                   "items": .object(["type": "array",
                                     "items": AgentSchema.object([
                                         "address": AgentSchema.string("The instruction's address."),
                                         "operand": AgentSchema.integer("The operand by its index, from 0."),
                                         "value": AgentSchema.string("Or the constant, to pick the operand that holds it."),
                                         "name": AgentSchema.string("Its name over the call's `name`."),
                                         "enum": AgentSchema.string("Its enum over the call's `enum`."),
                                         "comment": AgentSchema.string("Its comment over the call's `comment`."),
                                         "enum_comment": AgentSchema.string("Its enum's comment over the call's.")
                                     ], required: ["address"]),
                                     "description": .string("Several operands, each {address, operand or value, and optionally name, enum, comment}.")]),
                   "dry_run": AgentSchema.boolean("With `functions`: answer what would be named and write nothing."),
                   "name": AgentSchema.string("A C identifier, in the module's convention; empty removes it."),
                   "value": AgentSchema.string("The constant, e.g. \"0xCF8\", to pick the operand that holds it."),
                   "operand": AgentSchema.integer("Or the operand by its index, from 0."),
                   "enum": AgentSchema.string("The enum the name is a member of; made when missing."),
                   "comment": AgentSchema.string("What the name stands for and its source; replaces the member's comment."),
                   "enum_comment": AgentSchema.string("What the enum groups, e.g. \"FCH legacy I/O ports\".")],
                  required: ["name"]) { arguments in
                var body = try optional(arguments, ["address", "name", "value", "enum", "comment", "enum_comment"])
                if arguments.has("functions"), arguments.has("items") {
                    throw AgentToolError("Give `functions` or `items`, not both: one call names by one of them.")
                }
                if let functions = arguments["functions"] { body["functions"] = functions }
                if let items = arguments["items"] { body["items"] = items }
                if try arguments.bool("dry_run", default: false) { body["dry_run"] = .bool(true) }
                if arguments.has("operand") { body["operand"] = .int(try arguments.integer("operand")) }
                return body
            },
            write("ghidra_set_data", "set/data", "Name or type a datum",
                  "Names and/or types the datum at `address`, e.g. a GUID or a table. A name on an `EFI_GUID` "
                  + "datum is the GUID registry's name for its bytes (`guid_registry`): any other is refused with "
                  + "the registry's, and a GUID it does not hold is added first with `ghidra_guid_add`. An empty `name` removes "
                  + "the label there, a leftover under a type that now names the place. An empty `type` removes the datum at "
                  + "`address`, or the one it sits inside, and lists it in `data_cleared`: its bytes are left undefined, "
                  + "free for `ghidra_redecode` or `ghidra_function_create` (`undefined1` is a datum of its own). A type laid over decoded "
                  + "instructions is refused, naming them, unless `clear_code: true`: they go, the function "
                  + "holding them gives those bytes up, and `code_cleared` says so. An address outside the image, such as "
                  + "an MMIO register, takes a name without `type` (there are no bytes to type, and a type is refused) "
                  + "and `outside_memory` says so: the C prints it where the code uses "
                  + "that address, and `ghidra_data` and the artifact's symbols do not list it. Data the new "
                  + "datum overlaps, or sits inside, is cleared and listed in `data_cleared`; a datum it replaces "
                  + "at the same address is `replaced_type`. A name at a function's entry is refused: that is "
                  + "`ghidra_rename`'s. `prints_as_constant`: Ghidra's decompiler takes an address with under "
                  + "three bit transitions (0x1000, 0x3000, 0x3800) for a mask and prints `(EFI_GUID *)0x3000` "
                  + "whatever the datum is called — name it in an end-of-line comment where the code uses it. "
                  + Self.othersText,
                  ["address": AgentSchema.string("The address."),
                   "clear_code": AgentSchema.boolean("Remove instructions the type covers and shorten the body."),
                   "name": AgentSchema.string("Its name; empty removes the label."),
                   "type": AgentSchema.string("Its C type, e.g. \"EFI_GUID\" or \"UINT32[4]\", on an 8051 also `BYTE xdata *`; empty removes the datum.")],
                  required: ["address"]) { arguments in
                var body = try optional(arguments, ["address", "name", "type"])
                // A boolean, as the schema says: read as a string it was refused every time.
                if arguments.has("clear_code") { body["clear_code"] = .bool(try arguments.bool("clear_code", default: false)) }
                return body
            },
            write("ghidra_describe", "set/description", "Write the module's description",
                  "Writes the module's description — Markdown, what the module is for, how it works and how "
                  + "it is built — kept in the project and published with the review as an object of its "
                  + "own, which the app shows beside the code. With `section`, `text` replaces the body of "
                  + "that `## ` section only (added at the end if missing, or beside the section `before` or `after` names; either alone moves the section); without it, `text` is the whole "
                  + "description. Empty `text` is refused; `delete: true`, without `text`, removes the section "
                  + "named, or the whole description, and the answer says which in `removed`. With `section`, `old_text` and `new_text` change one string inside that section without sending the rest; refused unless `old_text` occurs there exactly once. Up to 256 KiB. The answer names "
                  + "the sections and the size, not the text: `ghidra_description` reads it. "
                  + "`origin` says whose code the module is — the category the app shows beside the module's "
                  + "name: `edk2` (the code matches EDK2), `edk2_modified` (an EDK2 base with the vendor's "
                  + "changes, its FILE_GUID kept or not), `amd` (AGESA), `intel` (FSP or reference code), "
                  + "`vendor` (the firmware vendor's or the board maker's own; `vendor` names it), `unknown`; "
                  + "`confidence` is `established` when the code was compared with the source or the origin is "
                  + "named in the module's own bytes, `inferred` otherwise, and `unknown` takes none. A FILE_GUID "
                  + "alone does not establish it. Given alone it changes nothing else; null removes it. It is "
                  + "published with the review, and agrees with the origin line in `What it is`. "
                  + descriptionFormat,
                  ["text": AgentSchema.string("The Markdown: the whole description, or one section's body without its heading."),
                   "section": AgentSchema.string("The `## ` heading whose body `text` replaces, e.g. \"Execution flow\"."),
                   "before": AgentSchema.string("The section this `section` goes just before."),
                   "after": AgentSchema.string("The section this `section` goes just after."),
                   "old_text": AgentSchema.string("A string in `section` to change; it must occur there exactly once. Goes with `new_text`, takes no `text`."),
                   "new_text": AgentSchema.string("What `old_text` becomes; may be empty."),
                   "delete": AgentSchema.boolean("Removes the section named, or the whole description. Takes no `text`."),
                   "origin": [
                       "type": ["object", "null"],
                       "description": "Whose code the module is: `category`, `confidence`, and `vendor` for a `vendor` or `edk2_modified` module. Null removes it.",
                       "properties": [
                           "category": AgentSchema.choice(["edk2", "edk2_modified", "amd", "intel", "vendor", "unknown"],
                                                          "Whose code the module is."),
                           "confidence": AgentSchema.choice(["established", "inferred"],
                                                            "established: compared with the source, or named in the module's own bytes; inferred: concluded from strings, interfaces or linked libraries. Not for `unknown`."),
                           "vendor": AgentSchema.string("The vendor's name, e.g. \"Insyde\", for `vendor` and `edk2_modified`.")
                       ],
                       "additionalProperties": false,
                       "required": ["category"]
                   ]],
                  required: []) { arguments in
                var body: [String: JSONValue] = [:]
                if let origin = arguments.values["origin"] { body["origin"] = origin }
                if let text = try arguments.optionalString("text") { body["text"] = .string(text) }
                if let old = try arguments.optionalString("old_text") { body["old_text"] = .string(old) }
                if let new = try arguments.optionalString("new_text") { body["new_text"] = .string(new) }
                if let before = try arguments.optionalString("before") { body["before"] = .string(before) }
                if let after = try arguments.optionalString("after") { body["after"] = .string(after) }
                if try arguments.bool("delete", default: false) { body["delete"] = .bool(true) }
                if let section = try arguments.optionalString("section") { body["section"] = .string(section) }
                return body
            },
            write("ghidra_sibling_transfer", "sibling/transfer", "Carry a review to another build",
                  "Carries the last published review of `source`, another build of the same EC firmware, into "
                  + "this module at the places `ghidra_sibling_match` pairs: it creates the functions this "
                  + "module's analysis lacks, then writes the review's types, function names, signatures, "
                  + "parameters and locals, data and labels, equates, comments, groups, records (their address "
                  + "columns placed, each row's confidence kept, computed columns left out), interfaces, origin and description (its links "
                  + "placed); with `pairs` less, see below. A changed function gets only "
                  + "its name, its signature and a plate saying it changed: check it. Nothing this module already "
                  + "holds is overwritten — it is listed in `conflicts`; what it holds as the source has it counts "
                  + "in `already_there`. Between two EC modules the catalogue ties to one board, the shared types the "
                  + "source holds and a carried item names are taken into this module first; a copy an earlier "
                  + "carry wrote gives way, one changed since is a conflict. `unplaced` lists what has no single place here (inside a changed function, "
                  + "where the shift is unsettled). An address a carried comment or a name's reason names, and "
                  + "the review knows as one, is written as its place here (`comments_with_placed_addresses`: "
                  + "each change); `comments_naming_moved_addresses` lists the comments still naming the source's "
                  + "— one with no single place here, or a number in the image's range the review does not know "
                  + "as an address. The module remembers which "
                  + "revision it carried: a later run carries only what the source changed since. Functions only "
                  + "this module has are listed by ghidra_sibling_match, never deleted. `dry_run` answers what "
                  + "would be written and writes nothing. Nothing is published: publish when it reads right. "
                  + "Between two firmwares of one chip that are not builds of one another, and between any two 8051 modules, `pairs` places "
                  + "everything in place of the shift: `functions` rows {source_entry, target_entry, level: "
                  + "exact|ram|similar}, `data` rows {source_address, target_address} (RAM and image alike; the "
                  + "chip's registers stay where they are), and `instructions` by source entry, a list of "
                  + "[source, target] instruction addresses; a pair not among the instructions its two "
                  + "functions hold (the target's as last published) is left out (`instruction_pairs_left_out`; "
                  + "`target_bodies_unchecked` when the target has no published bodies, `target_bodies_from` when "
                  + "it holds writes not yet published). Inside an exact or ram pair only the stretch from the "
                  + "entry is placed by its distance; a later piece of a body in pieces is placed by `instructions`. "
                  + "An equate carries only where the target's operand holds the same number (`unplaced`: "
                  + "value_differs); one whose name is no C identifier is the source's defect (source_invalid). "
                  + "A function whose name is a conflict keeps it in its carried signature "
                  + "(`signatures_keeping_the_target_name`). "
                  + "exact and ram pairs carry whole — one whose bodies "
                  + "differ in length, or whose RAM `data` does not map, carries as similar (`downgraded`); a "
                  + "similar pair carries its name, signature and plate with a line saying to check it, and its "
                  + "comments only where `instructions` places them; with `similar: \"names\"` it carries its "
                  + "name, signature, parameters with their types and, by name alone, the locals this module "
                  + "holds in the same storage, and no plate, comment, equate or reason for its name; a datum "
                  + "carries its name and type and no comment, and no record row carries (`unplaced`: names_only, "
                  + "storage_differs, ambiguous_local, locals_unread; `left_by_names` tallies them). A plate an "
                  + "earlier full carry wrote stays until a reviewer replaces it. A local the target's function "
                  + "refuses is listed in `unplaced` as not_taken, with the owner's answer. Only the types the carried items name come "
                  + "with them; a datum's field or element is placed at the same distance from its datum's place, "
                  + "unless the two data differ in size (`data_size_mismatches`). "
                  + "A record carries row by row, each row an inference, its code lists without the items that "
                  + "have no place (`row_items_left_out`), an EC RAM offset placed through `data`; between "
                  + "boards gpio and smbus_peers are the board's wiring and do not carry; nor do a type named for the source's "
                  + "board (…_NM_D562) or holding one — a datum so typed carries its name — and the type and "
                  + "comments of a GPIO port register (`unplaced`: board_type, board_wiring). In any transfer a shared type "
                  + "whose library is another board's than this module's stays behind too, listed as other_board; "
                  + "what named it carries without it (board_type). The description "
                  + "and origin stay the "
                  + "module's own. A source address the pairs give no place is written with the source's board "
                  + "after it (\"0x23644 (NM-D562)\"). With `pairs` the source's description, groups, interfaces, origin "
                  + "and its records' status and notes are not carried (`not_carried` names those it has): write them here. Between two 8051 modules a bare "
                  + "number in a text that may name XDATA or the flash data area stays as the source has it, unless "
                  + "the text says CODE right before it (\"CODE 0xF239\"), or it is a link's address or stands in brackets "
                  + "after the name of the function there; `numbers_left_as_written` lists, by place, those "
                  + "the pairs give another place, as code or as XDATA, and names like FUN_CODE_a92c: read each. The answer adds `planned` (each write: what, place, its "
                  + "value), `levels`, `downgraded`, `not_in_pairs` (the source's items no "
                  + "pair reaches) and `comments_naming_unmapped_addresses`. A re-run with a grown list carries "
                  + "what is new; a pair given another target leaves what an earlier run wrote at the old one, "
                  + "and a pair whose level changed finds its earlier plate a conflict.",
                  ["source": AgentSchema.string("The SHA-256 of the build whose published review is carried."),
                   "dry_run": AgentSchema.boolean("Answer what would be written, and write nothing."),
                   "pairs": [
                       "type": "object",
                       "description": "Between two firmwares: functions, data and instructions, as above."
                   ],
                   "pairs_file": AgentSchema.string(
                       "In place of `pairs`, for a list too long to send: the name of a .json file holding it "
                       + "in the server's SiblingPairs folder, beside GhidraProjects. A name, no folder. Only an "
                       + "agent on the server's machine can put a file there; a remote client sends `pairs`. The "
                       + "whole answer is written beside it as <name>.result.json (<name>.dry-run.result.json for a "
                       + "dry run), and the call answers its counts: each list as its length, the reasons tallied."),
                   "summary": AgentSchema.boolean(
                       "Answer the counts only: each list as its length, the reasons tallied."),
                   "similar": AgentSchema.string(
                       "Between firmwares, what a similar pair carries: `full` (the default) its name, signature, "
                       + "plate and the comments `instructions` places; `names` its name, signature, parameters "
                       + "and the locals this module holds in the same storage, and nothing of the source's words: "
                       + "no datum's comment and no record row either. "
                       + "exact and ram pairs carry whole either way.")],
                  required: ["source"]) { arguments in
                var body: [String: JSONValue] = ["source": .string(try arguments.string("source"))]
                if let similar = try arguments.optionalString("similar") { body["similar"] = .string(similar) }
                if try arguments.bool("dry_run", default: false) { body["dry_run"] = .bool(true) }
                if let file = arguments.values["pairs_file"] { body["pairs_file"] = file }
                if try arguments.bool("summary", default: false) { body["summary"] = .bool(true) }
                if let pairs = arguments.values["pairs"] {
                    // An object a client sent as its JSON text is the object it spells.
                    if case let .string(text) = pairs,
                       let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)), case .object = parsed {
                        body["pairs"] = parsed
                    } else {
                        body["pairs"] = pairs
                    }
                }
                return body
            },
            write("ghidra_ec_reapply", "ec/reapply", "Bring an older EC module up to the EC pass",
                  "EC only: adds to a module created before these were part of creation the flash references "
                  + "past the image extent, their FlashRef_ labels and plates, the eflash_data block over the flash "
                  + "data area, and refs_past_extent in the facts; makes a shorter eflash_data block grow to the "
                  + "last flash address the code uses (block: grown, was_end), counting only a reference from an "
                  + "instruction the program holds (references_undecoded lists the others: once that code is decoded, call this again); removes a FlashRef_ label, its reference and plate "
                  + "an earlier rule made from a value the code never uses as an address, unless a review renamed it; "
                  + "on a Ghidra with nds32-standby-1 also disassembles the code after each standby and gives the "
                  + "functions it cut their whole body (standby_* in the answer); "
                  + "brings the register labels and the plates of single-interrupt ISRs the EC pass placed to the "
                  + "register and IRQ maps as they are now (IT8227E names from the firmware, IT8320 names marked "
                  + "unverified): a label is the pass's while it is IMPORTED and carries a name the map gives or gave "
                  + "that address (its # replaced: lines), a plate or a register's comment while it is word for word "
                  + "one the pass wrote; a label, plate or comment a review changed is kept and listed in `kept` (registers_renamed, registers_added, "
                  + "register_notes_refreshed, isr_plates_refreshed count the rest); "
                  + "on an 8051 module (ite-8051, ene-8051) only reads every Keil switch: the table after each call of "
                  + "?C?CCASE/?C?ICASE made data, its targets decoded and the call a switch in its function "
                  + "(keil_case_* in the answer); "
                  + "where gp has one value, moves the references the analysis made to the bare displacement of a "
                  + "gp-relative instruction, or of an access through a pointer an addi.gp made, to the address reached, "
                  + "and adds the missing ones (gp_references; what a review made or cannot be settled stays, "
                  + "gp_references_kept with why; gp_loops lists the accesses whose pointer steps in a loop); "
                  + "gives each switch that lacks cases of its table those cases, and lists them as "
                  + "`ghidra_function_create` does (`switches`, `switches_not_recovered`); "
                  + "touches nothing else; safe to repeat.",
                  [:], required: []) { _ in [:] },
            AgentTool(
                name: "ghidra_set_interfaces",
                title: "Record the module's interfaces",
                description: """
                    Records what the module installs, locates and is notified of, read from its code — the \
                    record the app shows in the module's popover and a dependency graph is built from, \
                    without reading the description. Each list given replaces that list; null takes the \
                    answer back; a list not given stays. An empty list is an answer: the module does none \
                    of that. A list left unanswered keeps the review short of complete. `installs`: \
                    InstallPpi, ReInstallPpi, a list handed over at entry; InstallProtocolInterface, \
                    InstallMultipleProtocolInterfaces, ReinstallProtocolInterface. `locates`: LocatePpi, \
                    LocateProtocol, HandleProtocol on a known GUID, outside the dependency expression. \
                    `notifies`: NotifyPpi, RegisterProtocolNotify, a protocol notify event. One call that \
                    installs a descriptor list gives one entry per GUID, all with the call's address. The \
                    dependency expression is not written here: the UEFI parser reads it from the FFS file. \
                    Each entry carries its `purpose`: why the module needs it and what it gives. Every entry is checked — the GUID's form, its name the GUID registry's (a GUID the registry \
                    does not hold is added first with `ghidra_guid_add`), the address a call in a function or a \
                    typed datum, a callback a function's entry — and one wrong entry refuses the whole call. \
                    Read back, each entry carries the registry's name, and `recorded_name` where an older record \
                    wrote another. The \
                    answer is the record, as `ghidra_interfaces` reads it.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "installs": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "guid": AgentSchema.string("The GUID, 8-4-4-4-12: \"0AE8CE5D-E448-4437-A8D7-EBF5F194F731\"."),
                        "name": AgentSchema.string("The GUID registry's name for it (`guid_registry`): \"gEfiPeiMemoryDiscoveredPpiGuid\"."),
                        "kind": AgentSchema.choice(["ppi", "protocol"], "A PPI or a protocol."),
                        "address": AgentSchema.string("Where the module supplies the GUID: the call, in the function that passes the GUID or its descriptor (to the service, or to a wrapper it calls), or the typed descriptor or list itself where no call of the module's holds it."),
                        "condition": AgentSchema.string("`always`, or when it happens: \"only on S3 resume\", \"only in recovery\"."),
                        "purpose": AgentSchema.string("One or two sentences: why the module needs this and what it gives — what the interface is used for here, and anything particular about its use (a field it reads, a second install, what a failed lookup leads to)."),
                        "method": AgentSchema.choice(["install", "reinstall", "handoff"], "install (InstallPpi, InstallProtocolInterface, InstallMultipleProtocolInterfaces; the default), reinstall (ReInstallPpi, ReinstallProtocolInterface), handoff (a list handed over without a service call: SecCore's to PeiCore, PeiCore's own).")
                    ],
                    "required": ["guid", "name", "kind", "address", "condition", "purpose"],
                    "additionalProperties": false
                ]
            ],
                    "locates": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "guid": AgentSchema.string("The GUID, 8-4-4-4-12: \"0AE8CE5D-E448-4437-A8D7-EBF5F194F731\"."),
                        "name": AgentSchema.string("The GUID registry's name for it (`guid_registry`): \"gEfiPeiMemoryDiscoveredPpiGuid\"."),
                        "kind": AgentSchema.choice(["ppi", "protocol"], "A PPI or a protocol."),
                        "address": AgentSchema.string("Where the module supplies the GUID: the call, in the function that passes the GUID or its descriptor (to the service, or to a wrapper it calls), or the typed descriptor or list itself where no call of the module's holds it."),
                        "condition": AgentSchema.string("`always`, or when it happens: \"only on S3 resume\", \"only in recovery\"."),
                        "purpose": AgentSchema.string("One or two sentences: why the module needs this and what it gives — what the interface is used for here, and anything particular about its use (a field it reads, a second install, what a failed lookup leads to)."),
                        "required": AgentSchema.boolean("true when the module stops or fails without it, false when it goes on.")
                    ],
                    "required": ["guid", "name", "kind", "address", "condition", "purpose", "required"],
                    "additionalProperties": false
                ]
            ],
                    "notifies": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "guid": AgentSchema.string("The GUID, 8-4-4-4-12: \"0AE8CE5D-E448-4437-A8D7-EBF5F194F731\"."),
                        "name": AgentSchema.string("The GUID registry's name for it (`guid_registry`): \"gEfiPeiMemoryDiscoveredPpiGuid\"."),
                        "kind": AgentSchema.choice(["ppi", "protocol"], "A PPI or a protocol."),
                        "address": AgentSchema.string("Where the module supplies the GUID: the call, in the function that passes the GUID or its descriptor (to the service, or to a wrapper it calls), or the typed descriptor or list itself where no call of the module's holds it."),
                        "condition": AgentSchema.string("`always`, or when it happens: \"only on S3 resume\", \"only in recovery\"."),
                        "purpose": AgentSchema.string("One or two sentences: why the module needs this and what it gives — what the interface is used for here, and anything particular about its use (a field it reads, a second install, what a failed lookup leads to)."),
                        "callback": AgentSchema.string("The entry of the function called.")
                    ],
                    "required": ["guid", "name", "kind", "address", "condition", "purpose", "callback"],
                    "additionalProperties": false
                ]
            ]
                ], required: ["module"]),
                annotations: .edit
            ) { call in
                let module = try module(call.arguments)
                var fields: [String: JSONValue] = [:]
                for list in ["installs", "locates", "notifies"] {
                    if let given = call.arguments.values[list] { fields[list] = given }
                }
                guard !fields.isEmpty else {
                    throw AgentToolError("Give installs, locates or notifies; an empty list is an answer, null takes one back.")
                }
                let payload = JSONValue.object(fields).encoded()
                return try await answer { try await backend.writeCall(module, "set/interfaces", body: payload) }
            },
            AgentTool(
                name: "ghidra_group",
                title: "Group the module's code",
                description: """
                    Makes, changes or deletes one group — the functions, global variables, types and \
                    enums of one subsystem (a power sequence, the flash data area, one device's driver), \
                    as a source file would hold them; the Code tab lists each group with its members. \
                    A thing usually joins its group as it is named: `group` in `ghidra_rename`, \
                    `ghidra_set_data`, `ghidra_type` or `ghidra_equate`. This call gives a group its \
                    `description` — what the subsystem does (null takes it out) — and moves members: \
                    `functions`, `variables` and `types` set a kind's members (entries, addresses, type \
                    names); `add` and `remove`, each an object of the same three lists, change them; \
                    `delete: true` deletes the group, its members then in no group. `name` is one line of \
                    at most 64 characters. A function must exist (an address inside it stands for it), a \
                    variable be a named global (`ghidra_set_data`), a type be the module's; a thing in \
                    both `add` and `remove` is refused. Functions and variables are kept by address, types \
                    by name: a type renamed leaves its group (`stale`) and joins again under its new name. A thing is in one group: one added here leaves the group it was in, and a \
                    group left empty is deleted. The answer is the group written, as `ghidra_groups` reads it \
                    (none once deleted), and by name the groups the write changed: `changed`, those a \
                    member left, `deleted`, those left empty or deleted. `ghidra_groups` reads them all.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "name": AgentSchema.string("The group's name, one line: \"FlashDataArea\"."),
                    "description": ["type": ["string", "null"],
                                    "description": "What the subsystem does; null takes it out."],
                    "functions": AgentSchema.strings("The group's functions, replacing them: entries, \"0x1E596\"."),
                    "variables": AgentSchema.strings("The group's variables, replacing them: addresses, \"0x80100\"."),
                    "types": AgentSchema.strings("The group's types and enums, replacing them: names."),
                    "add": ["type": "object",
                            "description": "Members to add: `functions`, `variables`, `types`, each a list."],
                    "remove": ["type": "object",
                               "description": "Members to take out: `functions`, `variables`, `types`, each a list."],
                    "delete": AgentSchema.boolean("true deletes the group; give only `name` with it.")
                ], required: ["module", "name"]),
                annotations: .edit
            ) { call in
                let module = try module(call.arguments)
                var fields: [String: JSONValue] = [:]
                for key in ["name", "description", "functions", "variables", "types", "add", "remove", "delete"] {
                    if let given = call.arguments.values[key] { fields[key] = given }
                }
                let payload = JSONValue.object(fields).encoded()
                return try await answer { try await backend.writeCall(module, "set/group", body: payload) }
            },
            AgentTool(
                name: "ghidra_set_record",
                title: "Write one of the module's records",
                description: """
                    Writes one record of the module's analysis profile (`ghidra_records` with `record` gives \
                    its columns), read from the code. `rows` replaces the whole table; `upsert` puts rows by \
                    key (a row whose key is recorded replaces it); `patch` changes recorded rows by key, only the \
                    columns given (null takes one out), the rest kept; `delete` takes rows by key, each an object \
                    of the key's columns. Every row carries `confidence` — `established` (the code shows it) \
                    or `inference` — and may carry a `note`. A code column takes an address inside a \
                    function, a data column an address in the module's memory; a ref names a row of another \
                    record by its key (a value, or an object of the key's columns), and one that names no row \
                    is a warning in the answer, not a refusal. A computed column is never written. `status`: \
                    `partial` (with a `note` saying what is left), `complete` (at least one row), `none` (no \
                    rows, with a `note` saying why); null takes the record back to unanswered and empty. \
                    Rows written to an unanswered record without a status make it partial, noted "review \
                    continues". In a record whose list groups its rows into branches (host commands by port \
                    pair), `branch_notes` gives a branch its own note — what the review covered and left out \
                    there — shown with that branch. `note` says what the record's rows cover, in a \
                    sentence; `not_checked` what the review has not checked yet, so the reader does not \
                    take the rows as whole there (a partial record needs one of the two). Every value is checked first and one wrong value refuses the whole call, \
                    naming it as `record[row i].column: expected …`.
                    """,
                inputSchema: AgentSchema.object([
                    "module": moduleProperty,
                    "record": AgentSchema.string("The record's id: \"irq_map\", \"ec_ram\"."),
                    "status": [
                        "type": ["string", "null"],
                        "enum": ["partial", "complete", "none", nil],
                        "description": "partial, complete or none; null takes the record back to unanswered."
                    ],
                    "note": AgentSchema.string("The record's note: what is left (partial), why there are none (none), what the rows leave out."),
                    "not_checked": AgentSchema.string("What the review has not checked yet in this record; null or empty clears it."),
                    "branch_notes": [
                        "type": "object", "additionalProperties": ["type": ["string", "null"]],
                        "description": "A note per branch, by its value (\"62/66\"); merged into the stored ones, null removes one."
                    ],
                    "rows": [
                        "type": "array", "items": ["type": "object"],
                        "description": "The whole table: each row its columns, `confidence` and an optional `note`."
                    ],
                    "upsert": [
                        "type": "array", "items": ["type": "object"],
                        "description": "Rows to put by key, replacing a row of the same key."
                    ],
                    "patch": [
                        "type": "array", "items": ["type": "object"],
                        "description": "Recorded rows by key, each the key's columns and only those to change; null takes a column out."
                    ],
                    "delete": [
                        "type": "array", "items": ["type": "object"],
                        "description": "Keys of rows to take out, each an object of the key's columns."
                    ]
                ], required: ["module", "record"]),
                annotations: .edit
            ) { call in
                let module = try module(call.arguments)
                var fields: [String: JSONValue] = ["record": .string(try call.arguments.string("record"))]
                for field in ["status", "note", "not_checked", "branch_notes", "rows", "upsert", "patch", "delete"] {
                    if let given = call.arguments.values[field] { fields[field] = given }
                }
                // A client holding the tool's schema from before a field was
                // added sends an object it does not know as its JSON text:
                // taken as the object it spells (issue 9b5f357e).
                for field in ["branch_notes", "rows", "upsert", "patch", "delete"] {
                    if case let .string(text)? = fields[field],
                       let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) {
                        switch parsed {
                        case .object, .array: fields[field] = parsed
                        default: break
                        }
                    }
                }
                guard fields.count > 1 else {
                    throw AgentToolError("Give status, note, not_checked, branch_notes, rows, or upsert/patch/delete.")
                }
                let payload = JSONValue.object(fields).encoded()
                return try await answer { try await backend.writeCall(module, "set/record", body: payload) }
            },
            write("ghidra_type", "type", "Define a type",
                  "Defines structures, unions, enums and typedefs from C in the module, shared with modules opened "
                  + "after the next publish. The text is read whole before anything is written: one that does not "
                  + "parse, or names a type nobody holds (`unknown_type`), changes nothing. It changes the types it "
                  + "defines and no other; a type it only names is the program's, else the shared one, else EDK2's. "
                  + "A type that came from EDK2 and is defined here becomes this module's own, in the same place, "
                  + "and every use of it follows (`edk2_replaced`): do it only where the code shows another layout. "
                  + "`definitions` tells of each type of the text whether it is `new`, `changed` or `unchanged`, and "
                  + "`unchanged: true` beside them that nothing was written. Write the tag: "
                  + "`typedef struct _NAME { … } NAME;`. Without `c`, "
                  + "`name` picks a type the module or its archives hold. `description` says what the type is "
                  + "and where its layout is known from; `comments` gives fields or enum members theirs — what "
                  + "each holds and its source. The app shows them when the reader clicks the type or a field; "
                  + "an empty comment removes one. A type defined again keeps its members' comments "
                  + "(`comments_kept` counts them, `not_kept` lists those of members that are gone), its "
                  + "description, its category (a shared type stays under /ByteRipper; `path` says where), an "
                  + "enum's width, and the equates of the members that stay (`equates_orphaned` lists the others). "
                  + "When its size changes, `resized` lists what holds it: data, laid out again; the structures "
                  + "around it; locals, whose storage stays until they are typed again. A datum with no room for the "
                  + "new size is refused (`overlap`) with what stands there. In an 8051 module a pointer names its "
                  + "memory as in a signature (`BYTE xdata *Buffer`), and bit fields are laid out "
                  + "from the least significant bit, as Keil C51 does — the first declared is bit 0 — and "
                  + "`bit_fields_from_lsb` names the structures so laid out. A comment written in the C beside a member "
                  + "— after it on its line, or on the lines before it — becomes that member's comment "
                  + "(`comments_from_c`), over a kept one; one no member takes is listed in "
                  + "`comments_not_placed`; `comments` is set last and wins. A type written inside another — a "
                  + "function pointer, a nested structure — is named `STRUCT_Field`, one with no field name "
                  + "`STRUCT_Part<offset>`; when the program already "
                  + "holds that function type with another prototype, the C's prototype replaces it, and the answer names "
                  + "it in `member_types_replaced`. A structure is laid out by the compiler spec "
                  + "unless the C says otherwise: `#pragma pack(1)` … `#pragma pack()` is how a packed record is "
                  + "written, and `size` beside the field offsets is how a wrong layout shows. "
                  + "`delete: true` with `name` removes a type the program holds — a probe or a mistake — so a "
                  + "publish cannot carry it; a type an archive holds is refused, and so is one still used by "
                  + "another type, a datum or a function's signature or locals, naming where. With `shared: true` and a "
                  + "`reason` it takes a type out of the shared review archive instead: a name that turned out "
                  + "false. The typedef and its tag go together, and it is refused while another archive type "
                  + "uses them, naming those. `names` in place of `name` withdraws several as one set — types "
                  + "that point at each other, which one at a time each refuse — refused only while a type "
                  + "outside the set uses a member. Who and why are recorded and shown by `ghidra_type_definition` "
                  + "(`withdrawn`). Modules that took the type keep their copy, but no module opened after it "
                  + "gets it, and a publish cannot bring it back — it reads as a `type_conflicts` entry whose "
                  + "origin says `withdrawn`, and no proposal overrides that. Owners already "
                  + "running hold their copy of the archive until they restart. `ghidra_type_uses` lists what "
                  + "still names it, to walk and correct. A program that holds a type keeps its own copy: `name` "
                  + "alone answers that one, never the shared one. "
                  + "A shared type is a library's, not a module's: `library` names it — the specification or reference "
                  + "code (edk2, amd, intel, toolchain), a published standard (standard:i8042, standard:smbus), the firmware vendor (insyde, ami, phoenix, byosoft), the laptop maker "
                  + "(lenovo, dell, hp, asus, acer, msi, getac, …), the ODM (compal, quanta, wistron, …), the chip "
                  + "or core vendor (ite, nuvoton, ene, andes, …), or board:<board> for what only one board's images share — beside "
                  + "the `c` that defines it, or with `name`. A publish shares no type without one (`type_library`); "
                  + "name only what you know. `take_shared: true` with `name` takes the shared type into the module "
                  + "— in place of the program's own copy wherever it is used (`taken_from_shared`) — as the "
                  + "library's: it is not this module's to offer back, each publish first brings it to the archive's "
                  + "version (`types_refreshed`), and in a UEFI module an edit of it here is refused (`taken_type`): "
                  + "change it with `ghidra_type_propose`. In an EC module the edit is kept and the type is the "
                  + "module's own from then on (`no_longer_shared`). What came with it is in `came_along`. A type of "
                  + "another board, or made of one, is refused (`other_board`), each named with its board and the way out. A type taken by its name is the same. Take a type another module wrote "
                  + "instead of defining it again; after an applied proposal, said on the ticket, nothing is to do.",
                  ["c": AgentSchema.string("The C text."),
                   "name": AgentSchema.string("Without `c`: the type to describe, comment or delete."),
                   "description": AgentSchema.string("What the type is, and its source."),
                   "size": AgentSchema.integer("With `c` defining enums: the width in bytes of each, 1 to 8 — 3 for a 24-bit value passed in three byte registers, which C cannot say. Without it a redefinition keeps the enum's width."),
                   "names": AgentSchema.strings("With `delete` and `shared`, in place of `name`: types withdrawn together as one set."),
                   "delete": AgentSchema.boolean("Remove the type `name` from the program. No `c` with it."),
                   "shared": AgentSchema.boolean("With `delete`: from the shared review archive, not the program."),
                   "take_shared": AgentSchema.boolean("With `name` alone: the shared review types' copy replaces the program's own wherever it is used."),
                   "library": AgentSchema.string("The library the type belongs to, with `c` or `name`: edk2, amd, intel, toolchain, standard:<name>, insyde, ami, phoenix, a laptop maker, an ODM, a chip or core vendor (ite, andes, …), or board:<board>. Required before a new type is shared."),
                   "revision": AgentSchema.string("With `c` and `library`: the library's older revision this type is "
                       + "as the module has it — the first release tag whose source has that layout (`edk2-stable202005`), or the difference where no tag is found (`before DllCharacteristics`); kept "
                       + "beside the current type under the same name, never found by the name alone. With "
                       + "`take_shared` and `name`: that revision, as `ghidra_type_definition` lists it in `revisions`."),
                   "reason": AgentSchema.string("With `shared`: why the name is withdrawn. Required, and recorded."),
                   "is": AgentSchema.string("With `shared`: the library's type the withdrawn name was invented for (`PEI_CORE_FV_HANDLE`). The name never enters the archive again, and a module holding it keeps it as unfinished work until what uses it is retyped."),
                   "comments": ["type": "object", "additionalProperties": ["type": "string"],
                                "description": "A comment per field or enum member, by its name."],
                   "display": ["type": "object", "description": .string(GhidraTools.displayWords)]],
                  required: []) { arguments in
                var body = try optional(arguments, ["c", "name", "description", "library", "revision"])
                if try arguments.bool("take_shared", default: false) {
                    guard body["c"] == nil, body["name"] != nil, !(try arguments.bool("delete", default: false)),
                          !(try arguments.bool("shared", default: false)) else {
                        throw AgentToolError("`take_shared` takes `name` alone: no `c`, `delete` or `shared`.")
                    }
                    body["take_shared"] = .bool(true)
                }
                let names = try arguments.strings("names")
                if !names.isEmpty {
                    guard try arguments.bool("delete", default: false), try arguments.bool("shared", default: false),
                          body["name"] == nil else {
                        throw AgentToolError("`names` goes with `delete` and `shared`, in place of `name`.")
                    }
                    body["name"] = .string(names[0])
                    body["names"] = .array(names.map { .string($0) })
                }
                if try arguments.bool("delete", default: false) {
                    guard body["c"] == nil, body["name"] != nil else {
                        throw AgentToolError("`delete` takes `name` and no `c`.")
                    }
                    body["delete"] = .bool(true)
                }
                if try arguments.bool("shared", default: false) {
                    guard try arguments.bool("delete", default: false) else {
                        throw AgentToolError("`shared` goes with `delete`.")
                    }
                    guard let reason = try arguments.optionalString("reason"),
                          !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw AgentToolError("Taking a type out of the shared archive needs a `reason`.")
                    }
                    body["shared"] = .bool(true)
                    body["reason"] = .string(reason)
                    if let what = try arguments.optionalString("is")?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !what.isEmpty {
                        body["is"] = .string(what)
                    }
                } else if arguments["is"] != nil {
                    throw AgentToolError("`is` goes with `delete` and `shared`: the library's type a withdrawn name is.")
                }
                guard body["c"] != nil || body["name"] != nil else {
                    throw AgentToolError("Give the type's `c`, or the `name` of one the module holds.")
                }
                if arguments["size"] != nil {
                    let size = try arguments.integer("size")
                    guard body["c"] != nil, (1...8).contains(size) else {
                        throw AgentToolError("`size` goes with `c` defining an enum, and is 1 to 8 bytes.")
                    }
                    body["size"] = .int(size)
                }
                if let comments = arguments["comments"] {
                    guard let members = comments.objectValue, members.values.allSatisfy({ $0.stringValue != nil }) else {
                        throw AgentToolError("Argument `comments`: expected an object of strings.")
                    }
                    body["comments"] = .object(members)
                }
                // Passed as given: the owner checks it strictly.
                if let display = arguments["display"] {
                    guard display.objectValue != nil else {
                        throw AgentToolError("Argument `display`: expected an object of field displays.")
                    }
                    body["display"] = display
                }
                return body
            }
        ]
    }

    static func publishTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_publish",
            title: "Publish the review",
            description: """
                Saves the module's program and stores its artifact and review document as the next \
                revision: every ByteRipper reading this store shows the new names. Publishing an unchanged \
                program is the same revision. `stale_links` lists links in comments and the description whose \
                text is a default name (`FUN_…`) while the target now has a real one: `at` and `kind` say \
                where, `name` is what the text should read; they are reported, not rewritten. `evidence` lists the \
                `edk2` library functions offered whose plate's `Evidence: <Function>, <path>:<line>` is not \
                the function's definition at edk2-stable202608: `no_evidence`, `unparseable`, \
                `file_not_at_tag`, `not_in_checkout`, or `not_definition` with `defined_at` where the file \
                defines it; a warning, the revision is stored. `evidence_checked` counts the functions \
                checked: with no `evidence`, every citation held. For a profile with records, `gates` \
                reports `records_answered`: `passed`, `unanswered` and `partial` (the gated records not yet \
                complete or none); a report, the revision is stored. The review's types \
                are shared by the registry's rule, and the store keeps the shared archive in versions: a \
                type new to it is added; the same type is nothing; an addition — an enum member, a real \
                name where the shared copy has a placeholder (`Unknown…`, `field_0x…`, `param_N`, a member \
                type Ghidra made up as `_func_N`), a placeholder over untyped bytes (`UINT8 Unknown04[24]`) cut \
                into fields inside it while every named field keeps its place and size — makes the next \
                version, `types_version`. Comments and \
                descriptions are the last publish's: this module's text for a type, a field or an enum member \
                replaces the shared one, and that is a version too. A type the archive holds differently in any other way \
                refuses the whole publish before anything is stored, naming each type and the module that \
                wrote the shared copy: `ghidra_type_definition` shows both; bring the module's type in line \
                with the shared one. Avoid changing what another review wrote unless the code proves it \
                wrong; when it does, propose the replacement with `ghidra_type_propose`: two other agents \
                agreeing apply it at the next publish, and the person can decide it in the console. A type this \
                module wrote into the archive itself, which no other module of its size holds — no published \
                review, no running program, no project with unpublished writes — is corrected without a vote: \
                the publish takes it and says so in `types_taken_as_origin`; with another holder the refusal \
                names it. A name withdrawn from \
                the archive does not refuse: it is listed in `type_conflicts`, its `type_conflict_origins` \
                saying `withdrawn`, and stays in this module only. So does an own type under a name the archive \
                holds as another board's, and a type made of it (`other_board <board> <the type it is for>`): give it this \
                board's suffix, or correct the library. \
                An EC module's types describe its board, so none of them refuses: one that says \
                anything else than the shared type of its name — another value, field, comment or \
                description — or holds such a type stays in this module only and is listed in \
                `type_conflicts`; only a new or an identical type is shared. \
                A function of the registry that became dirty — written on since it was bound — offers \
                itself to the registry, and needs no candidate mark. The publish decides for all at once. \
                New: `library.added`. The same review: `unchanged`; a new reason for the name or the signature with \
                nothing else changed is no new version and is not stored, and its row names it in `dropped`. A review that only adds to the entry \
                — a comment or a plate where it had none, a name or a type in place of a Ghidra placeholder, \
                an equate or a label it did not name — is the entry's next version, `updated`, whichever \
                version it was made on. A review that changes the function's name, its signature or \
                any text the entry holds replaces it: the whole publish is refused, nothing is stored, the \
                function stays dirty, and `conflicts` names the entry, its version, what would change and \
                the module that wrote it. Take the entry's text with `ghidra_library_apply` and \
                `take_text`, make the addition over it, and publish again — or, if the code proves the entry \
                wrong, propose this module's review with `ghidra_type_propose`, as for a shared type. An \
                entry whose current version this module wrote, which no other module of its size holds — no \
                published review linking it, no module one of its bodies came from, no project with \
                unpublished writes — is corrected without a vote, as a shared type is: the publish takes it \
                and says so in `library_taken_as_origin`; with another holder the refusal names it. A name \
                or type on a decompiler temporary, which only the C shows, is taken so only from a sole \
                holder; with other holders it stays in the module and never refuses the publish, named in \
                `library_kept_in_module` (the dry run too). A function \
                whose body the registry holds is linked to its entry first, as `ghidra_create` does, unless the \
                review declined it: it and its callers take the entry's name, and `library_linked` lists each \
                with the name it had; `own_text: true` says the project still holds a review's text of it, which \
                readers no longer see: offer it with `ghidra_library_candidate` or drop it with `take_text`. A function linked to an entry the facts now refute — its body, what it \
                calls or the data it reads is no longer that entry's, or the entry was taken out — becomes the \
                module's own, with the entry's text where the project held none: `library_unlinked` names each, \
                the entry's `version`, who wrote it (`by`) and `why`. A dry run lists both and changes neither. A \
                dirty function short of the \
                bar of a finished function is refused the same way. Each version names its `module` and \
                `reason` in the entry's history; `entry_reasons`, an object of entry id to why, says it \
                in the review's words, and an addition without one says what was added. \
                A success takes the candidate and dirty marks off what the registry took; nothing else \
                in the project changes, and what the project wrote on a function stays there. What the \
                revision stores of such a function is a link from the module to its registry entry. \
                By default the answer carries only what the publish changed; `full: true` adds the list of \
                entries it left as they were. `dry_run: true` answers the same without storing: the \
                artifact's counts, the revision it would become, the description's size, the type \
                conflicts with `types_refused` when they would refuse the publish (or `types_agreed`, the agreed proposals the publish would apply instead; a change of a held type is made the module's own first, and the merge after it still decides), `types_version` when the publish would make a new version of the shared types, `types_refresh` — what the publish does first to the types: held types whose name ended in `.conflict` given their own name back (`renamed`: `name`, `was`, how many `uses`) or left with it because the program has another type of that name (`set_aside`, with the uses of each: rename or delete the other), taken types the archive changed (`updated`, both texts) or no longer holds (`returned`), own copies the archive holds as another module's that it takes (`adopted`) or keeps as a migration proposal first (`diverged`, both texts); none for an EC module (`migration`) — with `before_type_steps: true` where there is any such step: the digests, `changed` and the revision number are then from before it, and the publish can store a revision where this says `changed: false` — and `library`, what the registry would do — with an agreed proposal's entries taken, named in `library_agreed`, or the author's own corrections in `library_taken_as_origin` — with the refusal in \
                `library_refused`. `snapshot_held: false`: another holder could write while this was read. \
                `warnings`: what could not be done of the publish, each with its `code`; the revision is stored. \
                `unfinished`: the revision is stored, and the project has still to follow from that step; \
                the module's next call does it, and writes are refused until it has, unless only `project` \
                (the store's copy of the project) is left. \
                The export is done, so it costs what a publish costs. Publishing is the point another host sees the work; the \
                owner also writes the program out when it idles out, is stopped or gets a signal — not \
                after every change — so only an owner killed outright or crashed loses what came after \
                the last publish. A long publish or dry run answers `publish_running` after 40 s and goes \
                on: repeat the same call at once, and it waits for the one that runs. `kept` marks the \
                answer of an earlier call that nobody received. `unpublished_writes` counts writes that \
                came after the publish read the program.
                """,
            inputSchema: AgentSchema.object([
                "module": moduleProperty,
                "dry_run": AgentSchema.boolean(
                    "Answer what a publish would store — counts, the revision, the conflicts — and store nothing."),
                "entry_reasons": .object([
                    "type": "object",
                    "additionalProperties": ["type": "string"],
                    "description": .string("Why this module adds to each entry this publish moves: an object "
                        + "of entry id to reason, kept in the entry's history. Optional.")
                ]),
                "full": AgentSchema.boolean(
                    "Answer with every entry the publish left as it was; by default only what changed.")
            ], required: ["module"]),
            annotations: .edit
        ) { call in
            let module = try module(call.arguments)
            let entryReasons = try Self.entryReasons(call.arguments)
            let full = try call.arguments.bool("full", default: false)
            if try call.arguments.bool("dry_run", default: false) {
                let reply = try await answer {
                    try await backend.publishPreview(module, entryReasons: entryReasons)
                }
                return full ? reply : Self.compactPublish(reply)
            }
            let options = GhidraHost.PublishOptions(entryReasons: entryReasons)
            let reply = try await answer { try await backend.publishModule(module, by: "agent", options: options) }
            return full ? reply : Self.compactPublish(reply)
        }
    }

    static func takeTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_take",
            title: "Take a module into work",
            description: """
                Takes the module into work: from now on only you write and publish it, through any number \
                of `ghidra_publish`, until you give it back with `ghidra_done` or an administrator closes \
                the lease. There is no term. Take it before the first write — a write without it is \
                refused — and reading needs nothing. A module another holder has in work is refused, \
                with the holder and since when. A lease an administrator closed is said at your next \
                call on the module: its unpublished changes are gone, the project is the last published \
                revision again, and taking the module again goes on from there. A refusal `writes_lost` says that \
                the last writes were lost with a Ghidra that ended without a save: the session that holds the \
                lease, never its subagent, takes the module again, `writes_lost` of the answer lists each lost \
                write with its place, kind and holder, and what was there is read and written again. Answers `holder` and \
                `since`, and `review`: the module's ticket on the review board, when it has one — its \
                state and the remarks still to be dealt with. `proposals_waiting` names the agreed proposals of the \
                module that its next `ghidra_publish` settles. `reports_to_confirm` counts the reports of this token that wait \
                for `ghidra_issue_confirm`. Give `agent`, your own name: the board \
                notes you as the module's reviewer, and another agent closes its ticket.
                """,
            inputSchema: AgentSchema.object(["module": moduleProperty, "agent": agentProperty], required: ["module"]),
            annotations: .edit
        ) { call in
            let module = try module(call.arguments)
            let agent = try call.arguments.optionalString("agent")
            return try await answer {
                let taken = await withReportsToConfirm(try await backend.takeModule(module), backend)
                guard var object = (try? JSONSerialization.jsonObject(with: taken)) as? [String: Any],
                      let ticket = try? await backend.tickets(.init(action: .reviewer, agent: agent, module: module.hex))
                else { return taken }
                if let review = reviewSummary(ticket) { object["review"] = review }
                return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? taken
            }
        }
    }

    static func doneTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_done",
            title: "Give the module back",
            description: "Publishes what the project holds and the store has not got, this session's changes or "
                + "an earlier session's, and gives the module back: it is no longer in work, and another "
                + "holder can take it. With nothing changed it publishes nothing. A publish the registry "
                + "refuses stores nothing and the module stays in work: `ghidra_publish` says what to do "
                + "about it. It publishes nothing for an agreed proposal alone: `proposals_waiting` names those that "
                + "wait, and `ghidra_publish`, with the module taken again, settles them. "
                + "With `discard`, nothing is published: the unpublished changes go, and the "
                + "project is the last published revision again. A long one answers `publish_running` after 40 s "
                + "and goes on: repeat the same call at once. `kept_in_work` says that writes came after it read "
                + "the program: its revision is stored, and the module stays in work. The module's owner stays up until it has "
                + "been idle for a while, so a read costs no start. `reports_to_confirm` counts the reports of this "
                + "token that wait for `ghidra_issue_confirm`.",
            inputSchema: AgentSchema.object([
                "module": moduleProperty,
                "discard": AgentSchema.boolean("Give the module back without publishing: its unpublished changes are dropped.")
            ], required: ["module"]),
            annotations: .edit
        ) { call in
            let module = try module(call.arguments)
            let discard = try call.arguments.bool("discard", default: false)
            return try await answer {
                await withReportsToConfirm(try await backend.releaseModule(module, by: "agent", discard: discard), backend)
            }
        }
    }

    static func forgetTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_forget",
            title: "Let a module's kept project go",
            description: """
                Lets go the kept Ghidra project of a module never published, held by you or by nobody: its \
                owner stops, and the project goes to the Trash with every change in it. The module opens \
                again from its bytes and is analysed afresh. For a program that cannot be put right.

                A module with a published revision is refused (`administrator_only`): its names, types and \
                comments would have to be written again, so ask an administrator, who does it in the \
                server's console. To drop unpublished changes only, call `ghidra_done` with `discard`: the \
                module goes back to its last published revision.
                """,
            inputSchema: AgentSchema.object(["module": moduleProperty], required: ["module"]),
            annotations: .edit
        ) { call in
            let module = try module(call.arguments)
            return try await answer { try await backend.forgetModule(module) }
        }
    }

    // MARK: -

    public static func module(_ arguments: AgentArguments) throws -> SHA256Digest {
        let text = try arguments.string("module")
        guard let digest = SHA256Digest(hex: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw AgentToolError("`module` is the SHA-256 of the module's bytes: 64 hex digits.")
        }
        return digest
    }

    /// The backend's JSON as the tool's answer; its refusal as a tool error
    /// the model reads.
    /// The lists `ghidra_function`'s `omit` may leave out.
    static let functionOmittable: Set<String> = ["locals", "leftovers", "comments", "equates", "parameters", "data_comments"]

    /// A function's answer cut to what was asked (issue e52b0972): lines of
    /// its C, and without the lists in `omit`, so a body with hundreds of
    /// temporaries reads within the answer bound.
    static func functionPart(_ value: JSONValue, cFrom: Int?, cLimit: Int?, omit: Set<String>) -> JSONValue {
        guard case .object(var body) = value else { return value }
        for key in omit { body.removeValue(forKey: key) }
        if cFrom != nil || cLimit != nil, case .string(let c)? = body["c"] {
            let lines = c.components(separatedBy: "\n")
            let first = max(1, cFrom ?? 1)
            let start = min(lines.count, first - 1)
            let end = min(lines.count, start + max(1, cLimit ?? lines.count))
            body["c"] = .string(lines[start..<end].joined(separator: "\n"))
            body["c_lines"] = .object([
                "from": .int(Int64(start + 1)), "count": .int(Int64(end - start)),
                "total": .int(Int64(lines.count)),
                "next": end < lines.count ? .int(Int64(end + 1)) : .null
            ])
        }
        return .object(body)
    }

    public static func answer(_ body: () async throws -> Data) async throws -> AgentAnswer {
        do {
            let data = try await body()
            guard let value = try? JSONValue.parse(data) else {
                return .text(String(decoding: data, as: UTF8.self))
            }
            return .json(value)
        } catch let error as GhidraHostError {
            throw AgentToolError(error.code.map { "`\($0)`: " + error.message } ?? error.message)
        }
    }
}

extension GhidraTools {
    /// `ghidra_type`'s `display`, apart: in the schema's literal it is more
    /// than the type checker will take in one expression.
    static let displayWords = "How the app shows a structure field's value read from bytes (an EC "
        + "flash log's record, for one), by field name; null removes one. Each is "
        + "{kind: number|enum|hex|text, unit: text shown after the value, scale and "
        + "offset: shown = raw * scale + offset, signed: two's complement, base: 10 or "
        + "16, none: raw values that mean no value, shown as nothing — whole numbers, one past "
        + "2^53 as hex text}. Only these keys, "
        + "each of its type; kind is required. The answer gives the type's `display`. "
        + "Without one a value shows in hex."
}
