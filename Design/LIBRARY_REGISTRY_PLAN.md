# A shared registry of library functions — reviewed once, applied everywhere

> **The rule, as the person set it (2026-11-03), over everything below that says
> otherwise:** a library function is one code, one C and one description, whichever
> module it is in, and the description exists only in the registry. A module holds a
> link to the entry and where the function and what it calls lie in that module; the
> instructions are the registry's too (the person, 2026-11-05: an earlier text here
> said a module holds the code; that was never the person's decision, and it is not
> so). A reader takes the rest from the entry (`LibraryView`). A different body is a different function: its own entry, its own
> C, and its own name. A library function's name is unique in the registry: a body
> offered under a name another entry holds is refused (`name_conflicts`), and the
> review names the new function otherwise: a name goes by meaning, not by who came
> first, and an agreed proposal gives an entry that holds one too wide a narrower
> one. A module's own
> function is in the module's scope and conflicts with nothing in other modules.
> A text true of one module only means the function is not a library function, and
> it does not belong here. An open links (`mode: link`), and only that. A module stores its
> own facts and the link: no name, signature, plate, comment or C of a registry function, in
> the artifact or the review, and no form holds them (`ModuleFormat`). The key masks an operand, so a function whose data
> references point at other bytes than the entry's is another function
> (`reference_bytes`). A reference reads 16 bytes, a string only up to its terminator, and
> doubt counts as a difference. One limit: a GUID whose first byte is printable and whose second
> is zero reads as a one-character string. An entry learns its bytes at its source module's
> publish and decides nothing until then, so a source module publishes first. An entry records the
> equates its C prints (name, value, comment, places): their meaning is the entry's, and an equate or
> named label the offered C prints differently is named in the row's `names`. A
> project's own equate on a linked function is not printed and is reported as `project_equates`. A function is in one
> place in the registry, and history is no copy.
>
> **The review and the product (the person, 2026-11-05).** A Ghidra project is the state
> of a review: no part of the store, and a revision knows nothing of it. A publish takes a
> project as its input: it validates what is offered and closes one transaction, and a
> success takes `dirty` and the candidate mark off the functions the registry took.
> It writes nothing else there: text stays, and the mark's `dirty` was `written` before.
> A candidate is a function new to the registry; a function of the registry that became
> dirty offers itself. A function bound and not dirty offers nothing, whatever its project
> holds. Type-archive conflicts are still reported rather than refusing the publish;
> that part of the one rule arrives with the transaction of the next stage. Loss of a
> project leaves its module a product without source.
>
> **What a library function is (2026-11-03):** it depends on no module. It refers to
> no data, or only to a constant defined in its own library's source file, cited by
> file and line by an agent who compared the bytes. A GUID global qualifies only under
> the GUID registry's name for its value (2026-11-25, issue d92d6b88): the variant
> keeps that name and value (`LibraryGlobal.guid`, `LibraryProposal.admittingGuids`),
> and another module's body is the entry's only where its global has both. A module
> global of a shared type (2026-11-25, issue 5b6ade08) — named, and typed with a type
> the EDK2 or the shared review archive holds with the same shape — is no obstacle: the
> variant keeps the type per instruction (`LibraryGlobal`), and a body in another
> module is the entry's only where its global has that type (`globalsDiffer`). It calls
> only library functions, so classification runs bottom-up, from functions that call
> nothing. A doubt goes to the module. A publish refuses a new body that fails
> (`not_library`); `taken_out` in the index holds what was given back, with its last
> text, for its modules to take at their next open (`LibraryChanges.swift`).

A library function — EDK2's, AGESA's, Intel's (`Skills/ghidra-uefi/SKILL.md`,
"Library functions") — is the same code in every module that links it:
`InternalX86Delay` is in 35 modules of one Cezanne image, `LibAmdIoWrite` in
13. Today each module's review finds, names, types and plates it again. The
registry keeps a library function's review once, keyed by its body, and gives
it to every module whose function has the same body.

This document is the design. It extends `GHIDRA_SHARED_PLAN.md` (the owner, the
store, publish) the way §6.5 there extends it for types, and keeps its rules:
the owner writes nothing to the store, the host stores through `AnalysisWriter`
(a local `ContentStore` or a served one), and a stored thing is rebuildable from
review documents.

## 1. Decision in one page

- **What goes in**: a function a review proposes with `ghidra_library_candidate`, of
  the kind `edk2`, `amd` or `intel`, when its module is published — and only when its
  review is complete by the highest bar the skill sets for a function ("What a
  finished function looks like"), because every module with the same body is shown it.
  A candidate short of the bar refuses the publish, which names its gaps. Nothing
  else goes in: a module's own work is not shared.
- **The key is the body, as Ghidra's Function ID hashes it**: the full hash and
  the specific hash of `FidService.hashFunction`, with the code-unit count. The
  full hash masks every operand that is an address, so the same routine at
  another base, calling relocated callees, hashes the same; the specific hash
  keeps the constants, so `LibAmdMemRead` fixed to a byte and fixed to a dword
  differ. Ghidra's own minimum applies: a body shorter than its short-hash
  length (a `ret` stub, a three-byte `mov al,1; ret`) is not keyed.
  Because the hash leaves call targets out, two wrappers that differ only in
  what they call — `SetMem` jumping to `InternalMemSetMem`, a ZeroMem wrapper
  jumping to `InternalMemZeroMem` — share a body. The match is checked against
  the entry's code: a function whose callee at that place is not the entry's
  callee is `callee_differs` in `ghidra_library`, never linked by an apply,
  and stays the module's (issue dda320fc). The store's `ModuleFormat.stored`
  makes the same check, so an apply that skipped it linked nothing.
  Calls written in the code are part of the body (decision 2026-11-16, issue
  df8c0e9c): the same bytes calling another function are another function,
  and another entry. Each body's variant records what it calls (`callees`,
  the registry numbers), and a publish takes a body to the entry holding its
  key that calls what it calls. One holding the key and calling other
  functions makes a new entry, whose id is the key plus a digest of its
  callees (`LibraryIndex.calleeID`). `bodies` keeps the key's first entry;
  `same_body` lists the others. A function reads through the entry its mark
  names, and the plan links an unmarked one to the holder whose code its
  calls line up with. A callee is a registry number: the entry its mark
  names (the owner lists it as `entry`), or the one entry holding its body.
  An entry from before `callees` were recorded says them through its code,
  or decides by its key alone. Taking out a body that several entries hold is
  refused: what was taken out is kept by body key, and would take the others
  out with it.
- **An entry is the review of that body**: name, kind, signature, the
  parameters' and locals' names and types by storage, the plate, and step
  comments by offset from the entry; the evidence line the skill requires; and
  where it came from — module SHA-256, entry address, revision, reviewer. Types
  it names travel by name: the review type archive (§6.5 of the shared plan)
  already holds them.
- **One body is one function, whatever the reviews called it.** An exact match
  — full hash, specific hash and size — is the same function in every module,
  so the registry holds one entry for it and every module converges on that
  entry's name. Two reviews that named the same body differently do not make
  two entries; they make one entry and a rename.
- **An exact match is linked** when the module is opened, by `ghidra_library_apply`,
  or before a publish exports the module. The function takes the entry's name and
  signature and a mark with the entry's key and version. Nothing else of the entry is
  written into the module: a reader takes the plate, the comments, the variables and
  the C from the entry (`LibraryView`), which writes this module's addresses and names
  into them. A function edited on the entry is offered at the next publish as a change
  to the entry (below). Which entry a function is, its states, and what happens to a
  review's text under a link are the contract's: `TOOL_CONTRACTS.md` §2.3 and §7.
- **Other constants are another function — except an assert code.** Two
  bodies with the same full hash and size but another specific hash differ
  only in operand values. An MSR number, a port, a mask or a size changes what
  the code does, so such bodies are two functions and two entries. One kind of
  value does not: the code an assert routine is called with — AGESA's
  `file id << 16 | line`, which moves when the source file gains a line above
  the call. Bodies that differ only there are **variants** of one entry: one
  review (name, signature, variables, plate, comments) and several bodies,
  each with the codes it carries.
  - The owner compares two such bodies instruction by instruction and lists
    every operand that differs — where, and both values. A difference is an
    assert code when the operand is the argument of a call to a function the
    registry holds as an assert routine (`AgesaAssertHalt`; Intel's when one is
    reviewed). That test is mechanical.
  - When every difference passes it, the open applies the entry to the new body
    as an exact match would, and the next publish adds the body to the entry as
    a variant, with its codes. When any difference fails it, the body is a
    candidate: `ghidra_library` shows it with the list of differences, and the
    agent reviews it as a function of its own — or, when it finds the values
    make no difference after all, says why and adds it as a variant.
  - The panel shows a variant as the entry's function, with "variant 2 of 3,
    assert 0x10196" in its hover.
- **One entry per key, improved in place.** A publish that offers a function with
  the key of an existing entry does not add an entry: when its review equals the
  entry, nothing changes; when it differs, it is a change to the one entry.
- **No module holds an entry.** A function in the registry belongs to every
  module whose function has its body, alike; the module that published a
  version is in the history, as the author of a commit, and has no say over
  the next. What decides is what a change does to the entry (the person,
  2026-11-05; the same rule holds for the shared type archive): new is accepted,
  the same changes nothing, what only adds is the next version from any module
  on any version, and a replacement of what the entry says refuses the whole
  publish and names who wrote it. A replacement of what an entry or a shared
  type says is a proposal's alone: agents vote, or an administrator decides on
  the console, and the module's next publish applies it (2026-11-13); a rename
  is such a replacement. Take-out, split and restore are proposals as well,
  which the server applies the moment they are agreed.
  An edit only the C shows — a decompiler temporary (`HASH:…`) named or typed,
  which is no part of the entry's `locals` — counts when it comes from the
  module the entry's C came from, at the same address, on a function edited
  since it was bound: a body that prints otherwise than a reprinting is the
  entry's next version when no other module of its size holds the entry.
  When others hold it, the edit stays the module's and the publish goes on as
  if nothing changed: a temporary's name never refuses a publish (the person,
  2026-11-16). Another module's C is its own printing and changes nothing.
  The next version reaches every reader at once: readers read the entry.
- **Readers see that a function is the registry's**: the artifact records
  `library_entry` (the entry, its version, and whether the function is the
  entry, was edited on it, or differs from it), `code_query` answers it, and
  the panel marks it on the library badge (§5).

## 2. Storage

```
library/index.json                 { body → { id, version } ;  id → { version, entry: <sha256>, kind, name, variants } }
library/history/<id>.json          every version of one entry: { version, entry, source, reason, recorded_at, by }
objects/<sha256>                   the entries, as review documents are
```

- A **body** is `<size>-<fullhash>-<specifichash>`, in hex; an **entry** has an
  id of its own (its first body), and its `variants` are the bodies it covers,
  each with the assert codes it carries and the module it was first seen in.
  Every body of every variant is in the index, so an exact match is one
  lookup, and a near match (same size and full hash) is a prefix scan.
- An entry is a JSON object of its own, deterministic like the review document
  (sorted keys, no time inside): an unchanged review stores the same object.
- Writers: the host at publish, through `writeLibraryEntries` of the
  `ContentStore` on its own disk, on the publish's draft. No route writes the
  registry from outside. The server's mirror
  carries `library/` like `reviews/`.
- `gc` keeps every object an index or a history names.
- Rebuildable: every entry is also in its module's review document (the
  functions' decisions are there already); a rebuild walks the stored
  documents of library functions.

## 3. Publish

`TOOL_CONTRACTS.md` §8 is the contract. The host settles the module's links with the
registry, reads the program once, decides everything on a draft of the store and puts
the draft down whole. The registry's write answers which entry and version each offered
function became (`LibraryWriteResult.became`), and that answer alone makes the links of
the stored revision and the marks of the project.

## 4. Open and apply

`TOOL_CONTRACTS.md` §7 and §9.2–9.4 are the contract. The owner answers the facts of every
function once; the host identifies each against the index, and links those with exactly one
entry, each in its own transaction. `ghidra_library` lists the rest with the reason.
A function whose entry no longer agrees with the facts, or was taken out (`taken_out`),
becomes the module's own at the next publish, with the entry's last text where the
project held none.

A linked function has nothing to say to the registry: the next publish offers it
only when it is the entry's own review, which is no change. There is one
exception that changes no version: the module the entry's C came from, at the
same address, replaces the C when the text differs only in how the decompiler
prints it (a zero pointer as `NULL`, line breaks, the warning of a convention
nobody names). The review, the version and every module's mark stay.

## 5. Agents and the panel

- `ghidra_library` (read): what each of a module's functions is to the registry,
  and, with `id`, one entry and its history.
- `ghidra_library_apply` (write): links a function to its entry, takes the entry's
  text, or declines the entry.
- `ghidra_library_candidate` (write): proposes a function for the registry, or a
  review's text of a linked one as the entry's next version.
- `library_registry` (read, app and server): the index, by kind and name, with
  how many modules each entry was applied to.
  The lists (entries, taken-out bodies, citations) are paged; one entry's answer
  leaves out a recorded function's `instructions`, `c_spans` and `c_fields`,
  which are read apart a page at a time, since they alone can pass the answer
  bound.
- The artifact's function gains `library_entry` (exporter v9): `id`,
  `version`, `state` — `entry` (the function is the entry's version), `edited`
  (changed on that version since; the next publish makes it the next version,
  or reports the conflict), `differs` (a review that named the function keeps
  what differs from the entry, listed in `differences`) — and a variant's
  `codes`. The owner writes it before each export from the mark and from what
  the last apply left (`ByteRipper.libraryState`).
- The panel, on the library badge: filled for `entry`; outlined with a dot for
  `edited` and `differs`; outlined as before for a library function the
  registry does not hold. The hover says "Library registry entry, v3" (a
  variant adds its assert codes; `differs` lists what differs), and the C
  view's header carries the same line. There is no "reviewed in" and no link
  to another module: the function in this module is the entry. The
  navigator's library groups say how many of their functions the registry
  holds.
- Help in every language.

## 6. Later: similar, not equal (BSim)

Function ID matches equal bodies. The same routine built with other options —
another inlining, another register allocation — hashes differently. Ghidra
12.2's BSim (with its local H2 database) finds such functions by their p-code
features. A second phase adds a BSim database built from the registry's source
functions and offers its matches as candidates only, never applied by itself.

## 7. Open questions

- None at the moment. Decided with the person: entries only at the highest
  bar; one body, one entry, renamed to converge; the agent resolves conflicts
  with a reason; other constants are other functions, assert codes make
  variants.

## No third state in the store

The person's rule (2026-11-05): a library function is stored in the registry; no other
place exists, and the structure, not a rule, is what says so. 

- **The stored form.** A function row is either a module's own function (name, text, no
  library field) or a link (`registry` and the module's own facts:
  `entry,size,callers,callees,targets,body,reference_bytes,globals`).
  `ModuleFormat.stored` is the only way into the store, and it is not a check that can
  refuse: what a registry holds becomes a link, whatever the writer sent. The decoder reads
  nothing descriptive from a link. `library_kind`, `library_entry` and the review level
  `library` are not decoded from any object; `LibraryView` sets them from the entry.
- **The code is the registry's (the person, 2026-11-05).** "ASM must be the same in every
  place of use, up to the offset." Every body holds its code (`LibraryVariant.code`, an object
  the store keeps as it keeps an entry): one list of instructions, with a call to another
  library function kept as *that function's number*, not as an address. A module's link says
  where the function starts (`entry`) and, in `targets`, what each of those numbers (and each
  data reference, by its label) is in this module. A reader gets the instructions at the
  module's addresses (`LibraryCode.instructions`), and the registry shows them by offset with
  the callee's current name (`library_registry` `part: instructions`, `LibraryCode.listing`).
  A function links only if that rebuild gives exactly its real bytes, mnemonics and text
  (`LibraryCode.bind`); otherwise it is the module's. Measured on the live store before this
  was written (a script, not this code): 333 linked functions of 33 modules, 9178
  instructions, all identical when rebuilt. The object stores the publisher's addresses and
  replaces them when read: nothing reads them as an address of any other module.
- **What a library function may call (the person, 2026-11-05).** "Only other library functions
  of the same library or of another base library": one of the main criteria of being a library
  function. The dependencies between libraries are formal and stored: `libraries` in
  `library/index.json`, each with its `depends_on`. In the present set EDK2 is the base and
  depends on nothing; AMD and Intel depend on EDK2, and not on each other (the person,
  2026-11-05). `LibraryIndex.mayCall` reads that table and nothing else. A candidate that calls
  what the registry does not hold is refused (`why: callee`), one that calls a library its own
  does not depend on likewise (`why: dependency`), and code holding such a call makes no link
  whichever way it arrives (`ModuleFormat`). A library the table does not declare takes no
  entries (`why: library`). An index from before the table reads as this set and has it written
  at its next write.
- **The way in: one transaction, closed by a publish** (the person, 2026-11-05). Through a
  review `ghidra_library_candidate` proposes functions; this is kept in the project only, and
  decides nothing. `ghidra_publish` is the logical end of a stage of review and decides for all
  of them at once: the registry takes every candidate, and the publish makes the entries and
  then stores the one revision with links; or it is refused whole, nothing is stored, and the
  module does not publish until the review resolves it. A dry publish asks without writing.
  A publish is never forced by getting one function in: no tool publishes on its own. The old
  tag is gone: `ghidra_function_tag` and `/v1/tag/function`. A candidate is not it: the
  stored form has no field for one, and no store holds one.
- **Every holder at once.** A new entry or body rewrites every stored analysis with that body
  (`ContentStore.relinkModules`): artifact and review, same revision, `relinked_from` in the
  manifest. The holder's project learns at its next publish, which accepts that manifest as
  its own. Old objects stay in the store until a `gc`.
- **Short bodies.** Under Function ID's four instructions a body is known by its exact bytes,
  and one `RET` is many functions, so bytes alone link nothing. The entry's number is not made
  from the body. The review gets the entries holding those bytes as candidates, decides from
  how the function is called, binds one by number, or moves a new one. The number and the
  bytes are the identity; the name is no part of it, so a rename changes nothing.
- **Bringing an existing store to this form.** `byteripper-cas relink-modules --apply`, with
  the server stopped, and `library-holdings` to count before and after. No Ghidra is run.
  The registry's index changes once: every body the registry holds without code learns it
  from a stored analysis, the entry's source module first. No number or version moves. (The stored form is `TOOL_CONTRACTS.md` §7.7 now; both
  commands go when the live store has been brought to form 2.)
- **What stays transitional, and until when.** Only an old project's marks: `retireLibraryTags`
  and the tag fallback in `markKind` read a kept project's old tags once. They go when every
  kept project has published once under this code. The decoder has no transitional line.
- **Known consequences.** An app older than this form cannot decode a link row, so the app and
  the server ship together. A taken-out link reads with the text and code the
  registry keeps of it, until its project publishes again (`TOOL_CONTRACTS.md` §7.7, S5). A function whose project holds a mark but
  whose code does not bind becomes the module's at the next publish, with the entry's name and
  no text. The registry's own review (the entry object) still records the instructions of the
  review it came from; the panel and the tools read the code object.

## Next stage: who uses an entry, and a new name everywhere

An entry does not record the modules that use it: `variants` counts bodies. The
facts are in each module's stored analysis (the function's entry, its callers), and
reading them all for each question grows with every module, so the store keeps an
index: entry to the functions of each module that hold it and call it. A publish
updates that module's rows when it stores its analysis, in the same step. The index
is derived and can be rebuilt from the analyses, so it is no new source of truth, and
a mirror has to carry or rebuild it. The app shows, for a library function, which
functions of which modules hold it and call it.

A new name on an entry reaches the function itself at once, since it reads from the
entry. A caller's C prints the name as it stood at that module's last publish; a
reader should print the entry's current name there.
