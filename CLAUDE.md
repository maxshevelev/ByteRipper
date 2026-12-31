SHORT PROJECT CONTEXT

Project: macOS GUI tool to visually compare and edit two binary files.

Stack:
- Xcode project written in Swift.
- macOS 14+.
- Built with Xcode 27 on macOS 27 and with Xcode 26.3 on older Macs: the
  project must build with both. Nothing newer than Xcode 26.3 ships — a
  language feature, an SDK API, a build setting, a raised project format —
  unless guarded (`#available`, `#if compiler(>=…)`) with a path 26.3 builds.
- Third-party libraries may be used. A remote package is pinned to an exact
  version in `project.yml`; vendored sources keep their origin and version
  written down beside them. What is in use:
  decoders and encoders for published formats
  (`Packages/FirmwareCompression`): the
  reference C sources, vendored unmodified as a C target.
  Patches to Ghidra: `Skills/ghidra-uefi/language-patch/descriptor-tables-1.patch`, a patch to Ghidra's x86 language, and `Skills/ghidra-uefi/language-patch/stack-params-1.patch`, a patch to Ghidra's decompiler and its `ParamEntry` for 32-bit x86 stack parameters, and `Skills/ghidra-uefi/language-patch/equates-1.patch`, a patch to the decompiler's constant-pointer rule so a constant with an equate stays a value, and `Skills/ghidra-uefi/language-patch/enum-values-2.patch`, a patch to the decompiler's enum printing so a value that is not a member of an enum of values prints as a number, not as the complement or an OR of other members, and `Skills/ghidra-uefi/language-patch/nds32-standby-1.patch`, a patch to Ghidra's NDS32 language so `standby` goes on to the next instruction instead of branching to itself, and `Skills/ghidra-uefi/language-patch/nds32-bmski33-1.patch`, a patch to Ghidra's NDS32 language so `bmski33` masks its bit in place instead of shifting it down to bit 0, and `Skills/ghidra-uefi/language-patch/nds32-push25-1.patch`, a patch to Ghidra's NDS32 language so `push25` holds no branch and a switch after it is recovered, and `Skills/ghidra-uefi/language-patch/volatile-bitfields-1.patch`, a patch to the decompiler's bitfield rules so a write of one bit field to volatile memory (a chip register) prints as an assignment to that field, and `Skills/ghidra-uefi/language-patch/volatile-reads-1.patch`, a patch to the decompiler so a register read once for one bit field prints as that field of the register, and `Skills/ghidra-uefi/language-patch/brace-else-1.patch`, a patch to the decompiler so `else` follows the closing brace on its line when braces open on the same line, and `Skills/ghidra-uefi/language-patch/split-store-1.patch`, a patch to the decompiler so a store that branches share is written in each branch when it picks a chip register, and `Skills/ghidra-uefi/language-patch/ram-bitfields-1.patch`, a patch to the decompiler's bitfield rules so one bit field of a RAM byte written in a branch prints as an assignment to that field, and `Skills/ghidra-uefi/language-patch/known-zero-1.patch`, a patch to the decompiler's masked comparison rule so a masked value a branch has shown to be zero prints as 0 where the compiler reuses it, and `Skills/ghidra-uefi/language-patch/multibit-fields-1.patch`, a patch to the decompiler's bitfield and shared-store rules so a field of several bits written with a constant, in a branch or by a store the branches share, prints as an assignment to that field, and `Skills/ghidra-uefi/language-patch/tail-split-2.patch`, a patch to the decompiler so a short tail that ends in a return is copied into each branch that jumps to it, and `Skills/ghidra-uefi/language-patch/compare-switch-1.patch`, a patch to the decompiler so a tree of compares of one value prints as a switch, and `Skills/ghidra-uefi/language-patch/flat-bitfields-1.patch`, a patch to the decompiler's bitfield and shared-store rules so a byte or halfword write to a wider structure of bit fields prints as assignments to its fields, and `Skills/ghidra-uefi/language-patch/joined-reads-1.patch`, a patch to the decompiler's bitfield rules so a test of one bit field after branches that pick different bytes is made in each branch, on that branch's own field, and `Skills/ghidra-uefi/language-patch/keil-cases-1.patch`, a patch to the decompiler's jump-table override so the cases of a Keil C51 switch print the values of its table, kept in the repo and applied by `Scripts/make-patched-ghidra.sh`.
  The PostHog SDK (`github.com/PostHog/posthog-ios`, with only its
  `CrashReporting` trait), for the anonymous usage statistics. Only
  `Packages/Analytics` depends on it, and `Design/ANALYTICS.md` is the
  contract of what may be sent.
  Sparkle (`github.com/sparkle-project/Sparkle`), the app's updater: the app
  target links it, and `Skills/release` signs each release for it.
  On Linux only, for the analysis server: SwiftNIO
  (`github.com/apple/swift-nio`), the HTTP transport, and Swift Crypto
  (`github.com/apple/swift-crypto`), the hashes. The manifests name them under
  `#if os(Linux)`, so the app's build never fetches them.
- Swift Concurrency.
- UI on MainActor.
- Long-running operations in background.

Architecture:
- Storage layer.
- Domain/model layer.
- ViewModel/presentation state layer.
- View layer.

Packages:
- Every unit of code outside the app target is a local SPM package. Remote
  packages are the ones named above, and each package is listed in
  `packages:` in
  `project.yml` — including one only a tool-module links, so Xcode can see it.
- `Packages/<Name>` — a shared library: one target `<Name>`, one product
  `<Name>`, tests in `Tests/<Name>Tests`. Vendored C sits in extra targets
  behind it that are not products.
- `Modules/<Name>` — a tool-module: two targets, `<Name>` (pure, no AppKit) and
  `<Name>UI` (the view controller and the `ToolModule` conformance), and a
  product for each. The tests cover the pure target; the host is tried in the
  app suite. Also wire it into `ByteRipperApp/Tools/ToolRegistry.swift`.
- A target declares every product it imports. Linking something because the
  host app happens to link it too compiles until the app stops.
- A tool-module's pure target depends on `ToolModuleCore` (no AppKit), its UI
  target on `ToolModuleKit`, both on shared packages. Never on
  `ByteRipperApp`, never on `ByteRipperCore`, never on another tool-module.
- Code the app and the analysis server share holds no platform: what differs
  between systems is asked of `Platform` (`Packages/PlatformKit`), where each
  platform answers in a target of its own.
- Translations and the help's pages are the app's, never the server's: shared
  code says a sentence with `LocalizedText` and names a page with `HelpIDs`, and
  links neither `Localization` nor `HelpBook`.
- Code two tool-modules both need moves to a shared package under `Packages/`.
- Every package: `swift-tools-version: 5.9`, `platforms: [.macOS(.v14)]`, and a
  header comment saying what it is and why it is a package of its own.
  `Packages/Analytics` is 6.1: it takes the PostHog SDK with chosen traits.
- After adding a package or a source file: `xcodegen generate`. The test script
  finds a new package by itself and regenerates the project on every run.

Localization (`Design/LOCALIZATION.md`):
- English, Russian, German and Ukrainian. **Every user-visible string goes through
  `L("The English text")`** — the key is the English, so an untranslated string
  falls back to correct English. Placeholders are positional (`%1$@`), never a
  live interpolation inside the key.
- The audience is a **service-centre technician**. Use the trade's word where
  the language has a settled one (`прошивка`, `дамп`, `Prüfsumme`), and keep
  the English term where it has none — `$FPT`, `$CPD`, `MFS`, `BPDT`,
  `Boot Guard`, `FIT`, `SVN` are the same in every language. Explain a term,
  never invent a national name for it. Prefer the bench's word to the
  dictionary's: «адрес» not «смещение», «разрез» not «рез», «сегмент» not
  «кусок».
- `Packages/MEFirmware`'s diagnostics stay in upstream's English: the sync
  skill compares them with MEAnalyzer.
- **A control's words come from `ControlHelp`** — one phrase, or `name:` plus
  `tooltip:` when what it *is* and what it *does* are different sentences.
  Never a tooltip in one place and an accessibility label in another.
- **Anchors are not optional.** Any user-visible functionality — a menu
  command, a settings control, a panel, a form — declares `// help: <anchor>`
  at the site that implements it, and the page that explains it declares
  `@covers <anchor>`. After touching user-visible behaviour, an English help
  page, or any translation, run:
  `python3 Skills/help-coverage/scripts/help_coverage.py`
  A change does not by itself call for a help edit — see `Design/HELP.md`,
  "When to touch the book".
  It reports functionality with no help, help for functionality that is gone,
  translations that have fallen behind their English (`@source-sha`), and
  strings a language has not got. Re-translate, then `--bless` the file — never
  bless a page you did not actually bring in line.
- **A name the help puts in bold is a promise.** After renaming anything
  user-visible, or editing a page that quotes the interface, also run:
  `python3 Skills/help-names/scripts/help_names.py`
  It looks up every `**Menu ▸ Item**` the book names in that language's
  strings. A miss is the page drifting from the app, the app needing the
  page's better name, or a control reaching the screen without `L()` — which
  the coverage check cannot see, since it only knows the strings that went
  through `L()`.

Help:
- `Packages/HelpBook` is the content (pure, no AppKit), `Packages/HelpUI` draws
  it. `Design/HELP.md` is the full description.
- **Structure is code, words are resources.** A page is a `HelpTopicID` listed
  in `HelpContents`; what a reader reads is a file under
  `Packages/HelpBook/Sources/HelpBook/Resources/Help/<language>/`. Never a
  user-visible help string in Swift — the app is meant to be translatable, and
  a language is a directory beside `en` with nothing else to edit.
- Adding a page means adding its id, listing it, and writing its file; the
  tests then require it in every shipped language, and require every link in
  the book to resolve.
- A `?` is `HelpButton.standard(for:)` in a form or a dialog and
  `HelpButton.inline(for:)` in a panel's chrome. A tool-module names its page
  on the seam (`ToolModule.helpTopic`); a firmware panel names the term for the
  row in focus (`ToolDetailScroll.setTerm`).
- Write for a repair bench, in plain language, and say what is uncertain. A
  field nobody has documented is called unknown in the panel and in the help.
- **A page describes what the reader can do, not how the code does it**: no
  step-by-step algorithm, no inventory of edge cases. Every sentence must be
  something the reader needs to use the feature; exact rules go in code
  comments and tests (`Design/HELP.md`, "Adding to the book").
- **Strictly technical tone, in every language**: no colloquialisms, no
  Americanisms. A Russian or German page is not a calque of the English — it is
  its own text, in good Russian or German, with the same meaning and facts
  (`Design/LOCALIZATION.md`, "The tone, and why a translation is not a copy").

Skills:
- Skills live in the repo, committed under `Skills/<name>/` — that is the durable
  home; a `git clone` carries them. Layout: `SKILL.md` (frontmatter `name` /
  `description` on line 1) plus optional `scripts/` (deterministic stdlib-only
  generator) and `reference/` (contract docs the skill ports against).
- `.claude/` is never committed (gitignored). Skills are not stored there.
- The Claude Code CLI turns a skill into a slash command only from local
  `.claude/skills/<name>`; a committed top-level `Skills/` is not auto-discovered.
  Run a committed skill from any session by pointing the model at
  `Skills/<name>/SKILL.md`, or by invoking its script directly.
- For a real `/name` on a machine, add the local gitignored hook once (one line;
  never commit it):
  `mkdir -p .claude/skills && ln -s ../../Skills/<name> .claude/skills/<name>`
- Deterministic and reviewable by default: a skill's script is stdlib-only and a
  run is a diff to review, never a blind rewrite.

Running the tests:
- `Scripts/run-tests.sh` — every Swift package, then the app suite in groups,
  one group at a time. `-o <regex>` runs only the classes whose names match;
  `--group <n>` runs only group n, numbered as a full run prints it;
  `--no-packages` skips the packages. A test host that hangs in its exit
  (macOS 15) stops its group with a ⚠️ line instead of hanging the run.
- Never run two `xcodebuild test` invocations at once: they share one UI
  session, and the tests that wait on a window, an animation or a panel then
  fail for reasons that are not bugs.
- A test run shows none of its windows: every window a test creates is
  transparent (`alphaValue` 0, no order-in animation) while staying ordered in
  and `isVisible`. The app suite does it with the test bundle's principal class
  (`ByteRipperTests/HostedWindowHider.swift`); a package's test bundle has no
  Info.plist to name one, so its tests link `Packages/TestWindowHiding`, whose
  constructor installs the same swizzle. A test that needs a window to be
  drawn does not belong here.

The review tools (`ghidra_`), their owner, host and store:
- They are changed only by `Design/TOOL_CONTRACTS.md` (§0.1): the rule first,
  then a case that fails, then the code. Never a fix that only makes one
  issue's example pass.
- A new test of them runs in memory (`Scripts/owner-cases.sh`); one that needs
  a Ghidra project or a server says in its header why.

Workspace and project format (`Design/WORKSPACE_PLAN.md`, "Versions"):
- A build opens the session and projects every earlier build wrote, from
  version 4 on. A newer version is refused, never guessed at.
- An added optional field needs nothing. Anything else an earlier file cannot
  be read through — a required field, a rename, a changed meaning — raises
  `Workspace.currentVersion`, adds a step to `WorkspaceMigration.steps`, and
  adds the new version's fixtures. Fixtures already there are never rewritten.
- A `Kept/` log record whose body changes gets a new tag; the old tag stays
  readable.

Important rules:
- Domain code must be pure Swift, modular, and unit-testable.
- A component the app repeats — a popover, a button row, a glyph in a row, a
  progress indicator — follows `Design/DESIGN_GUIDE.md`, and uses the shared
  code it names (an information popover is built with `ToolPanelPopover`).
  A new deviation is fixed or listed in the guide's "Where the code stands".
- Every split view is `ALSplitView`. Never `NSSplitView`: it sizes its panes
  from their content, which fights the enclosing layout, and its divider
  position has to be set after the view has a size. `ALSplitView` places panes
  by explicit frame math and takes a policy per pane (`.fill`,
  `.proportional`, `.fixed`) that is right from the first layout pass.
- The app has two file slots: File A and File B.
- File B is optional.
- If only one file is open, the app is in single-file mode.
- Hex view shows 16 bytes per row plus ASCII representation.
- Comparison is by absolute zero-based offsets only.
- Do not implement block matching or diff alignment.
- Very large files must be supported via chunked storage, not full RAM loading.
- Internal byte ranges are half-open: [start, end).
- UI dialogs may use inclusive end, but must convert to half-open internally.
- Difference state uses background color.
- Modified unsaved state uses red foreground.
- If a byte is both different and modified, show both states.

