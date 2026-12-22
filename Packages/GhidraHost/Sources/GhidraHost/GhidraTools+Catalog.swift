import AgentKit
import CodeAnalysis
import Foundation

/// The repository's catalogue as tools (`Design/CATALOG.md`, TOOL_CONTRACTS
/// §20, §20.1): `code_catalog` reads it, on every account's list;
/// `code_catalog_link` names a module's firmware, on the review accounts'.
extension GhidraTools {
    static func catalogTools(_ backend: GhidraBackend) -> [AgentTool] {
        [catalogTool(backend), catalogLinkTool(backend)]
    }

    static func arguments(_ call: AgentCall) -> Data {
        JSONValue.object(call.arguments.values).encoded()
    }

    public static func catalogTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "code_catalog",
            title: "Read the catalogue of reviewed firmware",
            description: """
                What firmware this server has reviewed, by board. With no argument: every board, each with \
                its firmware and their modules' counts by readiness, and `unknown`, the count of published \
                modules not yet tied to a board. A board's node is named by the board (`LA-L181P`), or by the \
                board and a model (`LA-L181P (Acer Nitro 5)`) where the board's firmware differ between \
                models. A firmware is named by its `version`, or, with none known, by `instance` ("BIOS dump", \
                "EC dump", or "Not identified": a dump whose modules differ from the board's other firmware \
                and that nothing named yet tells apart). `board` lists one board node's firmware with their \
                modules; `firmware` one firmware's modules; `module` (a SHA-256, or a prefix only one module \
                has) the firmware it stands under and the dumps it was made from; `unknown: true` the \
                published modules with no board. Each module has its `readiness`: `mechanical` (Ghidra's \
                analysis only), `partial` (a review begun) or `complete`. Give at most one of `board`, \
                `firmware`, `module`, `unknown`. A list comes in pages: pass `next` back as `after` until it \
                is null. It writes nothing.
                """,
            inputSchema: AgentSchema.object([
                "board": AgentSchema.string("A board node's `id`, as a list gave it."),
                "firmware": AgentSchema.string("A firmware's `id`, as a list gave it."),
                "module": AgentSchema.string("A module's SHA-256, or a prefix only one module has."),
                "unknown": AgentSchema.boolean("True: the published modules not yet tied to a board."),
                "after": AgentSchema.string("The `next` of the page before."),
                "limit": AgentSchema.integer("How many in a page: 1 to 200, default 50.")
            ], required: []),
            annotations: .init(readOnly: true, destructive: false, idempotent: true)
        ) { call in
            try await answer { try await backend.catalog(arguments(call)) }
        }
    }

    static func catalogLinkTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "code_catalog_link",
            title: "Name a module's board and firmware",
            description: """
                Names the board and firmware of the dump a module was made from, so the module stands in the \
                catalogue under its board (`code_catalog`). Call it when `ghidra_create`'s `catalog` has a \
                null `source.firmware` — the dump is not described — or carries `identify: true`. Give \
                `module`, and `device`: `board` always, and `vendor`, `model`, `version`, `chip` where they \
                are shown; or `firmware`, the id of a firmware already listed. `board` is required: where \
                nothing names it, do not call — ask the person (a subagent says so in its report). With \
                `identify: true` the dump's modules differ from the board's other firmware: name what tells it \
                apart, its `version` (the BIOS version string; for an EC build, what the person gives: the date \
                of the read, the BIOS version it came with, a label of theirs) or its `model`, or both. `word` \
                says where it comes from: `dump` (the dump's own bytes: an SMBIOS/DMI product name, a board \
                id, a version string; DMI names a model, seldom a board), `person` (the person said it in \
                this session) or `context` (the session's context: a note the person wrote to the document, \
                the person's words a brief passes on); a file's name and a sibling module are no evidence. \
                `quote` is the evidence, at most 200 characters, with the node or address for `dump`. A dump \
                the administrator described is corrected in the console (`described`); an agent's description \
                is replaced only with `word: person`. `withdraw: true` with `firmware` takes that link away, \
                only on the person's word. `dump` picks the module's source when it has several with no \
                firmware known.
                """,
            inputSchema: AgentSchema.object([
                "module": AgentSchema.string("The module's SHA-256, or a prefix only one module has."),
                "dump": AgentSchema.string("Which source, by its dump's SHA-256; needed when several have no firmware."),
                "firmware": AgentSchema.string("A listed firmware's id; or give `device`."),
                "device": AgentSchema.object([
                    "board": AgentSchema.string("The board, as its maker names it (NM-D562, LA-L181P). Required."),
                    "vendor": AgentSchema.string("The maker (Lenovo, Acer)."),
                    "model": AgentSchema.string("The model as it is sold."),
                    "version": AgentSchema.string("The firmware's version; none makes an instance."),
                    "chip": AgentSchema.string("The chip, where it matters (IT8227E).")
                ], required: ["board"]),
                "word": AgentSchema.string("`dump`, `person` or `context`."),
                "quote": AgentSchema.string("The evidence, at most 200 characters."),
                "withdraw": AgentSchema.boolean("True: the link to `firmware` is withdrawn, on the person's word.")
            ], required: ["module", "word", "quote"]),
            annotations: .init(readOnly: false, destructive: false, idempotent: true)
        ) { call in
            try await answer { try await backend.catalogLink(arguments(call)) }
        }
    }
}
