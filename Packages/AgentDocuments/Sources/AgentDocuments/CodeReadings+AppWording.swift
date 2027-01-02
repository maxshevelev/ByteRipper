/// `code_query` and `code_modules` in the app's words. Here and not in the app,
/// so that what they say at each level of access is tried with the rest of
/// `AgentAccess`.
public extension CodeReadings.Wording {
    /// The app's, which has Code panels to name.
    static let app = CodeReadings.Wording(
        query: """
            Read a module's stored code analysis. The module is the Code panel or tab given as \
            `document`; or a PE32/TE image `node` of a dump (`code_modules` lists the ones with an \
            analysis), its bytes hashed to find the analysis; or a `module` SHA-256, read from the store \
            alone. No panel needs to be open. `what` picks the list (default "functions"): \
            "functions"; one function's "instructions" (paged: `limit`, then `next` as `after`, until it is null) or decompiled "c"; a function's callers and \
            callees ("references"); the instructions that "uses" an address — who calls a function, \
            jumps to a label, or reads a global or a string; "strings"; "symbols", the named data — \
            GUIDs, service tables, interfaces; or "post_codes", the values written to port 0x80 (what a \
            POST card shows), each at the call that supplies it, with the functions it passes through \
            (`via`) — `search` narrows by value — and, last, the writes whose value or port the code does \
            not say (`unresolved`). From the code index the store keeps with the analysis — no function's code is read: \
            "usages" of a `name` (a function, a global, a type, a constant, `Type.field` or `Function:local`), \
            each place a function or a node with its line and text, by kind — defined, called_by, written_by, \
            read_by, used_by — with `counts`; its "definition"; and "nodes", the module's types, tables, groups \
            of variables and peripherals as C, listed, or one node's C by `name`. And "description", the module's published description (Markdown), no Ghidra started: `parts`, whose `text` put together in order is the whole, each with its `section`; `sections` with their `bytes`, and the `revision` that published it. A function's `name_source` says where its name came \
            from: DEFAULT is Ghidra's FUN_ placeholder, ANALYSIS a name the UEFI pass read from the \
            module (`name_reason` says from what), IMPORTED the image's own. `review_level` is how far the review has got — full, partial, \
            decompiled, library or no_body; null in an analysis made before it was recorded — and \
            `review_gaps` what keeps it from full: name, plate, comments, params, locals, c (a body that did not decompile), as the last publish recorded them, so a write shows in them only at the next publish; `text: "registry"` on a row or a C says it reads as its registry entry (`text_unavailable` when its entry could not be read), and `publisher_addresses` lists names there that still carry the address of the module the entry came from; `full` is a mechanical bar on those fields, not a judgement of the function: it does not look at a comment on data, at a placeholder on a register or `HASH` (that is `temporaries`), or at whether a type is right; `temporaries` \
            the placeholder names its C still prints (uVar1, in_ECX), reported only: not a gap, and a library \
            function can hold them, so a clean row does not mean the locals are named; a library \
            function's `library_kind` whose library it is — edk2, amd (AGESA) or intel (FSP/RC) — and \
            `library_entry`, the registry entry a link reads from: `id` and `version`; null for a function of the module. `text: "registry"` says the name, signature and C are the entry's. The answer to `what: "functions"` also carries `library`: how many `links` the module holds, of each kind (`edk2`, `amd`, `intel`), how many entries hold this module's body as their source (`installed`), and how many still print a placeholder name (`with_temporaries`). \
            `live` says whether an owner has this module's program open — the `ghidra_*` tools read that program, \
            `code_query` reads the stored analysis — and, while it does, `unpublished_writes` whether the program \
            holds writes the store has not got: publish to bring them across. Addresses come twice: \
            `entry`/`address` is Ghidra's virtual address, `offset` the same byte's offset in the \
            module, the number the hex view shows (none when read by `module` alone). To show the \
            person a function, `open_code`; to leave a note on it, `annotate` with `function`. These \
            are stored observations, not a live disassembly; the C is Ghidra's reading of the \
            instructions, not the source. `interfaces` is what it installs, locates and is notified of, as `code_modules` gives it. `origin` is whose code the module is, as its review set it \
            (`ghidra_describe`'s `origin`).
            """,
        modules: """
            The PE32/TE modules of a dump that have a stored code analysis: their image `node`, name, \
            the analyses (`recipes`, newest first), how many functions the newest found, and `origin`, whose code the module is as its review set it (`category`, `confidence`, `vendor`; null while unset); `interfaces`, what the module installs, locates and is notified of as its review recorded it (`ghidra_set_interfaces`: `installs`, `locates`, `notifies`, each null while unanswered, and `unanswered`; null while it has recorded none); and `depex`, the dependency expression of the FFS file that holds the image, read from the dump (`expression`, `guids`; null where the file has none). The modules \
            are found by their bytes — the same module in another dump has the same analysis — \
            including those inside compressed sections, which are opened for it: seconds on a large \
            image the first time. Read one with `code_query`, show it with `open_code`. The list comes in pages, in tree order, `total` modules in all: at most `limit` on a page, fewer when the answer would pass its size bound; pass `next` back as `after` until it is null.
            """,
        queryDocument: "A Code panel or tab, or the dump the module is in. Default: the focused one.",
        modulesDocument: "The dump. Default: the focused one.",
        missingNode: { named in
            "\(named) is not a Code panel. Give the module's image `node` in it — "
                + "`code_modules` lists the ones with an analysis — or a `module` SHA-256."
        })
}
