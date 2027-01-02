---
name: ghidra-review
description: The rules every firmware review in Ghidra follows, whatever the module — what a review is for, taking a module and publishing it, names, structures, comments, groups, the module description, library functions, shared definitions, and what a finished function looks like. Read before reviewing or checking any module through ByteRipper's `ghidra_` tools, together with the rules of its kind: `ghidra-uefi` for a PEI or DXE module, `ghidra-ec` for an embedded controller's firmware.
---

# A firmware review in Ghidra

A review turns one module of firmware into C that reads like its source. It is
made through the `ghidra_` tools of ByteRipper's MCP server, in a Ghidra
project the server keeps for the module, and published into the code store.

Read this first, then the rules of the module's kind:

| the module | its rules |
|---|---|
| a PE32 or TE image of a UEFI dump: a PEIM, a DXE or SMM driver | `ghidra-uefi` |
| an embedded controller's firmware, kind `EC` | `ghidra-ec` |

`ghidra_profile` names them for a module the server already has (`skill`).
Never carry one kind's rules over to the other. Where the kind's rules and
these disagree, the kind's win.

| reference | what it holds |
|---|---|
| `reference/ghidra.md` | the review tools by task, constants and equates, import rules, pitfalls |
| `reference/description.md` | the module description: sections, Markdown, links, origin |
| `reference/library.md` | the library registry and the shared definitions in full: links, entries, additions, proposals, votes |
| `reference/code-artifact.md` | the stored artifact's schema, queries and limits |
| `reference/cas.md` | the code store, its command line, and the analysis server |

## What a review is for

A review explains how the firmware works, so that it can be repaired. Its
aims are:

- how the parts work together: who offers a service, who uses it, and what a
  part waits for before it runs;
- the order of initialization, and where a board can stop on the way;
- what the codes and states a technician sees mean, and which step of the code
  produces each one;
- a decompiled code base, named, typed and commented, from which an AI agent
  can answer questions about how this firmware works, for diagnostic repair
  of the machines it runs on.

Finding weak points is not an aim. A review does not look for
vulnerabilities, ways to break in, or ways to get around the firmware's
protections or gain access the owner of the machine has not given. A security
mechanism is reviewed for what it does and how its failure shows on the bench,
like any other code. A defect the code shows is noted as a fact about the
code, with what it means for a repair (rule 6). How it could be exploited is
never worked out, and a review that has drifted there is cut down to the fact.

## 1. Find the module

The server must be running: the app with **Settings ▸ Agent** on, or
`byteripper-server`. `documents` lists what is open; with a headless server,
name the `document`. The name a review gave a module is in `ghidra_modules {module}`.

A `find_bytes` match in a node carries `body_offset` (from the body, what
the node reader, `uefi_node_data`, reads by default) and `node_offset` (from the node's first
byte, part `all`). The wrong one reads other bytes with no error.

- **F1.** Make every "only here" or "no other module holds it" claim from a `find_bytes` with `node: "root"`, never from one without a node.
  Why: without a node only the raw image is searched; compressed modules are invisible, so zero matches proves nothing.
- **F4.** Copy a module's full SHA-256 from a tool answer, never rebuild it from a short form.
  Why: ticket tools accept an unknown SHA and open a stray ticket; an answer with no `name` and no `reviewer` means the SHA was wrong.
- **F5.** Compare a body with a sibling module through `find_bytes {node: "root", hex}` or `code_query {module, what: "instructions", function}` on the sibling's stored analysis.
  Check first that the document holds this module's own bytes: a chip read and a BIOS image of one board can hold different builds.
  Why: a compressed module defeats a document-wide search; reading the store needs no lease.

## 2. Open, take, publish

`ghidra_create` takes the image `node` and `document` (or `module`, its
SHA-256, for one opened before); the server sends the bytes. Note the owner
`build` and the `library` block of its answer. Each module has one kept
project; every change reaches the store only by a publish.

Read with `ghidra_functions`, `ghidra_gaps`, `ghidra_function` (C, parameters,
locals with storage, `leftovers`), `ghidra_disassembly`, `ghidra_xrefs`,
`ghidra_data`, `ghidra_strings`, `ghidra_type_definition` (the program's,
the shared archive's and EDK2's form of a type, and whether they agree),
`ghidra_type_uses`, `ghidra_description`. Write with
`ghidra_rename` (functions), `ghidra_label` (branch labels), `ghidra_function_create`
/ `_delete` / `_merge` / `_extend`, `ghidra_flow_override`, `ghidra_rename_variable`,
`ghidra_function_locals_reset`, `ghidra_signature`, `ghidra_type`,
`ghidra_set_data`, `ghidra_comment`, `ghidra_equate`,
`ghidra_describe`, `ghidra_group` (`ghidra_groups` reads them),
`ghidra_library_candidate`, `ghidra_library_apply`. `reference/ghidra.md` has
each by task.

`ghidra_take` comes before the first write; only the holder writes and
publishes, through any number of `ghidra_publish`, until `ghidra_done` gives it
back. Reading needs no lease. An administrator can close a lease from the
console: unpublished work is dropped and the next call says so. Never review in
a Ghidra window of your own: nothing there reaches the store, and its lock keeps
the owner out.

- **G1.** Publish before a pause, a server update or the end of a session. When a call answers `writes_lost`, the session that holds the module, never its subagent, takes it again (`ghidra_take`), passes the places it names on to whoever wrote them, reads those places and writes what is missing again (TOOL_CONTRACTS §2.2 W1 to W3).
  Why: a write is saved within ten seconds, so a crash can lose the last ones; the server names them and refuses further writes until the holder has seen them.
- **G1a.** After a call was interrupted (the turn stopped, the agent stopped, the client gave up), do not assume it was undone: a write, a transfer, a publish or a done that the server had begun runs to its end, whole, and its answer is lost (TOOL_CONTRACTS §4 M15). Before writing there again, read every place the call named, `ghidra_unpublished`, and the lease and revision with `ghidra_modules`. After an interrupted transfer run a dry run of `ghidra_publish` first: once it has answered, the places are final. An interrupted publish or done is called again. A transfer cannot be stopped halfway, so read its dry run before you start it.
  Why: a delete, a merge or a create repeated after it was done is refused, and looks like a fault of the server.
- **G2.** Prefer a plain `ghidra_publish` or `ghidra_done` over `discard: true`. After a discard, check names, types and links came back before writing again.
  Why: a discard can move the kept project to the Trash; the next open rebuilds only what was published.
- **G3.** Do not expect a `ghidra_done` with no writes to make a revision or refresh the stored C. Where `ghidra_take` or `ghidra_done` names `proposals_waiting`, run `ghidra_publish`: only that settles an agreed proposal. When a module's stored recipe differs from its siblings', say so.
  Why: a publish with nothing written is skipped, so the store keeps the older exporter's C.
- **G4.** Read and write only through the MCP tools. Never open store objects or project files on disk, never delete them to force a rebuild.
  Why: a kept project is review data; a delete cannot be undone.
- **G5.** Publish a checkpoint every 8–10 finished bodies, with `dry_run: true` first. A remark that comes as old → new text is pasted as given unless the bytes contradict it; then say so in one line.
  Why: the publish is the only durable point and the verifier reads the store; ready text avoids re-deriving a wording twice.
- **G6.** Send a shell command in a response of its own, never beside MCP calls. Two large answers in one batch can share one saved file: re-read the lost one alone.
  Why: the harness refuses a mixed batch whole, and saved answers can overwrite each other.
- **G15.** Name the module's board at the start of the review, before the first write, and its model and firmware version where they are known (`Design/CATALOG.md`, TOOL_CONTRACTS §20.1–20.2). The catalogue is made by publishing: a published module is linked to the firmware its dump describes, and the board is the top of its tree.
  - If `ghidra_create` answers `catalog.firmware`, the module already has a firmware, from the dump it was made from or from a held dump the server found it in (`by: walk`): there is nothing to do unless `identify` is set (below). The same holds when `code_catalog` with `module` lists a link. When the dump's own text (DMI, a board id, the version string) disagrees with that description, do not change it: report both. The person corrects an administrator's description in the console; an agent's description is replaced only on the person's word (`word: person`).
  - If `catalog.firmware` is null, call `code_catalog_link` with `device`. **The board is required; the model and the version are optional.** Take each from the first of these that names it, and say which in `word` with the place or the words in `quote`:
    1. the dump itself (`word: dump`): a board id, DMI/SMBIOS (`uefi_dmi`), the BIOS version string;
    2. your brief or the session (`word: context`): the person's words it carries, or the document's note the person wrote;
    3. the person's own words to you (`word: person`).
    What you name describes the dump, so the next module of that dump needs no call. `described` means the dump was described meanwhile: re-read `catalog` and go on.
  - **On `identify: true`** (in `catalog` or in `code_catalog_link`'s answer): the dump's modules differ from every firmware already known for its board, so the server cannot tell which it is. Name the version, the model, or both, by the same order of evidence: the version from the BIOS version string, the model from DMI's product name, or the brief or the person. Call `code_catalog_link` again with them. Until then the module stands under its board as "Not identified"; go on with the review meanwhile.
  - **A board is never "not known."** When nothing names the board, call nothing and say so in your report: the module waits under "Unknown" until the board is named. Only the model may be left empty, and only on the person's word that it is not known. A subagent never asks the person; the session that briefed it does. Waiting for the board never stops the review.
  - Never take a board, model or version from the file's name or from a sibling module. DMI names the model more often than the board, and a repairer may have rewritten it: when it disagrees with the brief, report both and call nothing.
  - An EC chip read names no board in its bytes: its board comes from the brief or the person. An EC image cut from a BIOS dump follows CATALOG C5.
  - Withdraw a link only on the person's word (`word: person`).
  - Until the server lists `code_catalog_link`, write the board, model and version you found, with `word` and `quote`, into your report instead.
  Why: the catalogue shows which boards' firmware is reviewed, and a firmware named on a guess puts a module under the wrong unit.

## 3. What a review makes of the code

The aim is C that reads like the module's source: a person who never saw the
module follows a function from its C alone. Every review applies eight rules.

1. **Names, not constants.** A value of a set becomes an enum member and the
   carrier gets the enum type. A constant an instruction holds gets
   `ghidra_equate` as a member of a commented enum, and each write to hardware
   an `eol` comment: register, bits, source (`reference/ghidra.md`). Write a
   tag on every `typedef enum`/`struct`.
2. **Structures, not pointer arithmetic.** Define the header, entry or record
   the code walks, from what the instructions prove (offsets read, widths); a
   field nobody can name is `Unknown08`. Fix signatures first — a typed
   parameter retypes everything that follows. Type local buffers and the
   decompiler's synthetic pieces too. **A structure the archive already holds
   is that structure**: ask `ghidra_type_definition` before defining one. Where
   a union prints a sibling member at a shared offset, the plate names the
   places. Where the module keeps a table itself, confirm offsets against its
   bytes.
   **A value passed in pieces is one parameter**, its `storage` listing the
   registers high part first (`"a0:1,a1:1,a2:1"`), typed with the value's
   type, so callers print the member, not its bytes. An enum narrower than 4
   bytes is first redefined with `ghidra_type` `size`; a redefinition keeps
   the width and the equates of unchanged members. A byte buffer holding a
   value high byte first is a structure with named bytes, not `UINT8[3]`.
3. **Names for everything that stays.** Functions, parameters, locals and
   branch labels get names that say their role, in the module's convention.
   A function is named for what it does for its caller. A
   `LAB_` target is a step — error exit, loop head — named with `ghidra_label`,
   never with `ghidra_rename` (which renames the function around it; read the
   answer's `entry`). After any signature or variable change, list the locals
   again before renaming: old storages no longer exist.
   **What belongs together is grouped when it is named.** A group is what a
   source file would be: the functions, global variables, types and enums of
   one subsystem — a power sequence, the flash data area, one device's driver.
   The name chosen for a thing comes from what it
   is used with, and that is its group: give `group` in the same
   `ghidra_rename`, `ghidra_set_data`, `ghidra_type` or `ghidra_equate` call.
   `ghidra_group` gives a group its description —
   what the subsystem does — and moves members; `ghidra_groups` reads them.
   A thing is in one group; one that several subsystems share stays out of
   every group. The Code tab shows each group as one node; the server never
   groups anything by itself.
4. **Comments a source would have — in the body.** All three are required:
   a plate whose first paragraph says briefly what the function is for (the
   panel's popover shows it alone), then what it expects, returns or halts
   with, with status and error numbers spelled out; a `pre` comment at the
   first instruction of every step — each read, walk, loop, meaning-changing
   branch and error exit — so the C reads top to bottom; an `eol` comment
   where one line needs a hardware or firmware meaning. A body of at most 48
   instructions with its plate, name and every parameter and local named needs
   no step comment (`reference/code-artifact.md`, `full`), though a step that
   is not obvious still gets one. Never paraphrase a line; mark what is
   uncertain.
5. **Read it again.** Read a rename back at once in the function's C; `ok`
   alone does not show it took. After a publish read the function and its
   callers again; what still reads as a constant, cast or `local_` is the next
   round. A name that did not take is reported, not rewritten blindly.
6. **Findings are reported, not hidden.** A defect in the code goes in a
   comment at its place and in the report; it never shapes a name. A defect of
   a tool goes to `ghidra_report_issue` once (read `ghidra_issues` first): the
   call, its arguments, what came back, what was expected. A `busy` (503)
   answer is not a defect: the server runs only a few modules' Ghidra at
   once, and all of them are at work, or too little memory is free for another
   (the text says which). The call has already waited in line; nothing was
   written. Repeat the same call after a minute, do not report it and do not
   retry in a tight loop.
7. **The module is described.** The description is an article for a service
   technician who does not program, in the fixed structure of
   `reference/description.md`: `# Name`, a summary, `What it is`, `What it
   does`, `Execution flow`, `Interactions`, `Inside the module`, `Failures`,
   `Known problems`, `Terms`. Start it on the first pass, keep it true at every
   publish.
8. **What it exposes is recorded.** Beside the description each kind of module
   has structured records — a UEFI module's interfaces, an EC's six tables —
   set by the kind's rules. The review is not complete while one is
   unanswered; an empty one is an answer. `Interactions` says in prose what
   the records list.

### Rule 1 in practice

- **N3.** Expect no equate where no operand holds the value: a constant built by `XOR`/`INC`, an address-typed operand, a char-typed argument, a `MOV` the C folds. Say the meaning in a `pre` comment instead.
  Why: decompiler and tool limits, not tool failures.
- **N4.** Give enum names only to values the module or a cited source gives a meaning to. Never invent names for a bare range check.
  Why: eight `CMP AL,n` prove a range, not names.
- **N5.** For a value folded into one expression, equate the displacement and put the member's name in a `pre` comment.
  Why: a value used once has no local to rename, and an `eol` on the call does not print.
- **N6.** A BOOLEAN-typed expression printing `& TRUE` is the bit mask 1: retype it or comment it.
  Why: BOOLEAN is an enum, so mask 1 prints as `TRUE` and ignores equates.
- **N8.** Name a constant from this module's own call, or a callee read at its instructions in a sibling — never from a sibling's plate text.
  Why: instructions are facts; another review's words are claims (K8).
- **N9.** A `DAT_` that is an immediate — a fixed MMIO or ECAM register, a constant address such as `DAT_ffffffff` — is not a global: name it with `ghidra_equate` on the instruction, or for an address outside the image with `ghidra_set_data` and a name only (no type), plus an `eol` comment with its width and meaning.
  Why: a datum typed outside the image is refused, and a `DAT_` left on a register read hides what the code touches.

### Rule 2 in practice

- **S2.** Write `#pragma pack(1)` … `#pragma pack()` around any record whose fields are not naturally aligned, and check the answer's `size` and offsets.
  Why: an unpacked `UINT8` before a `UINT32` pads and shifts every later offset.
- **S3.** Before `ghidra_type` with a new name, call `ghidra_type_definition` on that name; if the shared archive holds another type under it, choose another name. Never leave a name held twice.
  Why: a clash on a shared name is refused at the dry run, and a double name makes every type write fail as "Unrecognized data type".
- **S4.** Declare a structure's function-pointer members inline, never through named pointer typedefs.
  Why: a named pointer typedef never round-trips and leaves conflicts that do not converge.
- **S5.** Type a function-pointer local through a function typedef (`typedef VOID NAME(args);`, local `NAME *`), each typedef in its own `ghidra_type` call.
  Why: inline pointer types are refused; a typedef sent with its struct prints `(code *)`.
- **S6.** Several types may go in one `ghidra_type` text. Read the answer: `definitions` (new, changed or unchanged per type), `resized` (retype every local it names), `not_kept` (comments of members that are gone) and `edk2_replaced`. Never redeclare a shared member typedef, and replace an EDK2 type only when the code shows another layout.
  Why: a redeclared shared typedef becomes a conflict, and `edk2_replaced` changes the type in the whole module.
- **S10.** Code outside any function shows as `ghidra_xrefs {to}` call sites with no `function` field; create the function at the prologue.
  Why: function lists cover only what Ghidra created.
- **S11.** Merge a frame split into byte locals by typing its first slot as the whole buffer (`UINT8[N]` or the record), then state offsets from it.
  Why: 35 `local_NN` bytes hid a wrong plate; one typed slot made offsets checkable.
- **S14.** Prefer shared types over module-local ones, and propose a layout as shared once it is confirmed in a second build (another vendor's or another board's).
  Why: shared types carry review work to the next dumps; one build can carry a vendor's change.

### Rule 3 in practice

- **V1.** After each `ghidra_rename_variable`, compare the answer's storage and `first_use` with those sent; `shown: false` or an unexpected `parameter: true` is a miss. Read locals and types back. `unchanged: true` means the program already held exactly this: not a miss, do not repeat. A refusal's `code` says what to do: `not_found`, list again before retrying.
  Why: `ok` has landed on another local, renamed parameter 0, and kept a type other than the one sent.
- **V2.** Name temporaries — register pieces, `HASH:` locals, `bVar1`, `pEVar1` — in the first pass, with `storage` and `first_use`, by what the code does with them. Try the call before saying it is refused, and quote the answer.
  Why: a reopen to name them costs a second full read; plates have claimed refusals no call made.
- **V3.** Name a chain of temporaries each built from the one before in descending `first_use` order, last link first, re-reading after each write.
  Why: ascending, 13 of 14 were refused as "landed on another variable"; descending, all took.
- **V4.** After typing any local, read the locals (and `temporaries`) again before the next write: HASH storages change, and a stale one lands elsewhere or is `not_found`.
  Why: one listed local can stand for two occurrences; naming one surfaces the other.
- **V5.** A local the decompiler merges or copies (`HASH`, "only finds X after its types are settled", two locals sharing storage and `first_use`) takes no name or type: the server refuses it with `code: not_kept` and changes nothing. Do not retry with another storage. Give the value an `eol` comment at its first use, or a plate line, and name every other local.
  Why: Ghidra holds one variable per storage at a first use; retries only renumber the temporaries.
- **V6.** For a register pair (`EDX:4,EAX:4`) or a 64-bit register and its 32-bit piece at the same `first_use`, name only one. When a piece's name is refused, write its type first and the name second, or name the wider variable and comment the piece.
  Why: the two share one variable; the refusal (409) names the other. A type often settles which variable the decompiler keeps.
- **V7.** When a refusal says a name is "already held by" a storage the locals list does not show, rename that storage to a marker first.
  Why: a stale symbol invisible in the C can hold a name across sessions.
- **V8.** When `ghidra_signature` answers "Parameter name conflict, likely due to concurrent operation", rename the local holding that name and sign again.
  Why: a local already held the name; there is no concurrency.
- **V9.** For a 64-bit argument on a 32-bit stack, check the places in the answer's `after` at the instructions; the signature puts no hole before it. Type a 64-bit stack local by its 4-byte storage (`Stack[-0x18]:4`, type `UINT64`).
  Why: a convention that aligns a `UINT64` to 8 moves every parameter after it a slot.
- **V10.** After signing a tail-jump stub, read the jump target's signature and a few callers' locals before publishing.
  Why: a stub's signature rewrote its target and its siblings; the answer named only the stub.
- **V11.** A `locals` gap is an unnamed or an untyped stack local. `local_88`, `local_res10`, `uStack_c4` and `auStack_28` are Ghidra's own names, so the slot is unnamed, also where the function only hands its address to another (TOOL_CONTRACTS §18 W10). With every local named, give each `undefined…` a real type (`void **` is honest for an unknown target). An `in_stack_…` piece and a slot whose rename was tried and not kept are no gap; comment them if they matter.
  Why: a slot passed only by address is often the callee's output, and its name says what the call returns.
- **V12.** A thunk shares its target's locals: name them in the target, explain them in the stub's plate, never reset a thunk's locals.
  Why: the store keeps no C for a thunk.
- **V13.** Before `ghidra_function_locals_reset` on a function with null C, read its names from an older recipe's stored C; restore stack slots, then registers by `first_use`, then HASH, re-reading between batches.
  Why: the reset wipes every name.
- **V14.** Never narrow the type of a stack local below the width its instructions use (a `UINT64` slot retyped `UINT32`): the rest of the slot comes back as an `undefined` local. Read the access width at the instructions before retyping.
  Why: a narrowed slot split into `NvValue` and `uStackX_14`, and the function fell to `partial`.
- **V15.** Names bind to storage plus `first_use`, not to the value. After anything that re-lays a frame — a callee's prototype, a body change, a type size change, a server or Ghidra upgrade — sample the live locals against the instructions; do not trust `full`.
  Why: a migration shifted stack names one slot in reviewed modules while their rows still read `full`.
- **V16.** Group by what the code does, not by names: the functions, globals, types and enums one subsystem uses together are one group, named for it (`Power sequencing`), with a description of what it holds and who changes it. What several subsystems share stays outside.
  Why: a group is the review's statement of a subsystem; names alone put unrelated neighbours together.

### Rule 4 in practice

- **C1.** Refer to an unnamed temporary by storage and first-use address, never by `uVar4`.
  Why: default names renumber after any rename.
- **C2.** Anchor every plate claim to an instruction address or a source-tree line, or mark it "inference".
  Why: unanchored claims were where the errors were.
- **C3.** State in plates and comments only facts of the module's own bytes; anything about the rest of the image is a condition. A search of the stored C for "this board" finds nothing.
  Why: plates are keyed by the module's hash and show in every firmware with those bytes.
- **C4.** Before `ghidra_comment`, list the function's `comments` at that address; send a plate's full text.
  Why: a comment replaces the whole kind at that address.
- **C5.** Everything a review writes describes the firmware and nothing else: plates, comments, names, the description, interface lists, the reasons given with a name, signature or proposal, and an EC module's records (rows, notes, branch notes, `not_checked`). These texts are meant to be shown to people without an account. Never write:
  - values from one dump or chip read (bytes, counts, "in the dump", "the chip read holds"): describe the area from the code that uses it. A default the firmware image itself holds is firmware and stays;
  - file names or paths (`.bin`, `.img`, boardview files, `results/…`). Public source is no such file: `Evidence: <Function>, <path>:<line>` and the source file of a shared type stay, and so does `Reviewed in: <machine>, board <board>`;
  - people, customers, agents, roles, sessions, task or batch numbers;
  - the review's history or process ("plate of 0x…", "per the description", "per the review report", "the earlier guess", "from memory", "Ghidra's C does not show"), or C operators (`|=`, `->`) where a word says it.

  Say uncertainty plainly: "(inference)", "(not confirmed by the code)", "(datasheet value, not verified)". "Checked in the boardview" and "checked on a real board" stay: they tell a technician how far to trust a row.
  Why: three EC modules held one unit's bytes, file names, people's names and about 70 remarks on the review itself, and their public texts were held back until new revisions cleaned them.
  A module's name (`name` in `ghidra_create`) follows the same rule: a UEFI module keeps the name the firmware gives it; an EC module's name gives the chip, the model and the board only, e.g. `IT8227E EC (Legion 5 Pro NM-D711)`. No person, customer, file or date.
  Reports, answers to them and ticket remarks (`ghidra_report_issue`, `ghidra_ticket_remark`, `ghidra_ticket_reply`) may be read from outside too: they may speak of the review, but hold no name of a person and no file path. The server takes out tokens' names and paths; a person's name written as text it cannot find.

### Rules 5 and 6 in practice

- **K1.** Before writing a finding, open every helper it depends on, read the bytes at the cited address, decode values against the header, trace each register back to its load.
  Why: a re-read withdrew eight accepted claims.
- **K2.** Read a global's initial value from the image bytes before describing code that tests it.
  Why: a guard byte assumed 0 was 1, and the plate said the opposite.
- **K3.** Check each name against what its instruction does: sizes, flag polarity, pointer or index.
  Why: `full` rows held swapped size names and an index typed as a pointer.
- **K4.** Never use a callee list to show a callback does not run: read the registration and the signal at the instructions.
  Why: a "dead" notify ran for consoles already present.
- **K5.** Decode an attribute word or mask from its value and the source: 6 is BS | RT.
  Why: "Attributes 6 (NV | BS)" was accepted twice.
- **K6.** Before writing that a module consumes a protocol, search for its install in this module and read any table of its own function pointers.
  Why: a module can install a protocol and locate it for itself.
- **K7.** Before calling a block dead, look for data that holds its address as well as code references.
  Why: a data record named the entry of a "dead" block.
- **K8.** A plate from an earlier review is a claim: read the body before repeating it.
  Why: an early plate had a boot-mode test inverted.
- **K10.** Before a module is reviewed, what it is — from its file name, GUID or FILE_GUID — is a hypothesis; say so, and check it against the code.
  Why: a name says what a file claims to be; a stated guess spreads into reviews as fact.

### Rule 7 in practice

- **D1.** Pass `section` to `ghidra_describe` unless replacing the whole document; check `sections` and `bytes` in every answer. Before `ghidra_done`, the `sections` list must show all eight headings and the summary must exist.
  Why: `text` without `section` replaced the whole description; modules were sent back for a missing summary or section.
- **D2.** To change a `###` subsection, resend its parent `## ` section, or use `old_text`/`new_text` inside it.
  Why: `section` addresses `## ` only; a `###` name appends a duplicate section.
- **D3.** In `Execution flow` and `Failures`, mark each branch that cannot run in this build and give the reason from the bytes.
  Why: a technician should not chase paths that never run.
- **D4.** Set the origin (`ghidra_describe` with `origin`) before `ghidra_done`, and confirm it in the answer.
  Why: a module without an origin is not closed.
- **D5.** Write `vendor` as a bare name; put doubt in `confidence: inferred`, never in the text.
  Why: the app draws `inferred` as a dashed outline.
- **D6.** Origin comes from the module's own bytes: its code compared with the tree, or the vendor's own strings, assert codes or libraries in it. A FILE_GUID, file name or platform fact (AMD MSRs, Intel registers) is not evidence; `established` needs the comparison or a name in the bytes.
  Why: a core EDK2 module touching AMD MSRs is `edk2_modified`, not `amd`.
- **D7.** `Known problems` stays in every description and lists only what the code does, written as conditions with their practical effect ("when PCD X is 0, Y is skipped and Z follows"). Do not hunt for weaknesses the code does not show, and do not drop the section when it is short.
  Why: the section is for the bench, not a security audit; speculative weaknesses mislead a technician.
- **D8.** Before `ghidra_done`, compare the report to the person with `Failures`: every bench fact in the report (code, pin and level, time, last code before a stop, what to check first, what is not checked) stands in the description too.
  Why: findings reached the person in messages only and were missing for the next reader of the module.

## 4. What a finished function looks like

A function is done when all of this is true:

- The signature reads in the module's own terms, every parameter sits where
  the ABI puts it, and each is typed with the structure it receives.
- Local buffers are typed, not `undefined1[N]`.
- No `param_`, `uVar`, `iVar`, `local_`, `undefined`, `DAT_`, `FUN_` or
  `(code **)` is left. A value whose role the code does not establish gets an
  honest name (`HobOrStatus`) and the plate says what it stands for.
  Temporaries are named too (V2); a default name stays only where the tool
  refuses one (V5), with a comment saying what the value is.
- The plate and the `pre`/`eol` comments are there, numbers spelled out.
- Merged meanings and wrong union members are named in the plate.
- The function and its callees are named for what they do.
- It is in a published revision.

A review that stops at names, or at a plate over an unmarked body, is an
intermediate state and is reported as one.

### Before `ghidra_done` and before any report

- **X1.** Publish, then run `code_query {what: "c", pattern: "code_r0x|[a-zA-Z]+Var\\d|param_|local_|\\b[pa]*[a-z]?Stack(X?_|0)|in_|unaff_|FUN_|LAB_|DAT_|undefined|WARNING|\\(code \\*\\*\\)", summary: true}` and clear or plate every hit in the module's own functions. Hits left are only registry bodies and documented refusals (V5, N9, an uninitialised register input).
  Why: `full` counts plate, signature and locals only; it ignores `DAT_`, labels, temporaries and raw-offset calls. Modules at `partial 0` were reopened with dozens of hits.
- **X1a.** On a follow-up task to a closed module that changes only some bodies, X1 must be clean in the bodies the task changed. A new review is clean everywhere.
  Why: a narrow task is not a reopened review.
- **X1b.** Before closing a module, read the C for what X1 does not count: raw numbers where a named value belongs (N4, N9). When a finished sibling exists, read the same functions there: a number in this module where the sibling prints a name is work left.
  Why: `full` and X1 do not see numbers. One module was `full` with 6 named values; this pass brought it to 210.
- **X1c.** Before closing a module, after the last publish, `code_query {what: "functions", search: "FUN_"}` must be empty. Name every function it lists, stubs included (X4a).
  Why: a stub counts as done without a name, and X1 reads only the C, so a stub reached from a table shows in neither. One module closed with 131 such stubs.
- **X2.** Put a regex in `code_query`'s `pattern`, never in `search`.
  Why: `search` is a substring; `A|B` answers a false 0.
- **X3.** Leave a `(code **)` call only where the structure behind it is truly unknown, and name that table in the plate. Type the globals behind such calls.
  Why: services and known PPI or protocol slots have types.
- **X4.** Before reporting, after the last publish read `code_query` `level: "partial"` and `level: "decompiled"` (both empty) and the X1 sweep. A write after the last sweep needs another publish and another read.
  Why: `ghidra_functions {filter: "unfinished"}` checks names and plates only, and a late retype can drop a body to `partial` after the sweep.
- **X4a.** `stub` counts as done, like `full`, `library` and `no_body`. Give a stub a name that callers can read (`Isr_Irq001_Stub`); it needs no plate or comments. If a stub has an effect the decompiler lost (a volatile register write it dropped, or an effect inside a call it cannot see), set `ghidra_rename stub: "not_stub"` and review it in full after the publish. `auto` removes the manual mark.
  Why: the rule reads only the decompiled C, so it misses only the effects the decompiler lost.
- **X5.** Report a body as done only when its row, read after the publish, says `full` with empty `review_gaps`; otherwise "read, not closed". Say how each body was read.
  Why: `full` shows fields filled, not right.
- **X6.** While editing, judge progress from `ghidra_function`'s live `leftovers`; quote store numbers only after a publish.
  Why: `review_gaps` is one publish behind.
- **X7.** Run `ghidra_gaps`, create every `body` target, repeat until only `unclaimed` remains; report spans and bytes.
  Why: spans split at creation and reveal more targets.
- **X8.** Every function with a library name (a kind in the module's own rules) is a registry link or plated "Not a registry function: <reason>", and no signature contains `undefined`.
  Why: a module was closed with seven library bodies never proposed; "not proposed" in a report is a remark to resolve.
- **X9.** Every function, global variable, type and enum of the module's own subsystems is in a group with a description (`ghidra_groups`); what stays outside is what several subsystems share. A narrow follow-up to a closed module (X1a) does not require X9; closed modules are not reopened for it.
  Why: the Code tab reads a module by its groups; an ungrouped thing there has no subsystem and no explanation beside it.
- **X10.** A repaired tool is checked and confirmed; the report does not close by itself. Read `ghidra_issues` with `status: ["awaiting_confirmation", "waiting_for_data"]` and `brief: true`, then each report whole by its `id`, when a review starts, before `ghidra_done`, and when the server's build has changed. For each report at `awaiting_confirmation`:
  - its last `history` note says what to try. Where a read, a dry run or this module's ordinary work shows it, try it now and answer with `ghidra_issue_confirm`: `works: true`, or `works: false` with the call and what came back. The `note` says what was tried and on which build;
  - where it needs a write this review does not make, leave it and name it in the report with the step that will show it. Never write to a module only to test a fix, and never confirm from the maintainers' note alone;
  - at `waiting_for_data`, send what the note asks with `ghidra_report_issue`, naming the id.
  A reviewer working under a lead tries and reports; the lead confirms. The lead puts the waiting reports that a module's work can show into that module's brief.
  Why: on 2026-12-29 13 of the 35 newest reports waited for confirmation, some for four days, though the fixes were installed: only the lead's role text named the step.
- **X11.** The board is read again and again, not only when a module is opened: nobody is told of a remark, and a closed review gets remarks too. The session that runs the reviews (the lead, or the one agent that works alone) reads, when it starts, after each module and before it ends:
  - `ghidra_tickets` with `state: "open"`, and `author` = each name its reviews are written under. An open remark on its own review comes before a new module: take the module, fix or answer each remark (`ghidra_ticket_reply`), publish, give it back;
  - `ghidra_type_proposals` with `state: "open"`: vote on those it did not make and whose code it can check (`ghidra_type_vote`), and answer an objection to its own. With `state: "agreed"`: its own module's next `ghidra_publish` settles one.
  A session that works unattended also sets itself a repeating check, about once an hour, with the means its program has (in Claude Code `/loop`, a scheduled wake-up or a cron entry), and keeps it while it waits with no module in work. The check is these three calls; where nothing is new, it ends there, without a report. Without such a means, say so to the person in the last report. The person's "stop" ends the check too. A reviewer subagent sets none: the lead does.
  Why: an agent working on its own closed a module, and five remarks made an hour later would never have reached it.

## 5. Library functions

A library function is code the module links in. It lives in the shared registry
only: a module stores a link to its entry, never its name or text. A function is
a candidate only when it is a general service (memory, string, math, I/O,
delay, assert, debug print), its kind is shown by evidence, and the evidence is
written in its plate. The kinds, and what counts as evidence for each, are in
the rules of the module's kind. A function that touches this module's own
structures or makes its own decisions is the module's, whoever wrote it.

`ghidra_library_candidate` proposes; `ghidra_publish` decides for all at once
— every candidate taken, or the publish refused whole. Ask with `dry_run: true`.
A new entry rewrites every module holding that body. Only additions (a plate or
comment where there was none, a name for a placeholder) pass freely; a
replacement of anything an entry or shared type holds goes through a proposal,
never by force. The whole mechanism — links, `take_text`, conflicts, globals,
strings, take-out, split, votes — is in `reference/library.md`.

- **L1.** Before the first publish adding an entry, read each candidate's instructions and C after its plate is written; describe this build, not the source.
  Why: the publish makes the plate an entry at once for every module with that body.
- **L2.** After `library.added`, read `ghidra_function` on the source and quote its `library_entry` (`id`, `state`).
  Why: entries were "added" while their sources stayed unlinked.
- **L4.** Keep an entry's text free of one module's addresses and callers, and of any type of one board: a new entry that names one is refused (`board_type`).
  Why: the entry shows in every module that links it.
- **L5.** When a body differs from an entry only in its length, compare bytes, check the xref on its tail jump, and clear a `call_return` override with `ghidra_flow_override` `none`.
  Why: the override changes how the body is cut.
- **L6.** After `ghidra_signature` on a linked function, read back plate, comments and locals; restore a lost text with `ghidra_library_apply {address, take_text: true}`.
  Why: a signature on a link has stripped the entry's text.
- **L8.** A refused candidate is resolved by bringing it to the bar, renaming it, naming and typing the globals it reads, or `remove` — never by replacing another module's entry.
  Why: the registry is shared; a refusal names exactly what to fix.

## 6. Shared definitions

A shared type is a library's, as a registry entry is a library function: it
belongs to exactly one library, and the module that uses it holds a copy only
because Ghidra decompiles from the program's own types (TOOL_CONTRACTS §16.1).
A type is either a library's — no module's, not even the one that wrote it —
or the module's own, which no library has. A library type you wrote counts
against your review until it is complete: every field named or commented, and
the library's structure under the library's name where its source has it.

- **Name the library** of every type you define with `library` beside its
  `c` (`ghidra_type`), or with `name` for one already defined. The values:
  the specification, reference code or toolchain — `edk2`, `amd`, `intel`,
  `toolchain`, or `standard:<name>` for a published standard that is no
  vendor's (`standard:i8042`, `standard:smbus`);
  the firmware vendor — `insyde`, `ami`, `phoenix`, `byosoft`; the laptop
  maker — `lenovo`, `dell`, `hp`, `asus`, `acer`, `msi`, `getac`, `panasonic`,
  `toshiba`, `fujitsu`, `samsung`, `gigabyte`, `microsoft`; the ODM —
  `compal`, `quanta`, `wistron`, `inventec`, `pegatron`, `clevo`, `foxconn`;
  the chip or core vendor — `ite`, `nuvoton`, `ene`, `microchip`, `realtek`,
  `andes`; or
  `board:<board>` (`board:NM-D562`) for what only one board's images share.
  Name only what the source or the uses show; a type no other image could
  share is the board's. When neither the source nor the uses show whose a
  type is, it is the board's: `board:<board>`. Never guess a vendor to get a
  publish through.
- **A library's type goes by the library's name.** Before defining a
  structure, compare its layout with the library's source — EDK2's headers,
  the private ones of its cores too (`MdeModulePkg/Core/Pei/PeiMain.h`),
  AGESA, FSP. When the size and every field's offset, width and role match a
  structure there, it is that structure: name the type and its fields as the
  source does, name the library, and put the source file in its description.
  A name of your own for it is unfinished work, not this module's type. Where
  an earlier review invented one, rename it to the library's, retype what
  uses it, and withdraw the invented name naming the type it is (`is`:
  `PEI_CORE_FV_HANDLE`, the source file as the reason); until then the old
  type is unfinished work of this module, and the name never enters the
  archive again. Example: PeiCore's
  0x20-byte volume record is EDK2's `PEI_CORE_FV_HANDLE` (`FvHeader`,
  `FvPpi`, `FvHandle`, `PeimCount`, `PeimState`, `FvFileHandles`, `ScanFv`,
  `AuthenticationStatus`), not a `PEI_CORE_FV_RECORD` of the module. A field
  the module reads differently from the source's description is a comment
  on that field, not a reason for another type. A module built from an older
  revision of the library keeps the type as that revision has it, under the
  library's name, with `revision` beside `library` (TOOL_CONTRACTS §16.1 L6):
  the first `edk2-stable` tag whose source has that layout (found as
  ghidra-uefi S13 says), a description of the difference only where no tag
  exists. A type with an EDK2 header's name and another layout is never
  published without its revision;
  `take_shared` with `revision` takes that revision, and a name alone always
  gives the current one.
- **A replaced type keeps what is still true of the old one.** When a type
  is replaced — renamed to the library's, changed by a proposal, or a use
  retyped to another type — carry its field comments to the fields they
  describe, and keep its description where it still holds, adding the source
  file. A comment is lost only when what it says is no longer true. A field
  renamed to the library's name keeps its comment: write it after the field
  in the C (`UINT32 PeimCount; // …`). A taken type is changed with
  `ghidra_type_propose` and `c`, the whole type as it should be, comments
  included, and `description` when the description changes. After it is
  applied the type stays the library's: the proposer becomes the writer of
  the new version, and changes it alone only while no other module of its
  width holds it. In an EC module the archive's versions of the types the
  module holds are brought in at publish, but a board's own type is not
  replaced: an edit of a held type makes it the module's own (TOOL_CONTRACTS
  §16.1 L5). A comment or description carried to a board's type states
  only this board's facts: never another board's nets, addresses or model
  (ghidra-ec rule 2a).
- **`type_library`** refuses a publish that would share a type with no
  library, naming each one. Name their libraries and publish again: every
  type the module defines enters the shared archive, so there is no keeping
  one back unnamed.
- **Another board's type enters no module** (TOOL_CONTRACTS §16.1 L7). A take
  or a write that would bring one is refused (`other_board`), and names the
  type, its board and the way out. Read `came_along` of each take and
  `types_came_along` of each publish: what they list is in the module too.
- **Take, do not define again.** A type the shared archive already holds is
  taken (`take_shared`), not written again. A type the module wrote is held
  the same way once its publish has shared it. A held type is not the
  module's, its publish never offers it back (except its writer's change), and each publish first brings it to the
  archive's version (`types_refreshed`; a layout that moved is a remark on the
  module's ticket, with what uses it — read those again).
- **`taken_type`** refuses an edit of a held type in a UEFI module — its `c`,
  comments, description, display or library. The type is the archive's:
  change it with `ghidra_type_propose`, or, as the writer of its current
  version while no other module of its width holds it, with `ghidra_type`;
  the refusal says whether that way is open. An EC module's edit of a held
  type is not refused: the type becomes the module's own, and the answer
  says so.
- **Read what a publish says about types:** `types_refreshed` (taken types
  brought to the archive's version), `types_adopted` (own copies of types the
  archive holds as another module's, now taken), `types_renamed` (held types
  that had a name of Ghidra's, `X.conflict`, under their own again: the C now
  prints X), `types_set_aside` (one that keeps such a name because the program
  has another type named X, or another copy of it, in `beside`: rename the one
  that is not the library's, or retype what uses it and delete it; where
  `beside` is empty leave it and report it), `type_migration` (the
  proposal that kept this module's differing copies, below), `type_conflicts`
  (an EC board's differing types, and a withdrawn name the module still
  offers). A remark on the ticket lists a held type's renamed fields with the
  functions that still name the old ones: correct those.
- **A type shared without a library** — before this rule — is named with
  `ghidra_type_library` (`bits`, `names`, `library`, `reason`), when you know
  it; `bits` alone lists them.
- **Before a publish, read `types_refresh`** in `ghidra_publish {dry_run: true}`:
  the types the publish would bring to the archive's version, and the own
  copies it would take or keep as a proposal, the writer's changes it would
  offer, and the own types it would hold from this publish on, each with both
  texts. Nothing is written. An EC module's own copies are not taken: a board's type stays
  the module's.
  `types_agreed`, `types_refused`, `types_version` and `type_conflicts` of the same
  dry run say what the publish will do after those steps. With
  `before_type_steps: true` the C, the digests, `changed` and `revision` are still
  of the program before them: the publish can store a revision where it says
  `changed: false`. A dry run does not yet say that the registry would refuse
  the publish.
- **An L5 migration proposal** ("L5 migration, the version … held at
  revision …") keeps a module's own copy of a type another module wrote
  first. It waits for a reviewer who reads both versions against the
  instructions; the module's own reviewer does not agree it as routine.

A shared type or registry entry is changed by additions freely; a replacement
needs a proposal (`ghidra_type_propose`) with the instructions that prove it,
agreed by two other agents (`ghidra_type_vote`) or by the person on the
console, applied at the module's next publish. The module that wrote the
current version may correct it alone when no other module of its width
holds it. One live
proposal per module: gather every change first and send each type complete.
After it applies, check every user with `ghidra_type_uses` and
`ghidra_type_definition` (`same: true`), and take shared types on an owner
started after the change. Steps and order: `reference/library.md`,
"Changing a shared definition".

## 7. The code store

A publish exports the program as it stands and stores the artifact under the
module's SHA-256 and the recipe, with the review: revision, description,
records, origin. The same module in another dump reuses the analysis.
`code_modules` lists analyzed modules; `code_query` reads a stored artifact —
functions, instructions, C, uses, strings — with no Ghidra running.
Layout and command line: `reference/cas.md`; schema: `reference/code-artifact.md`.

- **Q1.** `code_query` is the last publish, even with `live: true`. Read the live program with `ghidra_function`; repeat a store read after the last publish before reporting from it.
  Why: a read-back between writes reads the previous revision.
- **Q2.** Find bodies with no C by `code_query {what: "c", search: "{", limit: 1}` and comparing `functions_matched` with `total`.
  Why: a function with no C is never `full`.

## 8. What the decompiler gets wrong

- **W1.** Read the conditional jump in the disassembly before writing which side of a test runs.
  Why: the C printed `~EFI_SUCCESS < Status` for a `JNS` that returns on success.
- **W2.** When names are wrong but uses right, say so in the plate rather than renaming a merged variable blindly.
  Why: such a rename can re-render the whole body.
- **W4.** Before writing that a bound is overwritten by a callee, find which register or slot the compare reads.
  Why: a merged register and stack slot produced a defect that does not exist.
- **W5.** Before calling a pushed register a constant, look for a back-edge to the push.
  Why: a register zeroed before a loop was the loop index.

## Check

A run is deterministic: the same image and Ghidra version give the same
module and functions. `ghidra_create` answers the same `module` for the same
image; a changed review is a new revision of it; `ghidra_function` after a
publish reads back what the artifact holds.
