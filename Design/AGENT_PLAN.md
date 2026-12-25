# The agent — an MCP service inside the app

> An agent beside the person at the bench. It sees the caret and the
> selection, asks the parsers about the dump, opens the panel it needs and
> shows a node in it, annotates bytes and says what they are, and — when allowed —
> edits the open file through the undo the person uses. As a second class of
> work, it reads a folder of dumps without putting them on screen and reports
> what they share and where they differ. Issue #23.

## Why

The questions ahead — the OEM configuration record by record (#4), the
variables that hold a password (#6), the DMI area vendor by vendor (#8), a
variable's bytes named from the Setup forms (#24) — are all worked out by
looking at dumps. An agent does that today by reading a package to find its
API, building a scratch tool against it, and diffing reports with `awk`. That
is the cost the original #23 set out to remove, and a command-line server
would remove it.

What a command-line server cannot do is the conversation. The useful question
is about *this* byte and *this* node, and an agent outside the app can only be
told an address in words and answer in words. Pointing has to work both ways:
the person points with the caret or a click in the tree, the agent points by
moving the view, selecting, and marking. That needs the app.

## Decisions taken

- **The app leaves the sandbox first** (#30). A socket, a dump named by path,
  a folder surveyed — each is a fight with the sandbox and none of them buys
  the workshop anything.
- **A service of the app, not a tool-module.** One tool-module is open per tab
  (`ToolController`), and picking another one stops it. The agent has to keep
  working whatever the left panel shows — the UEFI tree on screen *while* the
  conversation is about it. So the service is application-wide, like the
  bookmarks or the search history, and lives as long as the app.
- **Its own window, not the tool panel.** What the agent has to show — whether
  a client is connected, the request log, its annotations, its tools — goes in a
  window of its own (Window ▸ Agent); the switches and the client
  configurations are in Settings ▸ Agent. Put in the tool
  panel it would push out the very tree the conversation is about.
- **Agent tools come from three places.** The host's own (caret, reads, view,
  annotations, edits, documents); each tool-module's *queries*, declared on the
  module's type and answered with its panel closed; and each live session's
  *panel actions*. The two module levels are explained under "What a
  tool-module contributes".
- **Two kinds of document.** An *open* document is one the person opened: on
  screen, editable, saved only by the person. A *background* document is one
  the agent opened by path: read-only, never on screen, parsed once and
  cached. The query tools do not tell them apart.
- **The contract is the edition-neutral part.** Tool names, input schemas and
  the shape of every answer are written down once, in
  `Design/AGENT_PROTOCOL.md`; Swift is the reference and the web edition ports
  the contract, not the code. The transport is each edition's own.
- **No third-party code.** MCP over a byte stream is newline-delimited JSON-RPC
  2.0. Written here.
- **Answers in English.** That is what the parsers, the specifications and the
  upstream tools (UEFIExtract, MEAnalyzer, PSPTool) say, and what an agent
  compares against. The agent speaks to the person in their language.
- **Off by default.** A Settings switch opens the socket; a second one lets
  the agent edit. Neither is on after an install.

## How it fits together

```
 Claude Code / Desktop
        │ stdio
        ▼
 Contents/Helpers/byteripper-mcp      — a relay: whole lines in, whole lines out
        │ Unix socket, mode 0600
        ▼
 AgentService (app, main actor)       — connections, sessions, the log
        │
        ├─ AgentKit  (package, pure)  — JSON, JSON-RPC, MCP both eras, registry
        │
        ├─ host tools  (app)          — documents, focus, read, reveal, select,
        │                                open_panel, annotations, edits, open_dump,
        │                                show, survey
        ├─ module queries             — ToolModule.agentQueries, against a
        │                                read host (open or background document)
        └─ panel actions              — ToolModule.agentActions, run on the
                                         live session, if there is one
```

### `Packages/AgentKit`

Pure Swift, no AppKit, tested by `swift test`. A package of its own because
three parties need it and none may depend on another: the app (the service),
`ToolModuleKit` (the types a module declares its tools with), and every
tool-module's pure target (the query handlers).

- `JSONValue` — the one JSON type, `Codable`, with the small helpers a handler
  needs to read its arguments and fail with a message that names the argument.
- The framing: one JSON-RPC message per line, in and out; a partial line is
  held, an oversized one is refused rather than buffered.
- Both eras of MCP. Revision `2026-07-28` dropped the handshake: every
  request carries its protocol version and the client's capabilities in
  `_meta`, the server keeps nothing between requests, a connection is not a
  session, and `server/discover` is required. The revisions before it
  (`2025-11-25` back to `2024-11-05`) open with `initialize`. Clients of both
  kinds are in use, so `AgentConnection` serves both, as the specification
  allows: a request with the modern `_meta` is modern, an `initialize` starts
  a legacy connection. Methods: `initialize`, `server/discover`, `ping`,
  `tools/list`, `tools/call`; `notifications/progress` out,
  `notifications/cancelled` in.
- `AgentTool` — name, description, input schema, hints (read-only, view,
  edit), and an `async` handler returning JSON or a sentence, or throwing an
  `AgentToolError`. A tool error is an answer the agent
  reads ("the UEFI panel is not open"), not a protocol failure.
- `AgentArguments` — the readers every handler uses. An offset is taken as
  an integer or as hex text (`"0x7F3000"`), because a model reads addresses in
  hex everywhere and should not convert them back.
- The bounds: every list takes `limit` and returns `truncated` and `total`
  when it can count them; a byte read is capped at 4 KiB; an answer over
  the bound (24 KiB by default, 96 KiB in the app) is not sent, and the model is told to ask for less.

Nothing here knows about dumps.

### The relay

A command-line target in `project.yml`, copied into `Contents/Helpers` by a
copy-files phase. A couple of hundred lines: attach to the socket, copy stdin
to it and it to stdout, and **outlive the app**: a client starts this process
once and keeps it for the whole conversation, and an app may be quit and opened
again in the middle of one — running it from Xcode does exactly that. So when
the socket goes the relay answers every request with an error that says what to
open and where the switch is, waits, and attaches again when the app comes back.
A request the app had taken and not answered when it went is answered the same
way: the app will never answer it, and the client would otherwise wait out its
own timeout.
A client that does not restart a server which exited inside a session — Claude
Code does not — then never loses it, and the person never registers the server a
second time. Its exit is the client's: when stdin closes, the conversation is
over.

It launches the app with `open -g` and waits a few seconds for it only on its
**first** look, and only under `BYTERIPPER_LAUNCH=1`, which the client's
configuration carries when **Start ByteRipper when an agent connects** is on in
Settings ▸ Agent (off by default). Once only, because the promise the switch
makes is "open ByteRipper when an agent connects": a person who quits ByteRipper
does not want the server that is still running to open it again a moment later.
The relay reads none of the app's settings, so the choice travels in the
environment the client gives it. It knows nothing about MCP beyond reading the
`id` of a request, and of the app's answer to it, for those answers.

The app it starts is the bundle it sits in — or, for the installed copy below,
which sits in none, the app that installed it: each install records the
bundle's path beside the relay (`AgentEndpoint.appRecordName`).

The path a client is configured with is the **installed copy of the relay**,
beside the socket, not the helper inside the app bundle
(`AgentEndpoint.relayPath()`, written at every launch by `AgentRelayInstall`).
A bundle's path changes with the folder the app was built in — the app under
Xcode lives in DerivedData, whose folder is named after the *project's* path —
so a configuration naming it went stale as soon as the app was built from
another copy of the repository. The installed copy is one path for every copy of
the app on the account.

Settings ▸ Agent has a button that copies the configuration for Claude Code
(`claude mcp add --scope user byteripper -- <path>`, with
`--env BYTERIPPER_LAUNCH=1` after the name when the app is to be started) and
one for Claude Desktop (the JSON block, with `"env"` then), with that installed
path in it — the bundled helper answering whenever this launch did not install
it: a copy an earlier build left there is not this app's relay.

### `AgentService`

In the app target, `ByteRipperApp/Agent/`, on the main actor.

- Listens on `~/Library/Application Support/ByteRipper/agent.sock`, the folder
  0700 and the socket 0600: whoever can open it is the user already, and
  nothing reaches it from the network. No port, no token.
- Reads and writes off the main actor, dispatches each call to its tool, and
  hops to the main actor only for what touches the UI.
- One `AgentConnection` per socket connection, and any number at once. A
  connection is not a conversation — the protocol says so, and a client may
  restart its relay at any moment — so nothing the agent made hangs on one:
  annotations and background documents belong to the service, and go
  when the agent or the person clears them.
- Keeps a log of every call — tool, target, how long, how big the answer, the
  error if any — for the Agent window. Bounded, not persisted.
- While the service is on, a mark in the menu bar shows it, filled while a
  client is connected. The menu bar rather than a window's status bar: the
  person talking to the agent is typing in another app, with ByteRipper
  behind it.

## What a tool-module contributes

### Queries — answers from the bytes

A query depends only on the dump: the children of a UEFI node, a node's
fields, the nodes matching a name, what holds an offset, the ME analysis of
the region, the FIT table. It needs no panel and no session, so it is declared
on the module's **type**:

```swift
public protocol ToolModule {
    // …
    static var agentQueries: [ToolAgentQuery] { get }   // default: []
}
// ToolAgentQuery.run: (any ToolReadHost, AgentArguments) async throws -> AgentAnswer
```

and it runs against a **read host** — the part of `ToolHost` that reading
needs:

```swift
@MainActor public protocol ToolReadHost: AnyObject {
    var fileName: String { get }
    var contentSize: UInt64 { get }
    func read(_ range: Range<UInt64>) throws -> [UInt8]
    func snapshot() throws -> any ToolContentReader
}
public protocol ToolHost: ToolReadHost { /* everything else, unchanged */ }
```

For an open document the read host is the pane's own host; for a background
document it is the document. Both also answer `UEFITreeProviding`, which is
how every firmware module already reaches the shared tree
(`host as? any UEFITreeProviding`): an open pane hands over the tree in
`PaneUEFIState`, so a query asked while the UEFI panel is closed is answered
from the same tree the panel will use when it opens, and costs it nothing.

The handlers live in the module's pure target, next to `UEFINodeDetail` and
`UEFITreeSearch` that they reuse, and are tested by `swift test` over the dumps
the module's tests already use.

### Panel actions — what only the open panel can do

Select a node in the tree and unfold the path to it; say which node the person
has chosen; set the tree's search. These need the panel on screen, so they
run on the **session** — but they are declared on the type like queries, and
handed the live session when called, so the list never changes:

```swift
public protocol ToolModule {
    // …
    static var agentActions: [ToolAgentAction] { get }   // default: []
}
// ToolAgentAction.run: (any ToolSession, AgentArguments) async throws -> AgentAnswer
```

The list the agent sees does not change with what is open. Each module's
actions are listed always; called while its panel is closed, one answers
"the UEFI Structure panel is not open in this tab" and the agent decides —
`open_panel`, or `reveal` in the dump instead. Clients are not equally good at
`notifications/tools/list_changed`, and a list that holds still is one an
agent can plan against.

### Identifying a node

`NodeID` is an index path, exact and stable for the same bytes. The agent gets
it as a string (`"0.2.5.1"`) together with a readable path of names
(`"BIOS region / FV 7A9354D9… / Setup / PE32 image"`), and gives either one
back. A node in another dump is found by what it is — GUID, name, kind — not
by its index path: two images do not number their volumes the same way.

## The host's own tools

| Tool | What it does |
|---|---|
| `documents` | Every open document — tab, pane A or B, or fragment panel; file name and path; size; modified or not — and every background one. Each with the id the other tools take. |
| `focus` | The key window's active pane: caret, selection, the first byte on screen; and, from each live session, what its panel has chosen (`navigationMark` read as data). What "this" means when the person says "look at this". |
| `read` | Bytes of a range as hex, ASCII, UCS-2 or integers of a width and an endianness. 4 KiB at most. |
| `reveal` | Bring the document's tab forward, scroll to a range, select it (`select`, by default when a length is given). A navigation step, so Back returns. |
| `open_panel` | Switch a tab's tool panel to a module, through the same door the Tools menu uses: the panel that was there parks its state, and the switch is a navigation step. Refused while a sheet is up, blocking work is running, or a field is being edited. |
| `annotate` / `annotations` / `remove_annotations` | The agent's annotations (below). |
| `write` | Overwrite bytes in an open document as one undo step named by the agent's label. Only with the edit switch on, only overwrite — a write that would move bytes is refused. |
| `open_dump` / `close_dump` | A background document from a path. |
| `show` | Open a background document in a new tab, at a range. Never into a pane that holds a file. |
| `survey` | One query over many files (below). |

Saving is not a tool. Neither is closing a document the person opened.

## Annotations

Marks and findings were one thing to the person — a short text pointing at a
place — built as two: a mark drawn but gone with its document, a finding kept
but drawn nowhere. They are one now (issue #37), an **annotation**
(«заметка», «Anmerkung»): a title, a note, and a place in a file — a range,
or a UEFI node.

Zones belong to the session that published them, and `ToolController`
clears them when it stops — deliberately: nothing else draws zones. The
agent's annotations are therefore a layer of their own, kept by the service
(`AgentAnnotationTools`) and drawn by every pane that shows their file — in
the dump and the minimap's gutter as a fourth state: not the difference
background, not the red of an unsaved edit, not a tool's zone outline. A pane
asks for its file's annotations when it draws, so a file opened later shows
the ones made for it before; a part whose codecs keep the file's addresses
shows those over its stretch.

A relation — "this pointer leads there", "this checksum covers that" — is
named after the note in the Annotations window and under the pointer. Arrows drawn
across the dump come later, if that is not enough.

Annotations are kept for the session, not saved: they stay until the agent
removes them or the person clears them, whether the file is open or not. Not
with the connection: under the current protocol a connection is not a
conversation, and a relay restarted mid-conversation must not wipe what the
agent showed. One on a document never saved goes with it. The person makes
annotations too — on a selection of the dump, or on a node of UEFI Structure —
drawn in a hue of their own; bookmarks stay the person's navigation.

**Where they are listed.** The annotations are the app's, not a window's, so
they are listed once: in the **Annotations window**
(`NotesWindowController`), one for the app, a tab among the dumps' tabs. It is
made the first time it is asked for — Window ▸ Annotations, or the toolbar's
button after Segments — may stand empty, and is closed and opened again like
any tab. An agent's annotation made while the window is not in front of
anyone is counted on the toolbar's button, in the agent's hue, until it is.
A panel in every tab's dock was tried first and read as one list per window.

**The web edition keeps the panel.** It has no tabs, and one page is the
whole app: there the annotations are a panel of the dock, made with the first
annotation and gone with the last, with no ✕ — folded into its pill, never
closed — and the unseen count on the pill.

## Background documents and surveys

`open_dump(path)` reads a file into the app's chunked storage without a
window, read-only, and returns a handle. It is the same `BinaryDocument` an
open file is — not a second way of reading a file — held by `AgentService`
instead of a pane, with a `PaneUEFIState`-like object beside it for the tree.
Re-opening the same path with the same modification date returns the same
handle; a changed file is read again. Documents are let go least recently used
first, past either of two bounds set in Settings ▸ Agent: how many files (8
until changed, up to 64), and how many bytes they hold between them — what was
read of the files and what their compressed sections decompressed to (1 GiB
until changed, up to a quarter of the Mac's memory). The one asked about last
is kept; one let go keeps its id, and naming it reads the file again.

`survey(paths | folder, query, group_by, limit)` runs one module query over
many files and returns the aggregate, not fifty answers: for each distinct
value, how many files and which. Files are read in parallel up to a bound,
with progress notifications and cancellation. The query is one of the
module's query tools with its arguments — not code — and `group_by` names a
field of its answer. Detail comes after, by `open_dump` on the files that
matter.

What a survey leaves is an **annotation** on each file that matches (above):
listed in the Annotations window, a click opening the file at that place, and drawn
over the bytes when it is open. A claim about seven files out of fifty becomes
seven lines the person can check.

## Language

An agent is answered in English while the window speaks the person's
language. Nothing switches the language for a call: a window built during
one came out in the wrong language (the Annotations pill read "Annotations"
in a Russian window until a click redrew it), and a reader of the code could
not see which words were whose. Every word says whose it is where it is made:

- `L(_:in:)` gives a key in a named language — `.english` in an agent's
  answer, `Localization.appLanguage` in a panel.
- A presenter shared by a panel and an agent (`UEFIDetail`, `UEFITreeDisplay`,
  `FITPresenter`, `MEACurator`…) takes `in language: AppLanguage` and passes
  it on; a panel asks with the app's language, an agent query with `.english`.
- A word made where nobody reads it yet — a parser naming a node it made up
  ("Free space", "LENV block 2"), a finding, a codec's badge — is a
  `LocalizedText`, put into words by whoever shows it (`text(in:)`). A node
  keeps its made-up name in English in `name`, and in words in `nameText`
  (`displayName(in:)`).
- The pure targets the agent reads from (`UEFIImage`, `LenovoDMI`,
  `PartCodec`, `UEFIContentSource`, `MEPresentation`, `MEATool`, `FITTool`,
  `UEFITool`) declare the app's-language `L()` unavailable
  (`WordsInALanguage.swift`), so the compiler finds a word that slips in.
- `AgentModuleToolsTests.testNoAnswerSpeaksTheWindowsLanguage` walks every
  node of six images with the window in Russian and finds no Cyrillic in any
  answer.

The agent's tool names and descriptions are read by the model, not by the
person, and stay in English without `L()`; `Design/LOCALIZATION.md` says so,
so the coverage script does not count them as strings a language is missing.

## Edits

A `write` is a `ToolTransaction` through the pane's host: one undo step, red
until saved, refused on a read-only file. Checksums are put right by the code
that already does it (`ChecksumRepair`, `UEFIRebuild`), offered to the agent
as a module action, not computed by the agent. The edit switch in Settings is
off by default; when it is off, `write` answers that and names the switch.

## The web edition

The same contract; its own transport.

- **Electron.** The main process listens with Node's `net.createServer` — a
  Unix socket on macOS and Linux, a named pipe on Windows, one call — and
  relays each line to the page through the preload bridge, beside `setMenu`.
  The tools run in the renderer, where the documents and the parsers are. The
  relay a client launches is the app's own executable with
  `ELECTRON_RUN_AS_NODE=1` and a script, as long as the `RunAsNode` fuse stays
  on; a small binary if it is turned off.
- **Browser.** A page cannot listen. The relay would serve a WebSocket on
  loopback with a token, and the page connect to it — with Chrome's
  local-network permission prompt and a relay installed separately. Not
  planned.

`ByteRipperWeb`'s `Design/GAPS.md` gets a row when stage 2 lands here.

## Stages

Each ends in something that works and is committed.

0. **Out of the sandbox** — #30.
1. **AgentKit.** JSON, framing, both eras, registry, bounds. Done when
   `swift test` drives a legacy handshake and a modern discover-list-call
   through it, cancellation and progress included. *(Done. The transcripts in
   the tests follow the schemas; a real client's is recorded at stage 2, where
   there is a socket to record it on.)*
2. **The loop, end to end.** Relay, service, the Settings switch, the menu
   bar mark, the Agent window with the log; `documents`, `focus`, `read`,
   `reveal`. Done when Claude Code answers "what is under the caret" and "go
   to 0x7F3000", and Back returns. *(Done. Claude Code 2.1.292 speaks the
   modern era and refused the tool list until it carried `ttlMs` and
   `cacheScope`; its recorded requests are `RecordedClientTests`. The
   protocol document waits for stage 3, when module tools give it something
   beyond four host tools to fix.)*
3. **UEFI queries and actions.** `ToolReadHost`; `agentQueries` and
   `agentActions` on the seam; answers in English (see "Language"); `uefi_tree`,
   `uefi_node`, `uefi_find`, `uefi_at`; `uefi_select`, `uefi_selection`;
   `open_panel`. Done when, with the FIT panel open, "find the Setup variable
   store and show it to me" ends with the UEFI tree open on it. *(Done, checked
   on `CSME 12.BIN` through the relay: `uefi_find` with `exact` finds the four
   copies of `Setup`, `open_panel` switches the panel, `uefi_select` opens the
   tree to the node and the dump scrolls to it. `Design/AGENT_PROTOCOL.md`
   starts here.)*
4. **Marks.** The layer, its drawing, the window's list, relations as pairs.
   *(Done: `mark`, `unmark`, `marks`; a dashed outline in `ZoneColors.agent`
   with a wash under the bytes; the note under the pointer; the Agent window's
   Marks page, a double-click going to the bytes. Not yet: marks on the
   minimap's gutter, and pinning a mark as a bookmark. Marks and findings were
   merged into annotations later — issue #37.)*
5. **Background documents.** `open_dump`, `close_dump`, `show`, `survey`,
   findings. Done on the AMD and Intel dumps in `~/Desktop/ME`: one survey
   question answered across all of them, its findings clickable. *(Done. A
   background document is a `PaneViewModel` no window shows, so every query
   answers about it unchanged. Checked on five dumps from `~/Desktop/ME`:
   `survey` of `uefi_find` for `Setup` grouped by `total`, eight seconds with
   every compressed section opened. Found on the way: the first read of a
   folder macOS guards waits in the kernel for the person's answer, and on the
   main thread that froze the app — listing and the first read of a file now
   run off it.)*
6. **ME, FIT and NVRAM.** The ME and FIT modules' queries; `variables` across
   VSS, NVAR and the rest, and a comparison of two documents' variables by
   name and GUID. *(Done. `fit_table`, `me_summary`, `me_tree`, `variables`
   and `variables_compare`. The comparison is a third kind of module tool —
   `ToolAgentComparison`, a question about two documents — so the keyed
   matching stays with the module that knows what makes two entries the same.
   The ME analysis an agent asks for is kept for the panels only when the
   bytes held still meanwhile, which needed `ToolReadHost.contentVersion`.
   Checked on the five dumps: `1.bin` against `2.rom` in under four seconds —
   another SSD's model and serial in `WBMN` and `WBSN`, another `UnlockID`,
   `MemoryConfig` retrained; a `survey` of `variables_compare` against `1.bin`
   and one of `me_summary` grouping the folder by ME version.)*
7. **Edits.** `write`, the edit switch, checksum repair as an action.
   *(Done. Checksum repair became a module edit rather than a panel action —
   `ToolAgentEdit`, computed by the module with its panel closed and applied
   only by the app, so no module can write by another door: `uefi_fix_checksum`
   and `fit_fix_checksum`. `write` takes an `expect` so a patch lands only on
   the bytes the agent read. The undo step is named in the app's language
   (`L(_:in: Localization.appLanguage)`), from the agent's own label. Checked in a
   Russian UI on a copy of `CSME 12.BIN`: the FIT checksum broken by `write`,
   reported by `fit_table`, put right by `fit_fix_checksum`; two undo steps,
   the file on disk untouched.)*
8. **Byte comparison.** Asked for by an agent that compared two dumps with
   `read` and `variables_compare` and could not say whether the BIOS volumes
   and the rest of ME differ. `diff`: the runs where `document` and `against`
   differ by absolute offset — the window's own `DiffEngine` and its hunks,
   so the runs are the ones A/B shows — merged across `merge_gap` matching
   bytes, exact `totals` over the whole range, pages behind an `after`
   cursor that refuses once either document has changed, the longer file's
   tail reported apart and not counted. Each run says `where` it is: the
   top-level area (region, volume, ME partition) and the deepest node that
   covers it whole — a common ancestor, never a run split at a boundary.
   `summary` gives the areas instead, those with no differences too.
   `structure`: `auto` or `none`. Counts are numbers, addresses hex. Then
   `compare`, the two documents as an A/B pair in a new tab, and
   `reveal_diff`, the next or previous difference in that pair through the
   window's own navigation. No alignment: shifted data is one long run, and
   the description says so. Checked on `1.bin` against `2.rom`: the EFS
   header at `0x267000–0x267010`, eleven bytes; the descriptor, MFS header
   and FLOG the same; the NVRAM runs named as `variables_compare` names them.
   *(Done. Where a run is comes from a fifth kind of module tool,
   `ToolAgentLocator` — areas and the deepest covering node — so the app knows
   no tree. On `1.bin` against `2.rom`: 540 runs, 197 819 bytes, all in ME's
   Data partition (MFS, and EFS's header at `0x267000`, eleven bytes as
   foretold) and in the NVRAM store; every BIOS volume, the descriptor and the
   rest of ME the same. The comparison takes 0.12 s; placing it took five
   seconds a call until the ME file names were looked up in one pass over
   `FileTable.dat` instead of one per file — which `me_tree` and the ME
   Analyzer's own naming paid too, and the analysis twice more. Not done:
   MFS and EFS files have no address in the model, so a run stops at the
   partition; that needs the analyzer to keep each file's fragments (#32).)*
9. **ME file comparison.** Byte comparison is the wrong question inside MFS:
   the volume moves its pages to spread the wear, so one machine's two dumps
   hold the same file at different addresses, and most of what `diff` finds
   there is pages moved, not files changed. Two dumps' files are compared by
   what they hold instead, keyed as `variables_compare` keys variables. Three
   layers, the first two for the panel as much as for the agent:
   - *The model* (`MEFirmware`): each MFS and EFS file keeps its `extents` —
     the stretches of the dump it is stored in, in the file's order, so that
     the bytes of the extents one after another are the file — and a digest of
     its content, the Integrity table left off. Both optional, so an analysis
     saved before them still reads. Files a legacy volume keeps inside its
     low-level files 6–8 (the home directory, the configuration streams) come
     second.
   - *The comparison* (`MEPresentation`, pure): two analyses' files matched by
     volume and index or file ID — the same, different, only in one —
     with sizes, extents on both sides, how many bytes of the content differ
     and whether the Integrity table does, and a file whose chain is broken
     said to be that, never "different". Names are put on by the table the
     panel names its rows with. A panel shows this result later; it computes
     nothing of its own.
   - *The agent*: `me_files_compare` in the ME module, a `ToolAgentComparison`
     like `variables_compare`; and the ME locator names the file a `diff` run
     falls in, from the extents.
   Highlighting a file's fragments on screen is #31 and waits for the panel.
   *(Done. An EFS file's extents are its stored bytes after its 4-byte
   metadata, cut at each Data page's footer; an MFS file's are one per chunk,
   never joined across the CRC between two. The bytes read through them are
   checked against the analysis's digest, so a dump edited since is judged by
   the digests. `encrypted` comes from the file table: an encrypted file
   written again differs in nearly every byte. On `1.bin` against `2.rom`:
   136 MFS files, 120 the same — 23 of them moved, 23 written again with the
   same content — and 16 different, the PTT, DAL and `si_features` files
   among them; EFS not compared, its System page in `2.rom` erased. Against
   another board's `CSME 15.bin`, EFS too: 9 of 13 files differ, one only in
   `1.bin`. Ten seconds for the first call, both analyses; 0.12 s after.
   `diff` now names a file for 7 of the 107 runs in the Data partition — the
   rest span chunks of two files or more, which is why the file comparison is
   the question to ask there.)*
10. **Pages within the size bound.** Asked for by an agent whose `diff` with
   `limit` 200 was refused whole at 35 KB: an answer over the 24 KiB bound is
   not sent, and a model cannot know beforehand what `limit` fits, since an
   item's size is the data's. `limit` becomes a ceiling: a page stops at
   `limit` items or at the item that would pass the bound, whichever comes
   first, and ends with `next` — null when nothing is left — to pass back as
   `after`; a page the bound cut says `truncated: "size"`. One mechanism in
   `AgentKit` (`AgentPage`), the size counted on the answer's own compact JSON
   with room kept for `next`; a cursor bound to the documents' content and the
   question, refused once either changed. Every tool that answers a list:
   `diff`, `uefi_tree`, `uefi_find`, `me_tree`, `variables`,
   `variables_compare`, `me_files_compare`, `survey`, and `findings` and
   `marks`, which get a `limit`. Lists in turn (what only one document holds,
   then the other) are paged as one sequence. An item too large alone is
   shortened by its tool and marked `truncated: "item"`, or the call is refused
   naming it. The bound stays; answers that are not lists keep being refused
   whole.
   *(Done. The bound reaches a tool on its arguments
   (`AgentArguments.answerBound`); `survey` gives the tools it runs none,
   since their answers are not sent. An item too large for any page is
   shortened wherever it falls — `diff` keeps the deepest place, `uefi_tree`
   drops `below`, `variables` the value, `me_files_compare` keeps 16 stretches
   a dump, `survey` the start of the value's JSON — and one that would fit a
   page of its own waits for the next page. A survey's later pages are cut
   from the run that made the first; a cursor of another survey is refused
   without running anything. `findings` and `marks` page with a cursor bound
   to the list itself. The `note`s that said "raise `limit`" are gone.
   Checked on the dumps: `diff` of `1.bin` against `2.rom` with `limit` 200,
   five pages of 143, 127, 131, 130 and 9 runs, none over 24 576 bytes —
   540 runs and 197 819 bytes, as the totals say; `me_files_compare` with
   `extents` against `CSME 15.bin`, 332 files over five pages; `uefi_find`
   of every File in `CSME 15.bin`, 636 over eight.)*
11. **Search and extract.** Asked for by an agent looking for where a dump
   keeps the serial number and the model: nothing searched the bytes, and the
   SMBIOS modules sit in LZMA sections no tool could read. Three tools:
   `find_bytes`, every match of a text (ASCII, UTF-16LE or both, any case or
   not) or of hex bytes with `??` for any byte, in a document, a range or one
   UEFI node — inside a compressed section, in what it decompressed to — each
   with `where` as `diff` places a run, a `preview` around it, an exact `total`
   and pages; `uefi_node_data`, a node's bytes as `read` shows them, a node in
   a compressed section included, at offsets inside the node; `open_part`, a
   range or a node opened as a part over its parent, as Open Zone and the UEFI
   panel's Open open one, so two blocks at different addresses compare from
   zero with `diff`. The search is the find bar's own engine, given masks,
   overlapping matches and a decompressed buffer to search; the find bar
   itself learns the first two in #33.
   *(Done. A compressed section named as `node` is searched in what it
   decompresses to — its own bytes are compressed and hold no text — and
   `uefi_node_data` reads that buffer as part `decompressed`. A part opens as
   a fragment panel over its parent, the window's one place for a part, linked
   and put back with Update in Parent; `compare` of a part, which has no file,
   opens copies in a new tab and says so. Checked on `1.bin` and `2.rom`:
   `$DMI` at 0x6CF000 in SMBIOS Update, `$BVDT` at 0x6CE000 before `$V1.18`,
   in 0.1–0.5 s over 16 MiB; "Acer" in PK, KEK and db is ASCII, inside their
   certificates — not UTF-16, as the request had it; "WDC PC SN530" in
   `1.bin` alone, through `survey`; `SmbiosUpdateDxe`'s PE32 image starts with
   `MZ`; 157 "Acer" in the decompressed DXE volume that no tool could read
   before; MemoryConfig opened as parts of the two dumps differs in 1361
   bytes, 824 runs, as `variables_compare` counts. `FF FF` over a whole dump,
   4.4 million matches, takes seven seconds in a debug build and a tenth of
   a second in a release one.)*
12. **Help and release.** The help page in en, ru and de with its anchors; the
   Settings controls through `ControlHelp`; the protocol document marked
   version 1; the README; whether an ad-hoc signed, quarantined helper runs
   when a client launches it, tried on a clean account. *(Done. The help, the
   README and the Settings controls landed with the stages they describe; the
   protocol document is version 1; the helper runs when a client launches it —
   checked by hand, 2026-11-16 — so the window's button needs no step that
   clears the quarantine attribute. Issue #23 closed.)*

Stages 3 and 4 can swap. Stage 6 is where the work for #4, #6 and #8 starts
paying.

## Testing

- `AgentKit` by `swift test`, including malformed input and a peer that
  closes mid-line.
- Each module's queries by its own `swift test`, over the images its tests
  already build or read.
- The host tools in the app suite through an in-memory connection, not the
  socket: a test opens a file, calls `focus`, `reveal`, `open_panel`, and
  checks the window, the selection and the history.
- One smoke test through the real socket and the real relay.

## Cost

AgentKit, a day and a half. The service, relay, window and settings, three
days. The seam changes and the UEFI tools, three days. Marks, two. Background
documents and surveys, three. ME, FIT and NVRAM, three. Edits, one. Byte
comparison, two. ME file comparison, two. Pages within the size bound, one and a half. Search
and extract, two. Help and translations, one and a half. About 24 days,
180–190 hours — three times the
original #23, because what is built now is a feature of the app and not a tool
beside it.

## Open questions

- **The ME analysis has no shared home.** The UEFI tree lives per pane in
  `PaneUEFIState`; the ME analysis lives in the ME Analyzer's session and goes
  with it. A query that wants it with the panel closed would parse the region
  again. It needs a per-document cache like the tree's — decided at stage 6.
- **What a survey's query may be.** One query tool and a `group_by` is the
  start; whether it needs a filter, or two fields at once, is learnt on the
  first real survey.
- **Annotations across a relaunch.** Gone when the app quits (issue #37
  settled it for the session). If they turn out to be wanted later, that is a
  project file (#19).
- **Which era clients speak.** Both are served. Which one Claude Code and
  Claude Desktop actually open with is recorded at stage 2, and the protocol
  document says which transcripts the tests are checked against.
- **The relay and Gatekeeper.** Settled at stage 12: a quarantined helper
  inside an app the person has already let run is let run by a client, so
  nothing clears the attribute.
- **A chat inside the window.** Not in this plan. Everything above is what
  such a panel would call; whether to build one is decided after the external
  client has been used on real work.
