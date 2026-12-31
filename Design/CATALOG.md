# The repository's catalogue: boards, firmware, modules (agreed 2026-12-22, rewritten 2026-12-22, boards first 2026-12-22)

After RM, ECM and Coder2 on drafts 1 and 2, and the person's words. What
matters is a published module tied to a board and a firmware version. A dump
is only material for a review: where a module's bytes came from. The
catalogue is made by publishing, never by adding a dump.

## Why

The store names a module by its SHA-256 and nothing more. A module's project
records the one document it was first made from, matched by the file's name;
28 of 247 modules on bserver record none. No device is a record. Nobody can
see which models' and boards' firmware the server has reviewed.

## Terms

- **Dump**: bytes given to the server for review, named by their SHA-256.
  Dumps are added to the console and removed from it at will. Adding one
  gives a source to each module of the store found in it (C4), and so links
  those already published once the dump is described; it makes no firmware
  of its own (no firmware is empty). Removing one changes nothing in the
  catalogue.
  - A dump carries a **description**: `board`, `profile` (`uefi`, `ec` or
    `other`), `vendor`, `model`, `version` and `chip`. The administrator
    writes it in the console when the dump is added, or later.
    - **The board is required**: the board is what names the hardware a
      firmware was built for, and a description with no board is refused.
      Without it every module would end in one heap.
    - Every other field may stay empty: it is not known, and may be filled
      in later.
  - A dump with no description saved is a dump nobody has described.
  - The file's name is kept as an optional note.
- **Composition**: the identities of every module a dump holds (C1): each
  PE32/TE image of a BIOS dump, the EC image of an EC dump. It is computed
  once per dump, by the server from the dump's bytes, or by the app from a
  dump open there, which sends it with the first `ghidra_create` from that
  dump (§20.2). It is kept under the dump's SHA-256 and the walk's version,
  and is what tells two dumps of one board apart (C3).
  - Two compositions are compared only at one walk version. A newer walk
    computes the server's own dumps again and keeps the older version's
    composition beside the new one, so a dump an app still walks at the older
    version has one in common; it re-ties nothing already tied (C3 "A dump is
    tied once").
- **Source**: a dump a module is known to come from. It holds the dump's
  SHA-256 and a copy of the firmware the dump describes. It is recorded two
  ways, and says which (`by`):
  - `create`: `ghidra_create` makes or opens the module from the dump;
  - `walk`: the server finds the module in a dump it holds, by the module's
    identity (C4).
  One module and one dump have one source, whichever way came first; the
  other way adds itself to its `by`. The administrator may also give a module
  its firmware on the Catalogue page, on the person's word: that is a source
  with no dump. A module in several dumps has several sources. A source
  outlives its dump: removing the dump removes nothing.
- **Device**: a board, with the model it is in when that is known. Fields:
  `board` (`NM-D562`, always known), `vendor`, `model`, and a free `note`.
  One board in two models is two devices when their firmware differ.
  - `vendor` and `model` may be unknown and filled in later, in the console.
    Filling a field in changes no link.
- **Firmware**: one version of one chip's firmware, the node modules stand
  under. Fields: `devices` (at least one; one build can serve two models),
  `profile`, `chip` and `version`.
  - A firmware with no version is an **instance**: the firmware of one dump
    whose version nobody has named. It is shown as "BIOS dump" or "EC dump"
    by its profile, numbered when a board has more than one.
  - Equal version strings never merge two firmware by themselves; equal
    compositions do (C3).
- **Link**: a module tied to a firmware. The relation is many to many: a
  firmware holds many modules, and one module, byte for byte the same, may
  stand under several firmware.
- **Catalogue**: boards, their firmware, and under each firmware its linked
  published modules.
  - **The board is the top of the tree.** A board's node is named by the
    board alone ("LA-L181P"), unless the board has firmware that differ for
    different models. Then each model's firmware stand under a node named
    by the board and the model ("LA-L181P (Acer Nitro 5)", "LA-L181P (Acer
    Predator Helios)"), and a firmware with no model stays under the board's
    own node. Each module shows its readiness, which is the code
  navigator's three circles (Ghidra's analysis only, a review begun, a review
  complete; `ToolRowMarks.CodeReadiness`), and its revision.
  - **No firmware is empty.** A firmware exists in the catalogue only while at
    least one module linked to it is published. A device exists only while
    one of its firmware does.
  - **Every module of the store is listed.** A module the store holds a
    published revision of (Ghidra's analysis is one) stands in the catalogue:
    under each firmware it is linked to, or, with no link, under "Unknown"
    (C8). A module with no published revision is not in the store, and
    is never listed.

## Rules

C1. **A module is named by its identity**: the SHA-256 `ghidra_create` gives,
    which is E1's identity for an EC image. A source and a link name the
    module by it, and making one reads no bytes.

C2. **Where a module's firmware is known from.** In this order:
    - **The dump's description**, written by the administrator in the
      console. It is the person's word; an empty field in it is the person's
      word that the field is not known.
    - **A review agent**, through `code_catalog_link` (TOOL_CONTRACTS §20.1),
      when the module's dump has no description. It must name the board of
      every module it begins to review, and the model when it is shown. It may take them from
      where they are shown:
      - the dump itself, where its bytes name them (an SMBIOS/DMI product
        name, a board id, a BIOS version string);
      - the person's words in the session;
      - the session's context: what the person said or showed about the dump
        — a note the person wrote to the document in the console ("Legion 5
        NM-D562"), a label on the board they read out, a photo, a ticket — or
        what the person or the console says that a manager's brief passes on.
        A file's name is not context, even one the person typed.
      It records which of the three it was, and a quote of the evidence. An
      agent's description is replaced only on the person's word or by the
      administrator, never by another agent's reading of the dump or the
      context. What it names becomes the description of the module's dump too, so the next
      module made from that dump has its firmware without asking again. An EC
      image cut from a BIOS dump is the exception: what its reviewer names
      describes no dump (C5).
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
    - Where nothing names the board, the agent does not guess. An agent that
      talks to the person asks; a subagent says so in its report, and the
      session that briefed it asks. Until the board is named, the module
      stands under "Unknown" (C8). The person may answer that the model is not
      known: it is then empty, on the person's word, with a quote saying so.
      A board is never accepted as not known. Waiting for an answer never
      stops the review.
    - **A dump that differs is identified.** Where a dump's composition
      differs from every firmware of its board and profile (C3), its
      description names a version, a model, or both, that tell it from them.
      The agent, or the administrator, names them, from the dump's text (the
      BIOS version string, DMI's product name) or the person; filling a field
      the administrator left empty is not replacing the description.
    - A sibling module, or a file's name alone, is no evidence (as ghidra-ec
      2a keeps a board).
    - The person's word, whoever records it, wins over the dump's text.

C3. **Publishing or a walk makes the link.** A module is linked to the firmware its
    source describes when it has both a published revision and a source with
    a firmware known (C2): at its first publish, or, for a module already
    published, at the moment the source is recorded or its firmware becomes
    known.
    - **First by composition.** A dump whose composition, at one walk
      version, is the composition of a dump already tied to a firmware of the
      same board and profile is
      that firmware, whatever its description's model and version: for the
      code it is the same dump, whichever model it was read from. Its model is
      not added to the firmware.
    - **Then by the description.** Otherwise the firmware is found when one
      device has the same board and model (compared without case and
      surrounding spaces; an empty model matches an empty model), and one of
      its firmware has the same profile and version, and the dumps tied to it
      have no composition that differs. An empty version never matches: an
      instance is reached only through its dump's tie, or by an equal
      composition. Otherwise the device, the firmware, or
      both are made then.
    - **Not identified.** A dump whose composition differs from every
      firmware of its board and profile, while its description names no
      version or model that tells it from them (C2), is tied to an instance of
      its own marked "Not identified" under its board. Its modules stand there,
      not in a heap, until a version or a model is named; that edits the
      instance (One place to correct). A dump whose composition is not known
      (an app's dump that sent none), or has none at a walk version the other
      dumps share, is compared by its description only.
    - A `conflict` (one model and version, two compositions) may be a damaged
      read: a corrupted module, a half-erased block. The console lists the
      modules that differ, so the administrator compares them before naming a
      version.
    - An instance is the firmware of the dump it came from: every module of
      that dump goes to the same one, and the modules of another dump never
      do, unless their compositions are equal.
    - The link is never a proposal: what decided it is the description, the
      person's word or the agent's quoted evidence, recorded with the link.
    - **A dump is tied once.** When a dump's description first finds or makes
      a firmware, the dump is tied to that firmware's id. Every later source
      of that dump takes the id, never a new match, so a correction made
      afterwards cannot split one dump's modules.
    - **One place to correct.** A tied dump's description is its firmware and
      that firmware's device: the console shows them as one, and editing one
      edits the other.
      - When the dump is the only one tied to that firmware, the edit changes
        the firmware or the device itself.
      - When other dumps are tied there too, the edit moves this dump and the
        sources of it, however recorded, to the firmware the new description finds or
        makes. The others stay.
      - For an `ec` firmware, a version or a chip set through any dump tied
        there changes the firmware itself, since the same EC module is the
        same EC firmware (C5); only a change of device moves the dump.
    - **A link rests on its sources.** A module is linked to a firmware while
      at least one of its sources has that firmware. A moved dump's module
      gains the link to the new firmware, and keeps the old one while a source
      of another dump still has it; the old link goes only when no source of
      that module has it. A source whose firmware was withdrawn (C6) has none,
      whatever its dump is tied to.
    - After the tie, nothing about the file matters.

C4. **A module is found where its bytes are.** A dump holds a module exactly
    when the dump's walk finds the module's identity (C1) in it: the SHA-256
    of a PE32/TE image's bytes, and for an EC image ghidra-ec E1's (the image
    up to its extent, with the bytes the EC rewrites cleared), computed by
    the same code as `ghidra_create`'s, so the walk and the create never
    disagree on a module. Nobody has to decide it, and no
    agent is asked.
    - **The walk.** For each dump the server holds, the walk that makes its
      composition finds the modules in it: every PE32/TE image of a BIOS
      dump, the EC image of an EC dump, and an EC image in a BIOS flash,
      which is not in the BIOS's composition (C5) but is in the dump.
      - What it found is kept with the composition as an index from a
        module's identity to the held dumps holding it, the EC images of a
        BIOS flash included. A create or a publish looks its module up in it,
        one key; nothing walks the store's dumps or modules then. Removing a
        dump takes it out of the index.
      - Only the server's own walk gives `walk` sources. A composition an app
        sends (§20.2) is the client's word, and gives none.
      - The walk of the dumps held at the server's start runs in the
        background after the server answers, one dump at a time. Until it
        ends, the catalogue answers what is done, and a module not yet found
        stands under "Unknown".
    - **The sources.** Every module the store holds (made here, or with a
      published revision) gets a `walk` source for each held dump the walk
      finds it in:
      - when the dump's walk is made: at its upload, or at the server's start
        for a held dump with no walk at the current version;
      - when the module is first made or published here, for the held dumps
        whose walk already found it.
      A module of no held dump gets no `walk` source; a dump removed gives
      none afterwards, and keeps those it gave.
    - **The link** is then C3's, on the same terms as a `create` source: the
      firmware the dump's description finds, by composition first; for an EC
      image in a BIOS flash, C5's. A dump with no description gives sources
      with no firmware, and links when it is described.
    - **The same module in another firmware.** A module in two dumps of
      different firmware stands under both, as a module made from both
      would.
    - What a walk finds is never a proposal and is not shown as one: `by`
      says the dump holds the module's bytes, and the dump's description is
      what decided the firmware (C3).

C5. **Kinds.** An EC module is linked only to an `ec` firmware, a PE32/TE
    module only to a `uefi` one.
    - An EC image found in a BIOS flash is not part of the BIOS. Its source
      takes the BIOS dump's device from the dump's description, never its
      version or profile, and the profile `ec`. What its reviewer names
      (C2) goes to that source only, never to the BIOS dump's description.
    - **An EC module with no version is its firmware.** An EC image is the
      whole of the controller's firmware, so the same EC module is the same
      EC firmware. An EC module with no version goes to the board's `ec`
      firmware that already holds that same module, whichever dump made it
      (a chip read or a BIOS copy, as NM-D562's EC in its two BIOS dumps), and,
      where none does, to a new instance: "EC dump" when the board has no other
      `ec` firmware, "Not identified" (C3) when it has one. This overrides C3's
      one instance per dump. A PE32/TE module keeps C3: one module the same in two
      BIOS dumps says nothing of the rest of them.
    - It is never linked to an `ec` firmware holding another EC module: two EC
      builds of one board are two firmware (as NM-D711's are).
    - For an EC build the version is the person's word (a date of the read,
      the BIOS version it came with, or a label of theirs), since an EC image's
      bytes name no version (C2); a model tells two EC builds apart only when
      they come from two models.

C6. **Removing.** A link goes when the administrator withdraws it, or an agent
    does on the person's word.
    - Withdrawing takes the firmware from every source of that module that gave
      it, and neither a later opening of the module from those dumps nor a
      later walk of them gives it again.
    - Where the firmware came from an agent's description of the dump, and no
      other module's link rests on that dump's tie, the description and the
      tie go too: the mistake does not come back with the next module. An
      administrator's description is corrected only in the console.
    - **An agent's description is withdrawn as a whole**, on the person's
      word: by the administrator in the console, or by the agent with the
      dump named (§20.1). The description and the tie go, and with them every
      link that rests only on that tie, however its source was recorded. One
      agent's wrong board, which C4 may have spread to every published module
      of the dump, is undone at once, not module by module. The sources stay,
      with no firmware, and the dump is undescribed again.
    - A firmware left with no link goes; a device left with no firmware goes.
    - A dump described for a module that is never published is only a
      described dump: it is no link, and nothing in the catalogue shows it.
    - A module whose published revisions are all gone leaves the catalogue at
      the next answer, and its firmware with it if it was the firmware's last
      one, though its links are kept for when it is published again. Such a
      firmware answers as unknown until then, and comes back with the same id.

C7. **The catalogue is an index, not a source.** It shows which models',
    boards' and versions' firmware is reviewed, and it decides nothing. A
    review reads the bytes the person gave, and every board rule (§16.1
    `board:`, ghidra-ec 2a) keeps its own way of knowing the board. A module's
    review rules follow its kind as `ghidra_create` set it, never its links.

C8. **Unknown.** A published module with no link (no source whose
    firmware is known: made before the catalogue, from a dump nobody
    described, or waiting for its board to be named) stands under "Unknown",
    a node of the tree after the boards, until its board is named. It is the
    list a person works through to tie modules to their boards: each row says
    whether the module has a source: made from a dump the server knows of, or
    found in one (C4).

C9. **Readers.** One answer of the server, the same for all three, and the
    app computes nothing:
    - the console's Catalogue page;
    - the app's Analysis Server tab (C12);
    - agents, through `code_catalog`, a reading tool on the read-only
      accounts' list.

C10. **Republish by firmware.** §8.5's `document` becomes a firmware: every
    module linked under it, each once. §8.5 never republishes an EC module, so
    an `ec` or `other` firmware is refused with that reason.

C11. **Formats.** The book (dumps' descriptions, sources, devices, firmware,
    links) is a new store record with a tag, a version and fixtures. An older
    app ignores it. The app asks the server's catalogue version, and shows
    nothing from a server whose version it does not know. The store's mirror
    carries the book.

C12. **The app's Analysis Server tab.**
    - **Opening.** From the Window menu, and always from a click on the
      server's cloud.
    - **Without a token** (the user, 2026-12-31) there is no tab: no command in
      the Window menu, no cloud, and a tab a session kept is passed over. An
      open tab closes when the token goes, asked first about an edited panel.
      Settings ▸ Code Analysis, where a token is entered, is always there.
    - **The connection.** It shows the connection's state (the server,
      whether it answers, since when) and a button to Settings ▸ Code
      Analysis. With no connection, only the error.
    - **The tree.** The navigator on the left is board (or board and model,
      as "Catalogue" says) → firmware (by version, or the instance's name) →
      module, and last "Unknown" → module (C8).
    - **A module's row.**
      - Readiness is the code navigator's circle after the name, with no
        word: empty (Ghidra's analysis only), half (a review begun), full
        (complete).
      - The card on the right shows the row chosen: its facts, the module's
        description and **Open with Code**. The row's menu has **Open with
        Code** and **Copy Name**.
      - **Open with Code** and a double click open the code in the dock over
        this tab, from where it can be put in a tab of its own
        (`FRAGMENT_PANELS_PLAN.md`, DK7, DK8).
    - **Shared code.** Rows, badges, the card's description and the dock are
      the code panel's own, not a copy. The tab only adds the tree, the card
      and the connection's state.
    - **A server of another catalogue version.** The tab shows the
      connection's state and a sentence saying the server is newer or older
      than the app, and no tree.
    - **The workspace.** With a token, the tab comes back with the session, and
      its code panels with it (`FRAGMENT_PANELS_PLAN.md`, DK11). A module put in a tab
      of its own is not kept, as before.

## Order of the work

Each step is committed and pushed when its cases pass. The server steps are
installed together, after one review, one run and one trial (TOOL_CONTRACTS
R5).

1. **Contract.** `code_catalog`, `code_catalog_link` and `ghidra_create`'s
   `catalog` in TOOL_CONTRACTS (§20, §20.1, §20.2), sent to Coder2, RM and
   ECM.
2. **Records** (`Packages/CodeAnalysis`, pure, tests in memory): the book
   with dumps' descriptions, sources, devices, firmware and links, its tag,
   version and fixtures. Schema 1 as committed never left the repository (no
   server wrote it), so it is redefined, and its fixtures are replaced.
3. **The walk** (`UEFICatalogWalk`, `CatalogComposition`), back from
   6393029d and 473e5bf9, now only for compositions (C3): the identities of a
   dump's modules, compared as a set. The app sends one with `dump_sha256`.
4. **The catalogue's answer** (pure): the book and the published modules'
   states to the tree, with "Unknown" holding every published module
   with no link, and no firmware without a published module.
5. **Server.**
   - The book is kept beside `documents.json`.
   - A source is recorded at `ghidra_create`: from the document's bytes on
     the server, or from `dump_sha256`, an optional field the app adds to
     `ghidra_create` (§20.2).
   - Links are made at publish, and when a source of a published module is
     recorded or its firmware becomes known (C3).
   - The right `catalog`.
   - `code_catalog` on the read-only list, and `code_catalog_link` on the
     review accounts'.
   - §8.5 by firmware (C10).
   - The rules reach the reviewers with the tool: ghidra-review G15 (RM) and
     ghidra-ec E1a (ECM), and the review kit on the server carries them.
6. **Console.**
   - The form that adds a dump, and the dump's page, take its description
     (C2): the board required, any other field empty and set later.
   - A firmware "Not identified", and two firmware of one board with the
     same model and version but different compositions, are shown to the
     administrator to resolve, with the modules whose identities differ
     between their compositions.
   - The Catalogue page: the tree; device and firmware forms; withdrawing a
     link; merging two devices.
   - Help anchors, the English page, and its translations through
     Translator.
7. **Install** (RM GO, ECM yes, writes compared).
   - The administrator describes the dumps on the server, by the notes the
     person wrote to the documents.
   - At the server's first start with C4, the dumps it holds are walked and
     each module of the store found in them gets its `walk` sources, and its
     links where the dump is described. Nothing of the modules, their reviews
     or their revisions is touched.
   - What stays under "Unknown" (modules of no held dump) goes to the person
     as one list, with C4's counts (modules found, sources, links), when the
     start-up walk ends.
   - The install report checks the EC images by name: NM-D562's EC in D14
     (889159a7…), NM-D711's in D15 (d9039697…), NM-E681's in D17
     (bfa69031…) and Getac's in D19 (a6a4a218…, the 8051 family, ghidra-ec
     3a), each under its board's `ec` firmware. One of them under "Unknown"
     is a fault of the walk, not a leftover.
8. **App.** `ghidra_create` sends `dump_sha256`, and the dump's
   composition the first time. The Analysis Server tab
   (C12):
   - the Window menu command, the cloud's click;
   - the connection's state and the Settings button;
   - the tree with the code panel's rows, (i), popover and opening;
   - help anchors, the page, and its translations.

## Closed

- NM-D711's two EC modules are two builds, so two firmware:
  - the chip read 4cd959a4…, whose dump is not on the server: at the install
    the administrator gives it a source with no dump on the Catalogue page,
    an EC instance of board NM-D711, on the person's word for that module (a
    module's name is no evidence: C2); the model stays empty until the person
    names it;
  - the BIOS copy d9039697…, an "EC dump" of the same device (C5).
