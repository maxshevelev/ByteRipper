# The repository's catalogue: devices, firmware, modules (agreed 2026-12-22)

After RM, ECM and Coder2 on drafts 1 and 2, and the person's words: what
matters is the modules' code tied to a firmware version, not the file it came
from.

## Why

The store names a module by its SHA-256 and nothing more. A module's project
records the one document it was first made from, matched by the file's name;
28 of 247 modules on bserver record none. No device is a record. Nobody can
see which devices' and boards' firmware the server has reviewed.

## Terms

- **Device** — a model as its maker sells it. Fields: `vendor`, `model`,
  `board` (optional, `NM-D562`), a free `note`. One board in two models is two
  devices.
- **Firmware** — one version of one chip's firmware: the catalogue's node.
  Fields: `devices` (one build can be two models'), `profile` (`uefi`, `ec`,
  `other`), `chip` (an EC's controller `IT8227E`; a BIOS's flash part),
  `version`. It is a record with an id of its own; it is shown by its
  version, never by a file. Two firmware are one only when the administrator
  gives a dump to a firmware already there: equal version strings of two
  vendors, or of a device's BIOS and EC, never merge by themselves.
- **Dump** — bytes the server was given, named by their SHA-256: a source of a
  firmware, not a node. Dumps of one version differing in the ME's state or
  NVRAM are one firmware. The file's name is kept as a note.
- **Composition** of a firmware — the modules its profile reads, each with its
  place and its module name, the SHA-256 `ghidra_create` gives (C1). A `uefi`
  firmware's are every PE32/TE image of its UEFI tree, whatever the FFS type
  (SEC, PEI and DXE cores, PEIMs, DXE and SMM/MM drivers, applications); an
  `ec` firmware's is its EC image; an `other` firmware's are none yet.
- **Catalogue** — devices, their firmware by version, and under each
  firmware the modules of its composition that are published, each with its
  readiness — the code navigator's three: Ghidra's analysis only, a review
  begun, a review complete (`ToolRowMarks.CodeReadiness`) — and revision. An
  image of a composition no module is published of is not in the catalogue.
  A firmware with no published module is listed, empty, so what is held reads
  against what is reviewed.

## Rules

C1. **A composition entry's name is the module's identity**: for PE32/TE the
    hash `ghidra_create` takes, compressed sections opened; for EC its E1
    identity ([0, extent), rewritten bytes cleared). The walk calls the code
    `ghidra_create` does; one test per kind (PE32, TE, PE32 in a compressed
    section, an EC chip read, an EC firmware cut from a BIOS image giving
    today's 889159a7…).

C2. **What is read.** `uefi`: every PE32/TE image of the tree — compressed
    sections, LENV blocks, BIOS Guard updates, option ROMs opened as
    `code_modules` opens them. `ec`: the EC image. `other`: nothing, and the
    console says why. One module twice in one image is two places, one module.

C2a. **An EC firmware in a BIOS flash is not part of the BIOS.** It is not in
    the `uefi` firmware's composition. Cut from there it is a firmware of its
    own, profile `ec`, of the same devices; its note names the dump it was
    cut from. The server proposes the cut where the BIOS tree shows an EC
    region; the administrator confirms it. A chip read of an EC is a dump of
    the EC firmware of its version; another build is another version.

C3. **A firmware is one version.** A dump enters by its bytes reaching the
    server (a console upload, or an app's document sent to make a module).
    The server proposes its device, profile, chip and version where the bytes
    prove them; the administrator confirms or corrects, and the person's word
    wins. An EC version is never taken from the bytes until a real mark is
    known ("ITE8380-EC-V0.00" is ITE's kit). A dump whose version is not yet
    set stands under its device as "version not set", one per dump, the
    file's name naming the dump, until it is. A dump with no device yet
    stands under "Device not set".

C4. **Dumps of one version are one firmware.** A dump given the version of a
    firmware already there joins it: its composition is computed and must
    name the same modules. A firmware's composition is the union of its
    dumps', each module marked with the dumps that hold it. Where they differ
    — a module some dumps lack, or another module in a place — the catalogue
    shows it; it never picks. An EC's data area past E1's extent is not in
    the module, so two reads differing only there do not differ here.

C5. **Composition is computed, never recorded.** Once per dump, stored under
    the dump's SHA-256 and the walk's version; a newer walk computes it again.
    The `source` a project records stays its history only.

C6. **Membership.** A module is in every firmware whose composition names it,
    and in those firmware's devices. A module in none is listed under "Source
    unknown". A dump deleted before the catalogue (d16, d20, 2026-12-15) left
    no record: its modules stand there until it is uploaded again; nothing is
    lost. A deleted document's dump keeps its record and composition.

C7. **The catalogue is an index, not a source.** It shows which devices',
    boards' and versions' firmware is reviewed; it decides nothing. A review
    reads the file the person gave, and every board rule (§16.1 `board:`,
    ghidra-ec 2a) keeps its own way of knowing the board. The profile is how
    the catalogue reads a dump; a module's review rules follow its kind as
    `ghidra_create` sets it.

C8. **Fields** are written in the console by an account with the right
    `catalog`, listed with the other rights; without it the catalogue is read
    only.

C9. **Readers.** The console's Catalogue page (the Documents page's counts
    come from the composition), the app's Analysis Server tab (C12), and
    agents through `code_catalog`, a reading tool on the read-only accounts'
    list. One answer of the server, the same for all three; the app computes
    nothing.

C10. **Republish by firmware.** §8.5's `document` becomes a firmware: every
    module of its composition, each once. §8.5 never republishes an EC
    module: an `ec` or `other` firmware is refused with that reason.

C11. **Formats.** Device book, firmware and dump records and compositions are
    new store records with tags, versions and fixtures. An older app ignores
    them; the app asks the server's catalogue version and shows nothing from
    a server it does not know. The store's mirror carries the catalogue.

C12. **The app's Analysis Server tab.** It opens from the Window menu and,
    always, from a click on the server's cloud. It shows the connection's
    state (the server, whether it answers, since when) and a button to
    Settings ▸ Code Analysis; with no connection, only the error. The
    navigator on the left is the tree device → firmware (by version) →
    module. A module's readiness is the code navigator's circle after its
    name, no word: empty (Ghidra's analysis only), half (a review begun),
    full (complete). A module's row wears the (i) of the UEFI Structure panel's
    rows: the same popover, name, summary, **Open with Code**; a double click
    opens the code in a tab of its own. Rows, badges, the (i), the popover and
    the opening are the code panel's and ToolModuleKit's own
    (`ToolPanelModuleInfoButton`, `CodeReadiness`), not a copy: the tab adds
    the tree and the connection's state. A server whose catalogue version
    the app does not know: the connection's state and a sentence saying the
    server is newer or older than the app, no tree. The tab is not kept in
    the workspace; a code tab it opens is the code tab there is today, so the
    workspace's format does not change.

## Order of the work

Each step is committed and pushed when its cases pass; the server steps are
installed together, after one review, one run and one trial (TOOL_CONTRACTS
R5).

1. **Contract.** `code_catalog` in TOOL_CONTRACTS (§20): what it takes, what
   it answers, each refusal, what it leaves alone, its cases (R3). Sent to
   Coder2, RM and ECM.
2. **Records** (`Packages/CodeAnalysis`, pure, tests in memory): the device
   book, firmware and dump records, the composition record; their tags,
   versions and fixtures (C11).
3. **Composition walk** (pure, in memory): a dump's bytes to its composition,
   by the code `ghidra_create` names a module with; the cases of C1 and C2,
   and of C4's union.
4. **The catalogue's answer** (pure): records, compositions and the store's
   published modules to the tree C9 reads, readiness and revision per module,
   "Version not set", "Device not set", "Source unknown"; the cases of C4 and
   C6.
5. **Server.** The book kept beside `documents.json`; a dump recorded when
   its bytes arrive (upload, an app's document), its composition computed in
   the background; the proposals of C3 and C2a; the right `catalog`;
   `code_catalog` on the read-only list; §8.5's republish by firmware (C10),
   with §8.5 brought in line.
6. **Console.** The Catalogue page: the tree, device and firmware forms,
   giving a dump to a firmware, confirming proposals and EC cuts; the
   Documents page's counts from the composition. Help anchors, the English
   page, its translations through Translator.
7. **Install** (RM GO, ECM yes, writes compared): the open dumps' compositions
   computed, versions and EC cuts proposed; the administrator enters devices
   and versions.
8. **App.** The Analysis Server tab (C12): the Window menu command, the
   cloud's click, the connection's state and the Settings button, the tree
   with the code panel's rows, (i), popover and opening; help anchors, page,
   translations.

## Closed

- NM-D711's two EC modules are two builds (chip read 4cd959a4…, BIOS copy
  d9039697…): two versions. The chip read was d16, deleted before the
  catalogue: its module stands under "Source unknown" until the read is
  uploaded again, which the person decides. Its module was made from a cut
  image; a case of C1 shows the whole read gives the same 4cd959a4….
