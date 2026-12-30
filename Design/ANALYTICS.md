# Usage statistics

What ByteRipper may report about how it is used, and how. This file is the
contract: the macOS app implements it in `Packages/Analytics`
(`AnalyticsEvent` is the list below, in code), and the web edition ports it
word for word — the same event names, the same properties, the same values —
so the two editions' numbers can be read side by side in one PostHog project.

## Why

To see which functions are used and how: which tools, which commands, from the
menu or by key, on what sizes of dump, in which language and from which
country — on macOS and on the web, where most users are.

## Rules

- **On unless switched off.** No question is asked; statistics are sent from
  the first launch. Settings ▸ General switches them off (web: the same switch
  in its Settings); switched off, the SDK is not started — no identifier is
  written, nothing touches the network. Switching off opts the SDK out,
  deletes its folder (the installation's identifier, the events not sent
  yet) and closes it — not `reset`, which asks for feature flags under a new
  identifier at once. The help page says so.
- **Two requests, no more.** The events, in batches, and once a launch the
  project's configuration (`/config`), which says whether crashes are wanted.
  Feature flags are never asked for (`preloadFeatureFlags = false`): the app
  has none, and the request would carry the identifier.
- **A closed list.** Every event is a case below. A value is an identifier of
  the app's own (a `MenuCommandID`, a tool-module identifier, the name of one
  of the app's agent tools), a bucket, a count, or a flag. Never a file name, a
  path, a byte, an address, a search text, a note, a bookmark name, a field's
  contents, a font's or a client's own name, a server's address, or anything an
  agent reads or writes. An
  identifier is checked (`[a-z0-9._-]{1,64}`, a command also `menu.`-prefixed)
  and an event that fails is dropped, not sent.
- **No person.** Events are sent with `personProfiles = .never` (web:
  `person_profiles: 'never'`). An installation is a random identifier and
  nothing else: no name, no e-mail, no account.
- **Location, not address.** GeoIP stays on — the country is wanted (Russian and
  German are the app's other languages). PostHog's GeoIP stores more than the
  country: approximate coordinates, and where it can tell them the region, the
  city and the postal code. The help and the settings say so. The PostHog
  project discards the client IP (Project settings ▸ "Discard client IP data"),
  so the address is not stored.
- **Crashes** are reported as `$exception` at the next launch (macOS: the
  SDK's crash reporting; web: exception autocapture). Before one is sent,
  every path in it (one that starts a word: `Swift/Array.swift` stays) and
  everything in quotes, curly or straight, is replaced, and a binary image
  keeps only its file's name (`PostHogSink.redactingPaths`): an exception's
  reason can name a dump, an image's path the user's home. A folder's name
  may hold spaces (`USB DISK`); a file's may not, or the sentence after the
  path would go too — `/a/bios backup.bin` leaves `backup.bin`. A bare name
  with no path and no quotes cannot be told from a word and stays; the help
  promises paths, not names.
- **No session replay, ever.** It would record the hex view, i.e. the dump.
  On the web also no autocapture of element text, and no heatmaps over the
  panes.
- A command repeated within 2 seconds — a key held or tapped through matches —
  counts once. So do a step through the matches in the same direction
  (`find_step`) and a click on a row of the results table
  (`search_results` `row_clicked`).
- A count is a bucket (`CountBucket`): the number itself from `0` to `10`, and
  `over_10` above. The agent's tool calls are the one exact count.

## Super properties (on every event)

| Property | Values |
|---|---|
| `edition` | `macos`, `web`, `windows` (the web edition's desktop build) |
| `app_language` | `en`, `ru`, `de` — the interface's language, not the system's |

The SDK adds its own: app version, OS and version, and on macOS the app
lifecycle events (`Application Installed`, `Application Updated`,
`Application Opened`, `Application Backgrounded`).

## Events

| Event | Properties | When |
|---|---|---|
| `command_used` | `command`: the `MenuCommandID` (`menu.edit.find`, `menu.tools.dev.maxik.tool.fit`); `via`: `menu`, `key` or `toolbar` | A command of the menu bar is given. macOS: `NSMenu.didSendActionNotification`; items with no `menu.` identifier are not commands. `key` is any keyboard: the key equivalent, or an open menu walked with the arrows and Return. `toolbar`: a button of the window's toolbar whose action is a menu bar command's (Back, Forward, Go To, Find, Segments, Annotations, the differences, the pane layout, the minimap) — counted as that command. An item chosen from the toolbar's overflow menu (») is not counted. |
| `file_opened` | `size`: `up_to_1mb`, `up_to_4mb`, `up_to_8mb`, `up_to_16mb`, `up_to_32mb`, `over_32mb` (MiB, inclusive); `comparing`: true when both panes hold a file once this one is open | A file is opened into a pane by the user (Open, drop, Open Recent, Finder). Not a reload of the same file, not a workspace restored at launch, not a file an agent opens (`Analytics.withoutRecording`). |
| `tool_opened` | `tool`: the tool-module identifier (`dev.maxik.tool.fit`, `dev.maxik.tool.me-analyzer`, `dev.maxik.tool.uefi-structure`); `via`: `menu`, `key` or `toolbar` (the Tools pull-down in the window's toolbar) | The user chooses a tool for a tab. Not a tool an agent or a restored workspace opens. The toolbar's rows carry the Tools menu's command identifiers but are not counted as `command_used`. |
| `tool_action` | `tool`: as above; `action`: the module's name for what was done; `option`: which one, where there are several; `on`: what a switch was set to | A control inside a tool-module is used — the list below. Reported by the module itself, which links the `Analytics` product (the events, no SDK). |
| `find_used` | `kind`: `pattern` (hex bytes, masked or not), `smart` (Smart Search), `code` (text in the code panel). `pattern` also `masked`: whether the pattern has `??`. `smart` also `smart_as`: `hex`, `guid` or `text`, what the text was taken as (the attempt that found the match, or the first one tried when nothing was found); and `encoding`: `hex`, `guid`, `ascii`, `utf8`, `utf16le`, `utf16be`, the encoding of the first match, or `none` | A new search from the Find bar: Return, ‹ ›, ⌘G, or the results button when the field holds text not searched for yet. A Smart Search is counted when its pass ends, so it knows what was found; a pass cancelled before it ends — the text edited, another search started — is not counted. From the results button with only one encoding to try, `encoding` is that one. In the code panel, every press of Return. |
| `find_step` | `direction`: `next` or `previous` | ‹ ›, Return or ⌘G step through the matches of the search in hand. Repeats in the same direction within 2 seconds count once. A press of ⌘G or of Find Next in the menu is also a `command_used`. |
| `search_results` | `action`: `shown` (the results table comes up) or `row_clicked` (a row of it chosen) | The Find bar's results table. A row clicked again within 2 seconds counts once. |
| `note_action` | `action`: `add` (an annotation made by hand: the offset menu's or the Code panel's Add Annotation…), `move` (a card dragged to another place in the list), `delete` (cards removed in the window), `reveal` (a card's place in the file shown), `window_opened` (the Annotations window from its toolbar button or the Window menu) | Something done by hand with the annotations. What an agent does with them is in `mcp_tool_calls`. `window_opened` from the menu or the toolbar is also a `command_used`. |
| `mcp_tool_calls` | `tool`: the name of one of the app's agent tools (`uefi_find`, `annotate`); `calls`: how many times it was called, a number; `client`: `claude-code`, `codex`, `cursor`, or `other` for any other MCP client — the kind, never the name the client gives | A summary of the agent's tool calls: one event per tool and client, every 10 minutes when there were calls since the last one, and at quit. Never the arguments or the answer. The installations that send any are the ones that use an agent. |
| `settings_state` | below | Once a launch, after the workspace is restored. |
| `help_page_viewed` | `page`: the topic's id (`usage-statistics`, `tool-uefi`), or `term.<id>` for a glossary entry (`term.fpt`); `via`: `button` (a `?` in a panel, a form or a dialog), `menu` (the Help menu), `popover` (a term popover's Open in Help or a link in it), `contents` (the window's contents list), `search` (a result of the window's search), `link` (a link in a page), `history` (Back or Forward) | A page is shown in the help window at the user's doing. Not the first page the window opens on by itself, nor the row the window selects in the contents for a page it shows. Moving through the contents or the search results with the arrow keys shows, and counts, each page passed. |
| `help_term_viewed` | `term`: the glossary entry's id (`fpt`, `utfl`) | A term popover is shown by the `?` beside a panel's detail list. |

### `settings_state`

| Property | Values |
|---|---|
| `language_explicit` | true when a language is chosen in Settings, false when the system's is followed |
| `theme` | `system`, `light`, `dark` — what Settings ▸ Appearance says |
| `appearance` | `light`, `dark` — what is on the screen |
| `session_restore` | Settings ▸ General ▸ Reopen the workspace at launch |
| `agent_enabled`, `agent_edits`, `agent_launches_app` | Settings ▸ Agent: agents may connect, may edit, start ByteRipper |
| `agent_kept_dumps` | Settings ▸ Agent ▸ Dumps kept open, a number |
| `review_readiness`, `new_marks` | Settings ▸ Code Analysis ▸ Display |
| `layout` | `left_right`, `top_bottom` |
| `word_size` | `1`, `2`, `4`, `8` |
| `warn_shifting_edits`, `undo_history_mib`, `undo_steps` | Settings ▸ Editing (`undo_steps` 0: unlimited) |
| `patterns_scope` | `local`, `shared` — whether the favourite patterns are kept in a shared folder |
| `patterns_count` | the favourite patterns, a bucket |
| `notes_by_person`, `notes_by_agent` | the annotations, by who made them, buckets |
| `project_open` | whether the launch opened a project |

### `tool_action` by tool

Counted where the user acts — the click, the key — never in the model code
an agent, a restore or a test also runs.

| Tool | `action` | `option` / `on` | When |
|---|---|---|---|
| all three | `details_expand` | — | The detail list's large view is opened: its expand button or Space (`ToolDetailPane.onQuickLookOpenedByUser`). |
| UEFI Structure | `node_search` | — | A search of the tree by name, GUID or type with a query other than the last one counted in this panel — other text, or the same text with another type; Return or ⌘G stepping through the matches of one query counts once. |
| | `content_search` | — | Find All in Contents mode: its button, Return, or ⌘G, which runs it again. |
| | `dmi` | — | The DMI button. |
| | `reveal_in_tree` | `button` (the title row's), `dump_menu` (the dump's right-click Show in Tree) | |
| | `filter` | `empty_padding`, `superseded_entries`; `on` | A filter of the tree's filter menu is switched. |
| | `open_panel` | `node`, `body` (right-click Open), `double_click`, `code`, `decoded_block`, `unpacked`, `decompressed` (the other right-click Opens), `search_result` (a Contents result) | A node opens as a fragment panel. |
| FIT | `show_target` | `double_click`, `menu` | An entry's target is shown in the dump. |
| | `add_microcode` | — | The Add Microcode button (opens the form). |
| | `replace_microcode`, `remove_microcode` | — | The row's right-click items. |
| | `cpuid_info` | `panel`, `form` | The processors popover of a CPUID. |
| | `form_search` | `cpuid`, `model`, `sspec` — the field the rows found matched (`MicrocodeCatalogue.matches`); `mixed` when they matched by more than one; `no_match` when nothing was found | A search in the form, counted once the typing settles (1.5 s after the last key, or at once when the form is confirmed before that). Settling again on the same text is not a second search. |
| | `form_only_in_image` | `on` | The form's "Only CPUIDs in this image" box. |
| | `form_choose_file` | — | The form's Choose File (your own microcode). |
| | `form_add`, `form_replace` | — | The form's confirm button (or Return, or a double click), by the form's mode — whatever its title reads. |
| ME Analyzer | `view` | `summary`, `configuration`, `full_info` | The view chosen with the segmented control. |
| | `setting_info` | — | The information popover of a setting in Configuration. |
| | `clean` | — | The Clear ME button (before its question). |
| | `clean_choose_file` | `intel`, `oem` | A file was chosen in the Clear ME dialog for the settings the region lost, fit or not: Intel's, or the OEM's. Each choice counts. |
| | `clean_result` | `done`, `cancelled`, `refused`, `failed` | How a Clear ME begun by its button ended: written; closed by the user, also because the file it asks for was not at hand; the dialog said why it cannot be done; agreed to, and not written (the file changed meanwhile, or the write failed). |
| | `unlock` | — | The Unlock FD button (before its question). |
| | `unlock_result` | `done`, `cancelled`, `refused`, `failed` | The same for Unlock FD. |

Adding an event: a case of `AnalyticsEvent`, a row here, and a test. Renaming
one breaks the history in PostHog — add a new name instead.

The help page `usage-statistics` tells the user what *kinds* of data are sent
(commands, file size class, tools, the results of the tools' edits, kinds of
search, help pages read, annotations, settings, the agent's tools, versions and
location, crashes) and what never is; it does not list events. It changes only when an
event sends a kind of data its list does not name yet — then in every
language, as any help edit. An event that only adds another command, tool or
search to the kinds already named leaves the help alone.

## The website

The site (`Site/`) sends its own events to the same project, with
`edition: "site"`: `$pageview`, `$pageleave`, `film_started`, `film_watched`,
`download_clicked` (`Site/README.md`, "Statistics"). They are not the app's and
are not cases of `AnalyticsEvent`. The site keeps nothing in the
browser (`persistence: "memory"`), so its events count visits, not people.

The app's dashboard leaves the site out with a filter of its own (`edition` is
not `site`), so its insights need none. An insight read outside that dashboard,
or put on a new one, needs the filter.

## Configuration

`ByteRipperApp/App/UsageStatistics.swift`: the project token (`phc_…`, public
by PostHog's design — it can send, not read) and the host,
`https://eu.i.posthog.com`. An empty token is a build that sends nothing. A
Debug build never sends (`UsageStatistics.buildSends`): only a Release build
counts as use. The test host never sends.
