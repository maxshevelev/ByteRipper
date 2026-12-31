# Fragment panels — a part of a file, opened over the window that holds it

> A zone, a decompressed body, anything a tool-module hands over: today it opens
> in a tab of its own and the file it came out of disappears behind it. It
> should open *over* that file instead — a panel that rises from the bottom,
> leaves the parent showing above it, and folds down into a pill in a dock along
> the window's bottom edge. A tab stays what `TABS_PLAN.md` says it is: a
> comparison. A part of a file is not a comparison.

## Why

The link back already exists and is the whole point of the feature.
`DocumentOrigin` (`ByteRipperApp/Documents/DocumentOrigin.swift`) holds the
parent pane weakly, the range the bytes came out of, and what putting them back
would do; `performUpdateInParent` writes them back as one undo step in the
parent. The pane's header even carries a link button that names the parent and
jumps to it — and that button exists *because the parent is not on screen*. A
tab is the reason it had to be built.

Three things follow from opening the part over its parent instead:

- **Update in Parent becomes something you can watch.** Edit the decompressed
  section, put it back, fold the panel down, and the change is right there in
  the dump behind it. Today that is three tab switches.
- **The dock says what you have pulled out of this image.** Four pills along the
  bottom of the window are four parts of *this* dump. A tab bar mixes them with
  other people's comparisons and sorts them by nothing.
- **The web edition gets the feature at all.** `ByteRipperWeb`'s D11 is one
  workspace per browser tab, with no in-app tabs; its G4 — a part opened as its
  own document, and Update in Parent — has been postponed outright, waiting for
  upstream to decide where a part opens when there is no tab to open it into.
  This is that decision, and it is made here so the port has Swift to read.

## The one way a part opens

Every command that opens a part opens a panel. There is no second route, because
two routes to one act means two of everything — menu validation, ⌘W, Esc, what
Find is aimed at, what the active pane is.

What changes its destination:

| Site | Now | Becomes |
| --- | --- | --- |
| `MainViewController.openZoneInNewTab` | sibling tab | fragment panel |
| `minimapMenuOpenZoneInNewTab` | sibling tab | fragment panel |
| `openBytesInNewTabForTool` | sibling tab | fragment panel |
| `ToolHost.openInNewTab` (`Packages/ToolModuleKit`) | the seam's name | `openPart` |
| `UEFITreeProviding.openInNewTab` (`Packages/UEFIImage`) | the seam's name | `openPart` |
| The zone menus' wording, dump block and minimap gutter | menu wording | `"Open Zone …"` |
| `UEFIPresenter.openTitle` (`Modules/UEFITool`) | `"… in New Tab"` | `"Open Decompressed Body"` (bytes inside one: `"Open Decompressed “X”"`) |

**What does not change:** the pane header's own `Open in New Tab`
(`openPaneInNewTab`) and the New Tab drop strip. Those move a whole pane — a
file, with its own bookmarks and its own comparison to be — and a tab is exactly
right for them.

## What it looks like

```
┌──────────────────────────────┐
│▒ File A / File B ▒▒▒▒▒▒▒▒▒▒▒▒│ ← the parent shows above
├──────────────────────────────┤ ← the panel's shadow falls upward
│ NVRAM @0x300000 · bios.bin ⌄ │ ← the pane's header, across the whole panel
│ ┌───────┬──────────┬───────┐ │
│ │ tool  │ hex      │ map   │ │
│ └───────┴──────────┴───────┘ │
├──────────────────────────────┤
│ ( NVRAM ) ( ME body )   dock │ ← folded panels, one pill each
└──────────────────────────────┘
```

The panel is anchored to the dock strip, and its top edge **covers a fifth of
the panes' header**. That overlap is the shape's whole point: enough of the
parent shows to say which file the part came out of, and cutting into its header
is what says the panel is laid *over* that file rather than docked beside it. A
panel you cannot see the parent behind is a tab with a shadow; one that clears
the header entirely reads as a second pane.

The area a panel slides in is exactly the area the panes occupy — below the New
Tab strip and above the dock — so a panel never covers either, and the strip
stays reachable for dragging a panel out to a tab while one is up. In a window
too short for the panel to be useful the peek gives way before the panel does,
and in one shorter still the panel takes what there is.

The header is the pane's own title bar, taken out of the pane
(`FilePaneView.hoistHeader()`) and laid edge to edge above the tool, the dump
and the map: a part is the only file its panel holds, so it is the one name on
the panel, and the tool panel's header does not repeat it or offer a selector.

At most one panel is expanded. Clicking another pill folds the open one down and
raises that one, in one animation.

## The panel is a surface, not a pane

The requirement is that the panel has its own header, its own minimap and its own
tool panel. That is not a pane — it is everything `MainViewController` currently
*is* below the find bar, and all three of those are window singletons today:

- `panelSplit` = `[tools.panel | contentHost | minimapPanel]`, one per window,
  with its divider clamps and persisted widths;
- `MinimapView` draws one or two maps by `mapIndex`, and its entire feed —
  `byteStates`, `matchRanges`, overview rebuild, bookmarks, segments, zones — is
  closures held in `MainViewController`;
- `ToolController` is one per tab, its `boundPane` deliberately never
  re-pointed, and its `owner` typed as `MainViewController` outright.

So the work is to lift that composite out into a **`DocumentSurface`**: the
split, the minimap wiring, the tool controller, and one or two panes. The window's
content becomes surface 0 with its one or two panes; every fragment panel is a
surface with exactly one. `ToolController.owner` becomes a protocol the surface
conforms to — the alerts, the open/save panels and the part-opening the host
does — rather than a concrete controller.

This is the decomposition `TABS_PLAN.md` began when it sorted what is the
window's from what is the tab's, carried one level further: what is the tab's
from what is the *surface's*. It is worth doing on its own merits; `MainViewController`
is 7,482 lines.

| Per surface | Per tab | Per application |
| --- | --- | --- |
| the pane(s) and the active-pane pointer | the dock and which panel is up | settings, theme, file-type registration |
| the minimap, its mode and overviews | the find bar and the toolbar | the Settings window |
| the tool panel and its session | the window's own bookmarks | the menu bar |
| the split widths | the comparison | which files are open and where |
| the bookmark list it reads | | the sandbox's bookmarks |

## Which commands follow the front surface

`activePane` is one computed property read from 63 places. Routing it
through the front surface is one line; the work is auditing those 63 and sorting
them into two lists, which the plan owes before any of it is written:

- **Follow the front surface**:
  - Save, Save As, Revert, Update in Parent, and Close (⌘W);
  - the Edit menu but for Copy to Other Pane: Undo, Redo, Copy, Paste and its
    two forms, Fill, Delete, Select All, Select Block, Insert Mode, caret and
    selection, Save Selection as…;
  - Find, Find Next and Previous, Use Selection for Find, Find in All
    Functions, Go To, Back and Forward;
  - the bookmark commands, Segments and the cuts;
  - the tool-module commands, showing the minimap and its mode.
- **Stay with the window's panes, whatever is up**: New File, File ▸ Open, Open
  Recent, Compare With and the open placement rules (§4.1 — a file opens into a
  *pane*, never into a fragment panel), Append File,
  Insert File at Start, Duplicate, Copy to Other Pane, Swap Panels, the panes'
  layout, the comparison itself with Next and Previous Difference and Same
  Block, Close Pane, the New Tab strip.
- **Files dragged in** while a panel is up: one New Tab zone over the whole
  window (`REQUIREMENTS.md`, §4.3). With every panel folded, the panes' own
  zones.
- **Neither, being the window's or the app's**: New Tab, Close Window, zoom, the
  word size, Annotations. A command of a context menu acts on the pane the menu
  was opened over.

A command in neither list is a bug in this plan, not a judgement call at the call
site.

## The dock is a model

Which panels exist, in what order, which one is up, what folding and unfolding do
— none of that is AppKit. It is a small pure type with unit tests, and it is the
piece the web port takes verbatim rather than re-derives:

```
FragmentDock
  panels: [Panel]        // order is the order they were opened
  expanded: Panel.ID?    // at most one
  open(_:) / expand(_:) / collapse(_:) / close(_:) -> Effect
```

Everything about a pill's look, the slide, and the shadow is the view's. Nothing
about *which* pill is up is.

## Bookmarks

A fragment panel reads **the window's list**, at the part's own offsets (§20.7).

The first version gave every panel a `BookmarkStore` of its own, reasoning that a
part's offsets are its own. That is true of the offsets and false of the marks: a
bookmark is a row of a *file*, and a panel is a window onto that file, not a
different one. A mark put on the ME region in the dump should be on the ME region
in the part taken out of it, and it was not — the two lists could not see each
other, so marking a row twice was the only way to have it marked in both places.

`BookmarkSpace` is the fix and the whole of it: the list, plus where the pane's
byte 0 sits in it. The tab's two panes get it at offset 0 (a mark is an absolute
offset and means the same row in both, §20), and a panel gets it at the part's
offset in its parent — the parent's own plus `sourceRange.lowerBound`, so a part
opened out of a part composes without anyone counting the depth. Every verb is in
the pane's offsets and the translation lives in that one type.

A **decompressed** body is the exception, and it is the exception for the reason
the original decision was reaching for: those bytes are not the file's bytes, so
no offset in them is an offset in the list. Its pane gets no space at all — marks
are neither drawn nor made, the offset menu carries no bookmark block, ⌘D and
⇧⌘D are off, and the Go To form opens with its list closed over a sentence
saying why rather than looking merely empty.

## Tearing a panel off into a tab

A fragment panel that is up is dragged by its header onto the New Tab strip and
leaves for a tab of its own — the same gesture, the same strip and the same
handle a pane is torn off by, because a panel's header *is* a pane's. A folded
one has no header on screen, so its pill is dragged instead: past the header's
threshold it begins the very session the header begins — the panel's pane as
the source, its `dragID` on the pasteboard — so the New Tab strip, another
window and another tab take it exactly as they take the header's drag. A press
on a pill that does not move is a click, chosen on the button coming up. The
pill also carries **Open in New Tab** in its own menu, and the header's menu
carries the same item for the panel that is up. The
mechanism underneath all three is the one that already exists, and is the right
one: `releasePane(at:)` / `adoptPane(_:bookmarks:)` **move** the
`PaneViewModel` object, so the document, the unsaved edits, the undo history, the
segments and the change watcher travel with it, and the file stays open exactly
once (§4.1 rule 6 is never in question).

`origin` is a property of the pane, so **the link to the parent survives the
move**: a part torn off into a tab still knows where it came from and still has
Update in Parent, exactly as a part opened into a tab does today. The panel's own
bookmarks travel as the copy `adoptPane` seeds — at the part's own offsets,
because the tab it lands in is about those bytes and its list is in their
addresses, not the parent file's.

**What leaves the dock is the panel, not only its pane.** `PanelContent` carries
the pane, the marks and the screen: bytes for an ordinary part, or the module's
analysis for a code screen. A code panel torn off into a tab — moved, copied, or
let go on an empty window — arrives as the same code screen, with its function
list, code and hex view; the pane object and its link to the parent still
travel unchanged. Only the surface that draws it is rebuilt.

What leaves the dock is the surface, not the pane alone: its tool session ends
where its pane does (`tools.paneLeft`), and the tab opens the same tool-module
afresh if one was bound — the rule `tearOff` already follows.

**The other direction is not offered.** A pane cannot be dragged into the dock.
A pane holds a file; the dock holds parts of a file that is open in this window,
each with a link back. (A module opened from the analysis server's catalogue is
a panel that never had a parent, DK4; a tab still is not put into a dock.)

## Closing, Esc, ⌘W

- **Esc** with a panel up folds it into its pill. It does not close anything.
- **⌘W** with a panel up closes *that panel*; with none up it closes the tab, as
  it does now.
- Closing a panel that is dirty asks the ordinary save/discard question, and —
  this is the new one — a panel whose `origin.hasChanges(in:)` is true says so:
  the bytes have not been put back, and closing loses them. Same for closing a
  tab that still has pills in its dock.
- A panel whose parent has gone (`origin.state == .parentClosed`) stays in the
  dock. It is a document; Update in Parent refuses it with the message it
  already has.

## A fragment of a fragment

A tool-module opened on a fragment panel can hand over a part of it — a section
inside a decompressed body. That opens another panel in the same dock, whose
`origin.parent` is the fragment's pane. The dock stays flat; the links form the
tree, and Update in Parent walks one step of it at a time, which is what it does
today. Nothing new is needed for this; it falls out of `DocumentOrigin` taking a
`PaneViewModel` rather than a window.

## Animation

Fold and unfold are one animation with one duration, driven by the panel's frame.
`ALSplitView` is not involved — the panel is not a pane of a split, it is a view
over the content area (the rule that every split view is `ALSplitView` still
holds for the split *inside* the panel). The shadow is the panel's own, cast
upward onto the parent.

## What the web takes

The port reads the Swift, as ever. `FragmentDock`, the command routing table and
the closing rules port directly; the surface is React composition rather than a
view-controller extraction, and the drag-out to a tab is `n/a` under D11 — there
is no tab to tear off into, which is one row in `GAPS.md` and not a hole in the
model. D11 itself stays true and gains a sentence: a part opens in a panel, which
is not a tab. G4 unblocks.

## Stages

1. **`FragmentDock`** — pure, unit-tested, no AppKit.
2. **Extract `DocumentSurface`** from `MainViewController`, window content
   becomes surface 0. No user-visible change; the existing suite is the check.
3. **The panel and the dock** — geometry, shadow, animation, pills.
4. **Re-aim the commands**, rename the seam, update `Modules/UEFITool`'s titles
   and tests, and settle the 63 `activePane` sites.
5. **Tear-off to a tab** through the New Tab strip.
6. **Port**, closing G4.

## The panel's own minimap and tool panel

A panel covers the whole content area, the tab's own side panels included, so
there is never a minimap or a tool panel on screen but the panel's. That settles
the interface without inventing any: **the commands follow what is in front**,
which is the rule everything else already follows. The toolbar's minimap button
and the Tools menu sit directly above the panel and act on the map and the tool
you can see; fold the panel and they mean the tab's again, each side keeping its
own.

What a panel opens with: **the minimap the tab has** — someone who works with
the map on wants it on the part too, and a part is exactly where a map earns its
place — and **no tool panel**, because running a parser over every part that is
opened is work nobody asked for and *which* tool is a choice.

Side-panel widths are the tab's, shared. A map that changed width as a panel was
folded and raised would be a jump for no reason.

Neither takes the window's width with it: a panel opens its map and its tool
inside the area it was given. A window that grew because something inside a
panel over it opened would be the window moving for something that is not the
window's.

## The dock belongs to any tab

> Approved by the person on 2026-12-23. The dock must not depend on the dump
> tab; it is written so that it works in any tab. The first
> tab to need it besides the dump's is Analysis Server, whose **Open with Code**
> opens in a dock over that tab.

### The rules

- **DK1. One dock, any tab.** The dock is a component a tab puts over its
  content: the strip with the pills, the area the panels slide in, the panels,
  the New Tab strip a panel is dragged to, and everything a panel does. It
  behaves the same in every tab. Nothing in it names the dump tab.
- **DK2. What a panel needs is the dock's.** The pane view, its menus and
  status bar, the Find bar, the map and the tool panel, the notices, the
  questions on closing, opening a part or code out of a panel, and the notes on
  the code it shows.
- **DK3. What the dock asks of its tab** is one small protocol, `PanelDockTab`:
  - put this panel in a tab beside you, if you can;
  - your own list of marks, if you have one;
  - your own panes, if you have any: the active one, the one a part came out
    of (to show it or write back to it), the comparison the map asks about;
  - the window: for sheets and alerts, and its width when a map or a tool panel
    opens;
  - the tab's one history of jumps: the place your own panes are at, whether a
    place is reachable, go to it. Panels and panes share it, so Back goes from a
    panel to the dump place before it, as it does now;
  - the tab's one follower of the code store, with which the tab's own code
    screen and the panels both register;
  - take the keyboard back: the last panel folded;
  - the front panel changed: redraw your toolbar.

  A tab with no marks and no panes answers "none", and is a full host. No part
  of this is optional in a signature: a panel wired without its tab must not
  compile.
- **DK4. A panel without a parent** is one whose pane never had an origin — not
  one whose parent has closed. A module opened from the catalogue is such a
  panel: no link button, no Update in Parent, no question about bytes not
  returned. In a tab with no list of marks it has a list of its own, which
  leaves with it when it is moved to a tab. A tab still cannot be put into a
  dock.
- **DK5. Commands go to the front panel in any tab.** Which ones, "Which
  commands follow the front surface" above says; this adds no second list.
  - **The route.** The commands of a pane are handled by a responder of its
    surface. The controller above both the tab's content and its dock forwards
    an action, and the question whether it is enabled, to the front surface:
    the menu, the shortcuts and the toolbar go the same way. The responder does
    not answer a command it does not handle, so that goes on up the chain, and
    never enables one. A text field with the keyboard still answers Copy, Paste,
    Select All and Undo first, as now.
    A tab with no panes of its own answers for these commands only while a
    panel is up: with none there is nothing to forward them to.
  - **The keyboard.** While a panel is up, what it covers does not have the
    keyboard: raising takes it, and neither a click nor Tab gives it back. Where
    Tab reaches a covered pane of the dump tab today, this changes that, and it
    comes with stage 3.
  - **Esc** closes the panel's Find bar first, then folds the panel. **⌘W**
    closes the panel; with none up, the tab.
  - A command that needs File A or File B is disabled in a tab that has none.
- **DK6. One panel per module and parent.** Code already open in this tab's
  dock over the same pane is raised where the reader left it, not opened twice;
  without a parent, one panel per module. The same module in File A and in File
  B is two panels, as now.

### In the Analysis Server tab

- **DK7.** **Open with Code** — the card's button, the row's menu, a double
  click — opens the code panel in this tab's dock, over the tree and the card,
  over the line of the connection's state too, as a dump's panel lies over the
  panes' headers: the shade covers it, and the panel ends as high as it does
  over a dump. Folded, it is a pill, and the catalogue is there as it was.
- **DK8.** The panel leaves for a tab of its own as from a dump: the header's
  button, the pill's menu, or dragged to the New Tab strip of this tab or of
  another window. That it came from the catalogue goes with it
  (`PanelContent`), into a copy too: such a tab is not kept in the session, as
  before.
- **DK9.** A lost connection closes nothing: a panel holds its module's bytes
  and code. The catalogue goes on being updated under a panel.
- **DK10.** Closing the tab closes its panels, as closing a dump's tab does.
  An edited panel is asked about first; so it is by a quit, and by leaving a
  project, which ask about what the session or the project does not hold.
  The window itself is one for the app and lives on, so the panels are let go
  as the window closes, however it is closed: opening the tab again, or another
  project, finds none. So are the records still waiting for the server (DK11)
  and an Open with Code still reading its module.
- **DK11. The session.** The tab's panels are written with it.
  - **What.** The module's SHA-256, its code screen (`CodeScreenState`: the
    analysis, the place, ASM or C), its marks, and which panel was up. Not its
    bytes, which are read again from the store.
  - **Without a token** the tab is passed over (`CATALOG.md`, C12) and its
    panels are dropped, in a session and in a project alike.
  - **Not at hand.** A panel whose module cannot be read at launch stays in the
    tab's record and is written again with every snapshot until it opens. It
    opens when the server answers, as a pill, not over what the reader is
    doing. Closing the tab drops it. A module whose analysis is gone opens as
    bytes, as a code panel does today.
  - **The format.** Added optional fields of `AppTabState`: the version stays.
    An older build opens the tab without its panels, and writes the session
    without them.
- **DK12. The agent** sees a panel of any tab: `documents`, `focus` and
  `open_code` list and raise it as they do a dump's part. What looks for a
  panel across the app — the agent, a drag, the Annotations — asks the
  registry of docks, not of dump tabs.

### Stages

Each is committed when the existing tests pass; 1 and 2 change nothing the
reader sees.

0. **An existing slip, on its own.** The minimap's overview switch acts on the
   tab's map under a raised panel; it follows the front surface.
1. **The dock on its own.** `FragmentPanels` is the component: it owns the
   strip and the area, and the panel's wiring and closing move into it out of
   `MainViewController`; `PanelDockTab`; the registry of docks, for drags (the
   agent and the Annotations ask it from stage 4).
   `DocumentSurface`, the Find bar, the map, the tool controller,
   `PaneToolHost` and the code screen's wiring ask small protocols instead of
   `MainViewController`. The pane's menus stay built by the tab until stage 2,
   which moves their actions.
2. **The commands.** Those that act on the front pane, their validation and the
   pane's menus move to the surface's responder, used by the dump tab for its
   own panes and by the dock for its panels. Those about two files stay with
   the dump tab.
   Done 2026-12-23: `SurfaceCommands`, `PaneDialogs`, `PaneMenus`, `TabHistory`
   and the extensions of `SurfaceHost`. Close (⌘W) stays each tab's method and
   asks the dock first (`closeFront`): a tab may have no front surface.
3. **Analysis Server.** The dock over the tab, Open with Code into it
   (DK7–DK10), its toolbar, the help in four languages, `CATALOG.md` C12.
   Until here the New Tab strip stays the dump tab's; now it becomes the
   dock's (DK1), with the modal helper the closing questions use. A list of
   marks the dock makes for a panel, in a tab with none, is one the dock
   listens to: a mark added there is drawn at once.
   The tab registers its dock itself, and its own strip has a way up when a
   panel is dragged: neither comes from the list of dump tabs.
   Whoever has a part's parent on screen (`hostShowing`, `revealOrigin`) is
   asked of the registry of docks too: a parent whose panel stands in this tab
   is in no dump tab.
   Back and Forward work with every panel folded, as in the dump tab: they
   raise the panel the place is in. The tab has no pane of its own to start
   from, so `TabHistory` needs a start without one.
   `panesMoving(with:)` answers nothing there: the dump's menu reads it as
   "there is another pane to copy into". `unsavedName(for:)` collects the names
   in use from the dump tabs' panes; it is shared, not written a second time.
   Done 2026-12-23: `AnalysisServerViewController+Dock.swift` over
   `PanelDockTab+Shared.swift`, the answers every tab with a dock gives alike.
4. **The session and the agent** (DK11, DK12), with a fixture of the added
   fields.
   Done 2026-12-23: `AnalysisServerViewController+Session.swift`,
   `AppTabState.codePanels`, `CodeScreenState+Screen.swift`; `AgentDesk` asks
   the tabs with a dock, the server's only while it is open. A panel comes back
   up only when its module was already on this Mac and nothing else is up.

Cases that fail before the code:
- a dock in a tab that is not a dump's opens, folds, raises, closes and tears
  off a panel;
- there, with the covered list as first responder: Find, Copy, Select All, ⌘W
  and Esc reach the panel, and are enabled as over a dump;
- Back from a panel returns to the dump place before it;
- the same module is raised without a parent, and is two panels over File A
  and File B;
- a panel dragged from this dock to another window's New Tab strip arrives,
  and is not written to the session;
- another project finds the tab with no panels;
- the tab closed with a panel waiting for the server: the server answers, and no
  panel appears;
- the session brings back two panels with their marks, and keeps one whose
  module is not at hand through a second snapshot;
- `documents` lists a panel of the Analysis Server tab, and `focus` names it.

The dump tab's own tests stay as they are.

## Open questions

- Is there a keyboard route to the dock — ⌃1…⌃9 by position, say — or is it
  pointer-only in the first cut?
- The gutter's own menus on a panel's map — Select Zone, the segment commands —
  are off for now: they are menu actions addressed to the tab, and pointing them
  at a surface is its own change.
