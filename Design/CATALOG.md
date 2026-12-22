# The repository's catalogue: models, boards, firmware, modules (agreed 2026-12-22, revised 2026-12-22)

After RM, ECM and Coder2 on drafts 1 and 2, and the person's words. What
matters is a module tied to a board and a firmware version. A dump's file is
only where the bytes came from. The tie is made once, when the module's review
begins, and the file is forgotten after that.

## Why

The store names a module by its SHA-256 and nothing more. A module's project
records the one document it was first made from, matched by the file's name;
28 of 247 modules on bserver record none. No device is a record. Nobody can
see which models' and boards' firmware the server has reviewed.

## Terms

- **Device**: a model as its maker sells it. Fields: `vendor`, `model`,
  `board` (`NM-D562`), and a free `note`. One board in two models is two
  devices, since each model can carry a BIOS of its own. The tree shows
  model, then board.
  - Each of `vendor`, `model` and `board` may be unknown: entered empty in the
    console and filled in later. The tree shows "Unknown model" or "Unknown
    board" until then. Filling a field in changes no link: the modules stay
    under the device.
  - The same holds for a firmware's version and chip: an instance gets its
    version when it is known, and keeps its modules.
- **Firmware**: one version of one chip's firmware, the node modules stand
  under. Fields: `devices` (at least one; one build can serve two models),
  `profile` (`uefi`, `ec` or `other`), `chip` (an EC's controller such as
  `IT8227E`, or a BIOS's flash part), and `version`.
  - A firmware with no version is an **instance**: the bytes of one board whose
    version nobody has named. It is shown as "BIOS dump" or "EC dump" by its
    profile, numbered when a device has more than one.
  - Equal version strings never merge two firmware by themselves.
- **Link**: a module tied to a firmware. A module may have links to several
  firmware: an identical module used by several boards, once each link is
  confirmed. A link is either **confirmed** or **proposed**.
- **Dump**: bytes the server was given, named by their SHA-256. It is a source
  of bytes, not a node of the catalogue. The server remembers which firmware a
  dump was given to, so it can propose links for the modules made from it.
  The file's name is kept as an optional note.
- **Catalogue**: devices, their firmware, and under each firmware the
  published modules confirmed there. Each module shows its readiness, which
  is the code navigator's three circles (Ghidra's analysis only, a review
  begun, a review complete; `ToolRowMarks.CodeReadiness`), and its revision.
  - A firmware with no confirmed module is listed, empty.
  - A module with no published revision is never listed.

## Rules

C1. **A link names the module by its identity**: the SHA-256 `ghidra_create`
    gives, which is E1's identity for an EC image. Creating a link reads no
    bytes.

C2. **Who links, and on what evidence.**
    - The administrator links in the console, with the right `catalog`. When a
      dump is added in the console, its form takes the model and the board
      (and the version, when known), and the dump is given to that firmware
      at once.
    - A review agent links through `code_catalog_link` (TOOL_CONTRACTS §20.1).
      It must name the model and the board of every module it begins to
      review. It may take them from where they are shown:
      - the dump itself, where its bytes name them (an SMBIOS/DMI product
        name, a board id, a BIOS version string);
      - the person's words in the session;
      - the session's context: what the person said or showed about the dump
        — a note the person wrote to the document in the console ("Legion 5
        NM-D562"), a label on the board they read out, a photo, a ticket — or
        what the person or the console says that a manager's brief passes on.
        A file's name is not context, even one the person typed.
      It records which of the three it was, and a quote of the evidence.
    - What a dump says depends on the dump, and each kind of evidence names
      what it names:
      - SMBIOS/DMI names the model (product, family), seldom the board: its
        baseboard is usually the maker's code, not the ODM's board name. The
        board needs its own evidence.
      - A repairer may have written a dump's DMI from another unit or a clean
        image. DMI is the model's evidence unless the person said it was
        rewritten; in doubt, ask.
      - An EC chip read names neither. ITE's kit string
        ("ITE8380-EC-V0.00") and the ODM project code it answers with are
        not a board, so only the person's word or note is evidence there.
    - Where nothing names the model or the board, the module stays unlinked
      until the person is asked. An agent that talks to the person asks; a
      subagent says so in its report, and the session that briefed it asks.
      A link waiting never stops the review itself: only the link waits.
    - The person may answer that the model or the board is not known. The
      device then has that field empty, linked on the person's word with a
      quote saying so, and the field is filled in later in the console.
    - In the console, a dump is added with whatever is known; any field may
      stay empty and be set later.
      A sibling module, or a file's name alone, is no evidence (as ghidra-ec
      2a keeps a board).
    - The person's word, whoever records it, wins over a proposal or the
      dump's text.

C3. **When a link is made.** Once, at the start of a module's review:
    - If the module is made from a dump already given to a firmware,
      `ghidra_create` proposes that link, and the agent or the administrator
      confirms it.
    - Otherwise the agent links it on the evidence of C2, or the
      administrator does in the console.
    After that, nothing about the file matters. A module the server already
    held before the catalogue is linked once, by hand, at the install.

C4. **The same module on another board.** When a dump of another firmware
    holds a published module byte for byte (its identity, as C1 names it), the
    server proposes a second link. It becomes part of the catalogue once the
    administrator, or an agent on the person's word, confirms it. Identity
    alone never confirms one.

C5. **Kinds.** An EC module is linked only to an `ec` firmware, a PE32/TE
    module only to a `uefi` one. An EC image found in a BIOS flash is not part
    of the BIOS. Its module is proposed to the device's `ec` firmware that
    already holds that same module, and, where none does, to a new "EC dump"
    instance. It is never proposed to an `ec` firmware holding another EC
    module: two EC builds of one device are two firmware (as NM-D711's are).

C6. **Finding a dump's modules** is the composition walk
    (`UEFICatalogWalk`). It runs on a dump given to a firmware: the modules
    of the dump that are already published get a proposal (C3, C4), and the
    EC images in it get proposed EC firmware (C5). Its result is a cache,
    stored under the dump's SHA-256 and the walk's version, never a record
    the catalogue shows. A newer walk computes it again. A dump the server
    knows only by the app's `dump_sha256` has no bytes there: it is not
    walked, so it gives no `same_bytes` proposal and no EC cut, until its
    bytes are uploaded.

C7. **The catalogue is an index, not a source.** It shows which models',
    boards' and versions' firmware is reviewed, and it decides nothing. A
    review reads the bytes the person gave, and every board rule (§16.1
    `board:`, ghidra-ec 2a) keeps its own way of knowing the board. A module's
    review rules follow its kind as `ghidra_create` set it, never its links.

C8. **Not linked.** A published module with no confirmed link stands under
    "Not linked", together with its proposals, until someone links it.

C9. **Readers.** One answer of the server, the same for all three, and the
    app computes nothing:
    - the console's Catalogue page;
    - the app's Analysis Server tab (C12);
    - agents, through `code_catalog`, a reading tool on the read-only
      accounts' list.

C10. **Republish by firmware.** §8.5's `document` becomes a firmware: every
    module confirmed under it, each once. §8.5 never republishes an EC
    module, so an `ec` or `other` firmware is refused with that reason.

C11. **Formats.** The book (devices, firmware, links, dumps) is a new store
    record with a tag, a version and fixtures. An older app ignores it. The
    app asks the server's catalogue version, and shows nothing from a server
    whose version it does not know. The store's mirror carries the book.

C12. **The app's Analysis Server tab.**
    - **Opening.** From the Window menu, and always from a click on the
      server's cloud.
    - **The connection.** It shows the connection's state (the server,
      whether it answers, since when) and a button to Settings ▸ Code
      Analysis. With no connection, only the error.
    - **The tree.** The navigator on the left is model → board → firmware (by
      version, or the instance's name) → module.
    - **A module's row.**
      - Readiness is the code navigator's circle after the name, with no
        word: empty (Ghidra's analysis only), half (a review begun), full
        (complete).
      - The row wears the (i) of the UEFI Structure panel's rows: the same
        popover, name, summary and **Open with Code**.
      - A double click opens the code in a tab of its own.
    - **Shared code.** Rows, badges, the (i), the popover and the opening
      are the code panel's and ToolModuleKit's own
      (`ToolPanelModuleInfoButton`, `CodeReadiness`), not a copy. The tab
      only adds the tree and the connection's state.
    - **A server of another catalogue version.** The tab shows the
      connection's state and a sentence saying the server is newer or older
      than the app, and no tree.
    - **The workspace.** The tab is not kept in the workspace. A code tab it
      opens is the code tab there is today, so the workspace's format does
      not change.

## Order of the work

Each step is committed and pushed when its cases pass. The server steps are
installed together, after one review, one run and one trial (TOOL_CONTRACTS
R5).

1. **Contract.**
   - `code_catalog` and `code_catalog_link` in TOOL_CONTRACTS (§20, §20.1).
   - `ghidra_create`'s proposal, added to its answer.
   - Sent to Coder2, RM and ECM.
2. **Records** (`Packages/CodeAnalysis`, pure, tests in memory): the book with
   devices, firmware, links and dumps, its tag, version and fixtures. Schema 1
   as committed in 1fa665d4 never left the repository (no server wrote it),
   so it is redefined, and its fixtures are replaced.
3. **The walk** (done, 6393029d, 473e5bf9): a dump's modules with their
   identity, and its EC images.
   - CatalogUnion and its differences go: dumps are not compared.
4. **The catalogue's answer** (pure): the book and the published modules'
   states to the tree, with "Not linked" and the proposals.
5. **Server.**
   - The book is kept beside `documents.json`.
   - A dump is recorded when its bytes arrive, and a module made from it is
     tied to it: by the document's bytes on the server, and by `dump_sha256`,
     an optional field the app adds to `ghidra_create` (§20.2).
   - Proposals: at `ghidra_create` (C3), and from the walk of a dump given to
     a firmware (C4, C5).
   - The right `catalog`.
   - `code_catalog` on the read-only list, and `code_catalog_link` on the
     review accounts'.
   - §8.5 by firmware (C10).
   - The rules reach the reviewers with the tool: ghidra-review §2 (open,
     take, publish) names the model and the board through
     `code_catalog_link` (RM), ghidra-ec §1 the same for EC (ECM), and the
     review kit on the server carries them.
6. **Console.**
   - The Catalogue page: the tree, device and firmware forms, linking a
     module, confirming proposals, giving a dump to a firmware.
   - The form that adds a dump takes its model, board and version (C2).
   - One action confirms every proposal of a firmware: the install's ~247
     modules are confirmed firmware by firmware, not one by one.
   - Help anchors, the English page, and its translations through
     Translator.
7. **Install** (RM GO, ECM yes, writes compared).
   - The administrator gives each dump on the server to its firmware, by the
     notes the person wrote to the documents.
   - The walk proposes a link for every published module those dumps hold
     (C4, C6), and the person confirms them firmware by firmware.
   - What stays in "Not linked" (modules of deleted documents, and those that
     recorded no source) goes to the person as one list.
8. **App.** `ghidra_create` sends `dump_sha256`. The Analysis Server tab
   (C12):
   - the Window menu command, the cloud's click;
   - the connection's state and the Settings button;
   - the tree with the code panel's rows, (i), popover and opening;
   - help anchors, the page, and its translations.

## Closed

- NM-D711's two EC modules are two builds, so two firmware:
  - the chip read 4cd959a4…, linked at the install to an EC instance of
    board NM-D711, with no file needed, once the person names its model: the
    module's name gives the board, not the model;
  - the BIOS copy d9039697….
