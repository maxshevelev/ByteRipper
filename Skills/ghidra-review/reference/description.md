# The module description

A review leaves three things behind: the program (names, types, signatures,
comments), the artifact the app draws from it, and the **module
description**: one Markdown document that says what the module is for, how
it works and how it is built. The C answers *what does this function do*;
the description answers *what is this module, and where in it do I look*.
It is an article for one reader: a service-centre technician who does not
program and does not know how the code is implemented. It gives them an idea of
what the module is for, the logic of its work, how it works with other modules
and how it is built inside, without deep technical detail.

It is not the review's record. How far the review has got is in the app and in
the store (`code_query`), per function; what the next agent needs goes in those
rows and in the report to the person. Nothing of the review's process belongs
here: no coverage, no revision history, no list of what is left to do.

The description is a result of the review, not a summary written at the end.
It is started on the first pass, corrected as the review learns, and true to
the code at every publish.

## Where it lives

- In the module's Ghidra project, in the program's `ByteRipper` options, so
  it is saved and kept with the review (`Owner.java`, `Harvest.java`).
- Written with `ghidra_describe` under the write lease, and read back with
  `ghidra_description` (`text`, `sections`, `bytes`).
- Published with the review: the publish snapshots it, stores it in the CAS
  as an object of its own (`text/markdown`, UTF-8) and names it in the
  reading — `reading.description` in the manifest and `description` in the
  module's review history (`reference/cas.md`). A change to the description
  alone makes the next revision; an unchanged one is the same revision.
- Shown by the app in the code panel, under **Description** beside ASM and C.

The owner normalises the text: LF line ends, no trailing blanks, one final
newline. Up to 256 KiB.

## Writing it

The rules a review learned about `ghidra_describe` and the origin (D1–D7) are in `SKILL.md`, "Rule 7 in practice".

`ghidra_describe` takes the whole document, or one section: with `section`,
`text` replaces the body of that `## ` heading (without the heading) — the
section is added at the end if it is missing. Empty `text` is refused; `delete: true`
removes a section, or the whole description. `before` or `after` names the section
this one goes beside: a new section is placed there, and either alone moves an
existing one. `ghidra_description` reads one `section`, or with `outline: true` only
the headings and the size, so a section is changed without carrying the rest.
With `section`, `old_text` and `new_text` change one string inside it, and are
refused unless `old_text` occurs there exactly once.
Write the outline once, then work section by section; read it with
`ghidra_description` before changing a section someone else may have
touched.

- **Start early.** After the first look at the entry point and the strings:
  the title, the summary, `What it is` and a first `What it does`. Say what is a
  first guess in words.
- **Keep it true.** When a function's role is understood, a guess is confirmed
  or refuted, the section that says it is updated before the next publish. A
  description that says something the review has since disproved is a defect of
  the review.
- **Finish it.** Before `ghidra_done`: every section that has something to say
  says it, in the plain words below.

## The structure

The headings are fixed, in this order, in English, written exactly so. A section
with nothing to say yet is left out rather than left empty. `###` subsections
are free.

**The module's own bytes, not the firmware around it.** A description is keyed
by the module's SHA-256, so it shows in every firmware that holds the same
bytes, on other boards too. It states as facts only what follows from those
bytes: what its functions do, defects in its code, values folded in at build
time (PCDs), and branches that cannot run because of those values. What
depends on the surrounding image — a file present or absent, which modules hold
a GUID or install a PPI, who calls it, NVRAM contents, the APRIORI order,
another module's size, a guess at the boot order — is written as a condition,
not as a finding: "if no firmware volume holds file X (GUID …), the update is
dropped silently", not "on this board the update fails". "Cannot happen" is
written only when the reason is in the module's own code. The one place that
names the firmware the review was made in is the reference line in
`What it is`.

```markdown
# <ModuleName>

<Summary: what the module is and what it is for, in a few plain sentences.>

## What it is
## What it does
## Execution flow
## Interactions
## Inside the module
## Failures
## Known problems
## Terms
```

### `# <ModuleName>` and the summary

The module's name as the firmware file names it. The paragraph under it is what
someone reads who reads nothing else: three to five sentences.

### `## What it is`

As short as it can be: two to four short bullets, each one a detail that
matters for this module.

- **Origin**, in one line: whose code it is (EDK2, AMI, Insyde, AMD, Intel,
  the OEM), the source path when there is one, how closely the build matches
  it, and how sure that is — the same as the origin category below.
- **What is unusual about the module itself**, only if something is: a
  dependency the source does not declare (the dependency expression is in the
  firmware file, not in the hashed image, so it is "this build's file"), an
  unusual dispatch, build-time settings that change the behaviour. What the
  module does, however unusual, goes to `What it does`: a latch that keeps a
  laptop off is behaviour.
- **Exactly one reference line**: `Reviewed in: <machine>, board <board>`. It
  says in which firmware the review was made, not where the module is: the
  same bytes in another firmware show the same description.

No general explanation of what a PEIM, a DXE driver or the PEI stage is, no
flash addresses or volume ranges, no dump file name, no repeat of the summary.
A narrow term that needs more than its expansion goes to `Terms`.

### The origin category

Beside the description the review sets the module's **origin**: whose code it
is, as a category the app shows as a badge beside the module's name. It is set
with `ghidra_describe`'s `origin` — `{category, confidence, vendor}` — alone or
with a text, published with the review, and read back by `ghidra_description`,
`code_modules` and `code_query`.

| category | when |
|---|---|
| `edk2` | the code matches EDK2 |
| `edk2_modified` | an EDK2 base with the vendor's changes, its FILE_GUID kept or not |
| `amd` | AMD AGESA |
| `intel` | Intel FSP or reference code |
| `vendor` | the firmware vendor's or the board maker's own code (Insyde, AMI, Lenovo…); `vendor` names it |
| `unknown` | the evidence does not decide; no confidence |

`confidence` is `established` when the code was compared with the source
function by function, or the origin is named in the module's own bytes (an
AGESA debug text, a vendor's copyright string); `inferred` when it is
concluded from patterns. `vendor` is taken for `vendor` and `edk2_modified`
only.

The evidence, in this order:

1. **FILE_GUID** against the FILE_GUIDs of EDK2's INF files (`stable202608`).
   It says where to look, never what the code is: TcgPei, PeiVariable and
   ReportStatusCodeRouterPei keep EDK2's GUIDs with the vendor's code inside,
   and a GUID shared by many builds — the VTF GUID `1BA0062E…` of SecCore —
   says nothing at all. A GUID match alone is never `established`.
2. **Function by function against the source**: the entry point, the
   interfaces installed and consumed, the main routines. Matching code is
   `edk2`; an EDK2 skeleton with routines EDK2 does not have, or with its
   routines changed, is `edk2_modified`.
3. **Strings, interfaces and linked libraries in the module's own bytes**:
   AGESA's debug texts, a vendor's name, a vendor's protocol GUIDs, the
   library code it links in.

The bytes-only rule above holds here too: what other modules of the image
are is not evidence for this one. "The other modules are Insyde" does not make
this module Insyde — HddSpinDownDxe's guess of AMI from its neighbours was
wrong. The category agrees with the origin line in `What it is`: the same
code base, said as surely; a review that changes one changes the other.

### `## What it does`

What the module does for the machine, what it gives the rest of the firmware and
what goes wrong without it. Behaviour a technician would not expect is told here
too: a fault remembered in flash, a sequence that waits without a time limit.

### `## Execution flow`

The main chains of execution and the reactions to events, in plain language.

- The chains, as short ordered walks: start-up, screens, the decision, boot
  attempts, the fallback order, scans, updates. A branch that changes the outcome
  — waking from sleep, a missing device — is told as such.
- A short list of the events the module registers for, when each fires and what
  the module does on it: ready-to-boot, the exit-boot-services hand-over, virtual
  address change, protocol notifications, timers, key events.
- Each chain and each event links the main function or functions responsible for
  it, as `[Name](0xADDRESS)` or `` `Name` ``: usually one or two, not an inventory,
  with helpers left out. A sentence must still be understood without following
  the link.

### `## Interactions`

The other modules and the parts of the machine it works with: what it needs from
them, what it gives them, and the settings it reads or keeps, each said by what
it is for. Not a table: the tables are the module's records — a UEFI module's
interfaces (`ghidra-uefi`, `reference/interfaces.md`), an EC's six
(`ghidra-ec`, rule 8) — and this section is the prose about them — why the module installs what
it installs, what a condition means on the bench, what happens when a lookup
fails, how the dependency expression orders it among its neighbours.

### `## Inside the module`

How it is built: its main parts and what each is responsible for, the information
it keeps. A part is named by what it does. Not an inventory of functions, and the
code the module merely links in is one sentence together.

### `## Failures`

What shows at the bench: a POST or halt code, a message, a beep, a hang, a reset,
a device that goes missing. For each: when it happens, what it means, and where
to look next, as far as the code shows. The number or the exact message belongs
here: it is what the technician reads off the bench.

Every diagnostic finding of the review belongs here, not only in the report to the
person; a fact that is only in a report is lost to the next reader. For each fault, as
far as the code shows it:

- the code or picture on the bench as a POST card shows it, the last code before a
  silent stop, and how long it lasts;
- the pin, register, variable or command to check, with its good and its bad level, and
  when to measure: a level the module changes again after the fault misleads later;
- how to tell this cause from another that looks the same, and which to check first;
- what the module does not check, so that silence is not read as "good";
- what is fact and what is inference. Wiring the code does not show is said to be
  unknown.

A fault the technician can recognise at once (a code, a long pause, a restart) is also
named in the summary, in one sentence.

### `## Known problems`

Defects and oddities the review found, in plain language, each with its practical
effect: what could go wrong on a real machine, and when. Each is also in a note
at its place in the code and in the report to the person. Each is a fact of the code,
written as a condition ("when PCD X is 0, Y is skipped"); the review does not hunt for
weaknesses the code does not show. The section stays even when it is short.

### `## Terms`

Only the narrow terms specific to this module's review that the article actually
uses, each explained in full: what the thing is, where it sits and why it matters
to this module. Common terms a technician already knows (BIOS, USB, CMOS, UEFI,
Variable) stay out: they clutter the content. A module with no such terms has no
`Terms` section.

## The Markdown

CommonMark with GitHub's tables, as Foundation reads it:

- headings `#`, `##`, `###`; paragraphs; `-` and `1.` lists, nested by
  indentation; tables; fenced code blocks; `>` quotes;
- `` `code` ``, `**bold**`, `*italic*`, `~~struck~~`, `[text](target)`.

No HTML, no images, no footnotes.

### Links into the code

- `[ProcessFv](0x9DFD3F8)` — a function, by its entry address as Ghidra
  holds it. The app opens it in the code; Back returns to the description.
- `` `ProcessFv` `` — a function's name written as code is a link too, while
  the module has a function of that name; so is `` `0x9DFD3F8` `` while the
  code holds that address.
- `[text](https://…)` opens in the browser. Any other target is shown as
  text.

A link is optional, except in `Execution flow`, where the main functions are
linked: it helps the reader who wants the code, and a sentence must be understood
without following it.

## Tone

- More text than symbols. Plain prose in simple, clear language, not a play of
  abbreviations, technical names and addresses.
- An abbreviation is expanded in parentheses at its first mention when it is
  narrow: tied to this module, its technology or one vendor, such as PMC, ETWD,
  UCSI or a vendor's own block names. The firmware phases count as narrow too:
  "DXE (Driver Execution Environment)", PEI, SMM. What a repair technician knows
  stays bare: ADC, PWM, SMBus, GPIO, SPI, PCIe, USB and the like. Expanding those
  makes the text long and tells the reader nothing. The same holds in Russian
  (АЦП, ШИМ).
  `Terms` does not repeat the expansions: it explains only the narrow terms of
  this module.
- A routine is referred to by what it does, not by its address, and a technical
  name only where the reader needs it. `Execution flow` also carries links to the
  main functions; that is not a function inventory.
- No band tables, no function inventories with addresses, no decompiler artefacts
  (`FUN_`, `local_`, `HASH:`), no revision history, no review status.
- Facts from the code. A conclusion drawn from a pattern says so, and a guess is
  never written as a fact; what is not understood is said where it matters to the
  reader.
- English, like the names and comments in the code.
- Typically one to five screens: a small module needs a paragraph per section, a
  large one subsections.

## Its translation

Every description also exists in Russian. The translation is a record beside the
review: it needs no lease and makes no revision. The contract is
`TOOL_CONTRACTS.md` §21. English stays the original, and what agents read.

- **When.** After the module's review is closed, not at each publish. A review
  writes no Russian and does not wait for it. An edit of the English marks its
  sections outdated; whoever is given the translation carries those over.
- **Who.** One agent writes; ByteRipper Translator reads every text whole beside
  the English and confirms it. A writer cannot confirm, and a reader who corrects
  one letter becomes a writer: send remarks with `return` instead.
- **How it reads.** An article of its own in good technical Russian, never a
  calque, with the same facts, warnings and degree of certainty: "is inferred"
  does not become a fact, "near the start" does not become "at the start".
  `Design/LOCALIZATION.md` has the tone, `Design/GLOSSARY_RU.md` the words; a
  word missing there is added there first.
- **What stays.** Function links, addresses, GUIDs, codes, units, register and
  signal names, the rows and columns of tables. The `## ` headings are written in
  English; the app shows the Russian ones. The words of `###` headings are free.
- **An unclear English sentence** is settled first, in the review, then
  translated. So is a `## ` heading outside the eight (`english_sections`).

The work, with `language: "ru"`:

1. `description_translations` lists what is missing, stale, in draft or returned.
2. `description_translation` reads the English and the text there is, by
   `section` when the whole is too long for one answer; `changes: true` shows
   what the English changed in an outdated section.
3. `description_translate` writes a section or the whole. `source` is the digest
   of the English read, `base` that of the text read. On `source_changed` or
   `draft_changed` read again; never send the same text with a new digest unread.
   Go through the warnings, above all decimal numbers: volts, times and pin
   numbers are what a repair needs.
4. The reader sends it back with `return` and a `note`, or gives `confirm` with
   the two digests they have read. A confirmed text found wrong is taken from the
   readers with `withdraw`; they get the English until a new one is confirmed.
