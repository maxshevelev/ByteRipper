import AgentKit
import CodeAnalysis
import Foundation

/// Agents agreeing a replacement of shared types and library registry
/// entries, as tools: the module's
/// holder proposes, other agents vote, and the module's next publish applies
/// an agreed proposal (`TypeProposalBook`).
extension GhidraTools {
    static func typeProposalTools(_ backend: GhidraBackend) -> [AgentTool] {
        [typeProposalsTool(backend), typeProposeTool(backend), typeVoteTool(backend), typeLibraryTool(backend)]
    }

    static func typeLibraryTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_type_library",
            title: "Name a shared type's library",
            description: """
                A shared type belongs to one library, as a library function does: the specification or reference \
                code (edk2, amd, intel), the firmware vendor (insyde, ami, phoenix, byosoft), the laptop maker, \
                the ODM, the chip vendor (ite, nuvoton, ene, …), or board:<board> for what only one board's \
                images share. With `bits` alone: the types of that shared archive — Ia32, X64, Nds32 or I8051 — \
                that have no library yet (`without_library`). With `names` and `library`: their library named, as \
                the archive's next version; the typedef and its structure go together, and a library named \
                before is replaced and recorded. No module is taken. Name only a library the type's source or \
                its uses show; a type you cannot place stays without one. A module's own new type gets its \
                library from `ghidra_type`, beside its `c`.
                """,
            inputSchema: AgentSchema.object([
                "bits": AgentSchema.choice(ContentStore.typeArchiveBits, "The shared archive: Ia32, X64, Nds32 or I8051."),
                "names": AgentSchema.strings("The types to name the library of."),
                "library": AgentSchema.string("Their library."),
                "reason": AgentSchema.string("What shows it: a header, a GUID, the modules that use it.")
            ], required: ["bits"]),
            annotations: .edit
        ) { call in
            let arguments = call.arguments
            let names = try arguments.strings("names")
            let library = try arguments.optionalString("library")
            if names.isEmpty != (library == nil) {
                throw AgentToolError("`names` and `library` go together; `bits` alone lists the types with no library.")
            }
            let request = GhidraHost.TypeLibraryRequest(bits: try arguments.string("bits"), names: names,
                                                        library: library, reason: try arguments.optionalString("reason"))
            return try await answer { try await backend.typeLibrary(request) }
        }
    }

    static func typeProposalsTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_type_proposals",
            title: "Read the shared-definition proposals",
            description: """
                Proposals to replace shared types and library registry entries, newest first. Each has the \
                module that proposes; the types, each as the module defines it (`module_c`) and as the shared \
                types hold it (`shared_c`), with the module that wrote the shared copy (`origins`); the \
                registry entries by id (`entries`), each with every field the module's review changes, as the \
                entry holds it (`held`) and as the module offers it (`offered`), and the module whose review \
                the entry is (`held_by`); the author's `reason`, the votes, and its \
                `state`: `open` (waiting, or held by an objection), `agreed` (\(TypeProposalBook.agreesNeeded) \
                agents other than the author agree and none objects: the module's next publish applies it), \
                `applied`, `rejected` (by the person), `withdrawn`. Without `id`: the proposals narrowed by \
                `state` and `module`, each with its types by name and its entries by id — the `fields` each \
                changes and their size in `bytes` — but no texts. With `id`: that proposal, the types' C \
                included, the entries as in the list. With `id` and `entry`: that entry's fields in full, \
                `held` and `offered` — read each before you vote. A verifier reads `state: "open"` for what \
                waits for its vote.
                """,
            inputSchema: AgentSchema.object([
                "id": AgentSchema.string("One proposal's `id`."),
                "entry": AgentSchema.string("With `id`: one registry entry's id, as the proposal lists it, for its fields in full."),
                "state": AgentSchema.choice(TypeProposalBook.State.allCases.map(\.rawValue), "Only proposals in this state."),
                "module": moduleProperty
            ]),
            annotations: .readOnly
        ) { call in
            let arguments = call.arguments
            let id = try arguments.optionalRecordID("id")
            let entry = try arguments.optionalString("entry")
            if entry != nil, id == nil { throw AgentToolError("`entry` reads one entry of the proposal `id` names.") }
            let request = TypeProposalBook.Request(action: id == nil ? .list : .read,
                                                   module: try arguments.optionalString("module"), id: id,
                                                   state: try arguments.optionalString("state"),
                                                   view: id == nil ? .summary : .proposal, entry: entry)
            return try await answer { try await backend.typeProposals(request) }
        }
    }

    static func typeProposeTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_type_propose",
            title: "Propose replacing shared types or registry entries",
            description: """
                When this module's publish is refused because it would replace shared types or library \
                registry entries (`library.conflicts`, or a link to an entry whose review differs), and the \
                shared definitions are the wrong ones: proposes this module's as the shared ones — every type \
                and every entry the publish would replace, in one proposal. Only the module's holder proposes, \
                with the module in work. The proposal keeps each type as the module defines it now and as the \
                shared types hold it, each entry's changed fields as the entry holds them and as this module \
                offers them, and `reason` — the evidence: the \
                instructions, offsets and callers that prove the module's layout and disprove the shared one. \
                Other agents vote with `ghidra_type_vote`. Once \(TypeProposalBook.agreesNeeded) agents other \
                than you agree and none objects, this module's next publish (`ghidra_publish`; a `ghidra_done` only when there are changes to publish) \
                replaces them — the types as the shared types' next version, each entry as its next version \
                with the reason and the voters in its history — provided the module still defines them as \
                proposed and nobody changed the shared ones meanwhile; otherwise it is refused as before, and \
                you propose again. With `c`, the proposal is a change of types this module took from the shared \
                types instead — the way a taken type is changed, since its copy cannot be edited: write it from the archive's \
                current C. An enum member it leaves out is refused; a comment or description it leaves out stays, named in \
                `kept`; `fields_gone` names the fields it drops. The modules that wrote the replaced definitions, and every other module \
                whose review uses them, then get a remark on their tickets. One live proposal per module, and per type: a refusal names the one in the way. \
                The person can agree or reject any proposal in the server's console. \
                With `change`, the proposal is a change of the registry itself instead, the only way one is \
                made: `take_out` takes the entry `id` out of the registry (or only its `body`) — its functions \
                are each module's own again; `restore` puts a taken-out `body` back, as `module`'s function \
                where `module` holds it — under `name`, the name its function has now, when another entry \
                took the old one since; `split` makes the `body` \
                an entry of its own under `name`. `module` is where the review found it; no lease is needed. \
                What the registry would refuse is refused before it is proposed. It is voted the same way, \
                and the server applies it the moment it is agreed — no publish waits for it; one the \
                registry no longer takes by then is closed as rejected, saying why. Answers with the \
                proposal's `id` and `state`, its types by name, its entries by id and its `change`, as \
                `ghidra_type_proposals` lists it. The whole rule is the review skill's "Changing a shared type".
                """,
            inputSchema: AgentSchema.object([
                "agent": agentProperty,
                "module": moduleProperty,
                "reason": AgentSchema.string("Why the shared definitions are wrong and this module's right: the evidence, with addresses."),
                "description": .object([
                    "type": .array([.string("string"), .string("object")]),
                    "additionalProperties": .object(["type": .string("string")]),
                    "description": .string("What a type is and its source file, as it should read: one text for the one "
                        + "type `c` defines, or an object, type name to text, for several. A type whose description alone "
                        + "changes is named in the object and need not be in `c`; `c` may then be left out. This module's own copy shows an "
                        + "agreed description from its next publish after the one that applied it.")
                ]),
                "change": AgentSchema.choice(["take_out", "restore", "split"],
                                             "A change of the registry itself, instead of this module's definitions."),
                "id": AgentSchema.string("With `change`: the entry, for `take_out` and `split`."),
                "body": AgentSchema.string("With `change`: one body key — the one taken out, restored or split off."),
                "name": AgentSchema.string("With `split`: the new entry's name. With `restore`: the name the entry comes back under, when its old one is taken."),
                "c": AgentSchema.string("Instead of what a publish would replace: the C of types this module took from "
                    + "the shared types (`take_shared`), as they should be — EDK2's field names, a corrected layout. "
                    + "Checked like a `ghidra_type` definition and kept as the owner prints it, nothing written; "
                    + "agreed, this module's next publish makes it the shared types' next version.")
            ], required: ["agent", "module", "reason"]),
            annotations: .edit
        ) { call in
            let arguments = call.arguments
            var change: LibraryChange?
            if let action = try arguments.optionalString("change") {
                guard let known = LibraryChange.Action(rawValue: action), known != .cite else {
                    throw AgentToolError("`change` is take_out, restore or split.")
                }
                change = LibraryChange(action: known, id: try arguments.optionalString("id"),
                                       body: try arguments.optionalString("body"),
                                       name: try arguments.optionalString("name"))
            } else if arguments.has("id") || arguments.has("body") || arguments.has("name") {
                throw AgentToolError("`id`, `body` and `name` go with `change`.")
            }
            let c = try arguments.optionalString("c")
            if c != nil, change != nil { throw AgentToolError("`c` and `change` are two kinds of proposal: give one.") }
            var request = TypeProposalBook.Request(action: .propose, agent: try arguments.string("agent"),
                                                   module: try arguments.string("module"),
                                                   reason: try arguments.string("reason"), view: .summary,
                                                   change: change)
            request.c = c
            if let said = arguments["description"], said != .null {
                if let object = Self.descriptions(said) {
                    var texts: [String: String] = [:]
                    for (name, value) in object {
                        guard let text = value.stringValue else { throw AgentToolError("`description` of \(name) is a text.") }
                        texts[name] = text
                    }
                    if texts.isEmpty { throw AgentToolError("`description` names no type.") }
                    request.descriptions = texts
                } else {
                    request.description = try arguments.string("description")
                }
                if change != nil { throw AgentToolError("`description` goes with types, not with `change`.") }
            }
            return try await answer { try await backend.typeProposals(request) }
        }
    }

    /// The object form of `description`, also as the JSON text some clients send.
    static func descriptions(_ said: JSONValue) -> [String: JSONValue]? {
        if let object = said.objectValue { return object }
        guard let text = said.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), text.hasPrefix("{"),
              let read = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else { return nil }
        return read.objectValue
    }

    static func typeVoteTool(_ backend: GhidraBackend) -> AgentTool {
        AgentTool(
            name: "ghidra_type_vote",
            title: "Vote on a shared-definition proposal",
            description: """
                Votes on a proposal to replace shared types or library registry entries \
                (`ghidra_type_proposals`). Read both definitions and check the author's evidence against the \
                code first — the module's instructions and those of the modules that use the shared type \
                (`ghidra_type_uses`) or link to the entry (`library_registry`). `agree` when the module's \
                layout is right; `object` with `text` saying what is wrong, with evidence: an objection holds \
                the proposal until you vote again. Object only to wrong evidence, never to hold a proposal \
                back; if the code does not settle it, do not vote. Every agent's vote counts the same, on the \
                server or through ByteRipper on any Mac; agents are told apart by `agent` alone, so vote under \
                one name. Your later vote replaces your earlier one. The author does not vote. `withdraw` is \
                the author's: it takes the proposal back. The whole rule is the review skill's "Changing a \
                shared type". Answers with the proposal as `ghidra_type_proposals` lists it: its `state`, `agrees` and `objections`.
                """,
            inputSchema: AgentSchema.object([
                "agent": agentProperty,
                "id": AgentSchema.string("The proposal's `id`."),
                "choice": AgentSchema.choice(["agree", "object", "withdraw"], "Your vote, or the author's withdrawal."),
                "text": AgentSchema.string("Why: required to object; a note otherwise.")
            ], required: ["agent", "id", "choice"]),
            annotations: .edit
        ) { call in
            let arguments = call.arguments
            let choice = try arguments.string("choice")
            var request = TypeProposalBook.Request(action: .vote, agent: try arguments.string("agent"),
                                                   id: try arguments.recordID("id"),
                                                   text: try arguments.optionalString("text"), view: .summary)
            if choice == "withdraw" {
                request.action = .withdraw
            } else {
                guard let value = TypeProposalBook.Choice(rawValue: choice) else {
                    throw AgentToolError("`choice` is agree, object or withdraw.")
                }
                request.choice = value
            }
            return try await answer { try await backend.typeProposals(request) }
        }
    }
}
