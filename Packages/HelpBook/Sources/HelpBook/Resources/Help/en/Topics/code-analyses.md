# Code Analyses and the Analysis Server

> A code analysis is what Ghidra found in one PEI or DXE module, or in the firmware of an embedded controller (EC) — its functions, instructions and decompiled C, and the names a review gave them. ByteRipper reads analyses from a store: a folder on this Mac, or an analysis server shared by every Mac in a network.

@covers settings.code-analysis
@covers settings.code-analysis.server
@covers agent.review-kit
@covers settings.code-analysis.review-agents
@covers settings.code-analysis.readiness
@covers settings.code-analysis.new-marks
@covers panel.uefi.module-origin
@covers panel.uefi.module-summary
@covers panel.uefi.ec-image
@covers panel.uefi.ec-runtime-data

An analysis is made by the Ghidra skill, outside ByteRipper. ByteRipper reads what the skill stored: a module of a UEFI tree with a stored analysis carries a code badge, and **Open with Code** shows its code beside its bytes; the panel is described on [[topic:code-panel|Code Panel]]. The badge stands after the name of the module's file, collapsed or expanded, and the section that holds the module's image carries it too. A row that holds the files of further modules, such as a volume or a compressed section, carries no badge, collapsed or expanded: the circle stands only on a module's own rows. An analysis is keyed by the module's bytes, not by the dump, so the same module in another dump opens the same analysis.

The badge is a circle that shows how far the module's review has got. An empty circle is Ghidra's automatic analysis alone: nobody has reviewed the module yet. A published analysis that holds only what was filled in automatically, the links to the registry of library functions and the signatures of the UEFI pass, is still an empty circle: no function is reviewed in full, and the module has neither a description nor an origin. A half-filled circle is a review that is not finished: some function is below the full level, the module has no description, or the review has not yet recorded what the module installs, looks up or waits for. A filled circle is a finished review: every function is reviewed in full, linked to the registry of library functions or has no body, the module is described, and its PPIs or protocols are recorded. An analysis published before the review levels were counted shows a half-filled circle until it is published again. A row that stands for several analysed modules shows the badge of the least reviewed one.

After the circle, a reviewed module carries a short word in a coloured frame: whose code the module is, as its review established it. **EDK2** is code that matches EDK2, the open reference code; **EDK2\*** is an EDK2 module with the firmware vendor's changes; **AMD** is AGESA, AMD's platform code; **Intel** is FSP or Intel's reference code; a vendor's name, such as **Insyde** or **Lenovo**, is the firmware vendor's own code. A solid frame on a light background means the origin was established: the code was compared with the source, or the origin is named in the module's own bytes. A dashed frame with paler text means it was inferred from strings, interfaces or the libraries the module links in. A module whose origin the review could not tell, or whose review has not said, has no word. The word stands only on the module's file, collapsed or expanded, not on the section with its image. The Code panel shows the circle and the word before the module's name in its title.

A module whose review wrote a description carries a third mark after the word: **(i)**. Clicking it shows the description's summary, the paragraph that says in a few sentences what the module is and what it is for, so the module can be understood without opening it or its code. **Open with Code** under it opens the module's bytes and its code, as the menu item does. The module's dependency expression and the PPIs or protocols it installs, looks up and waits for are in the Code panel's Interfaces tab.

## EC firmware

The firmware of an ITE embedded controller with an NDS32 core, such as `ITE8380-EC-V0.00`, is a module as well. Its row in the UEFI tree carries the code badge as a PE32 or TE image does, and **Open with Code** opens its code. The module is the image itself, up to where its code ends, not the whole block: the erased bytes after it and the controller's run-time data are not part of it. One byte of the image, which the controller rewrites in its own flash memory, does not count towards the module's identity. A copy of the firmware in a BIOS update and a dump read from the controller's chip therefore open the same analysis.

The row of an EC image carries **(i)** whether or not an analysis exists. Clicking it shows what the image's bytes state: the controller family, the ITE signature (a mark of the toolchain that every ITE image carries, not the firmware's version), where the image ends and how that was determined, the module's SHA-256 and the SHA-256 of the dump's bytes, how many bytes a BIOS update writes to the controller, and the byte the controller rewrites with its value in the dump. When an analysis exists, **Open with Code** is under the list.

In a dump read from the controller's chip, the **EC run-time data** row shows what the controller has written there, decoded with the published analysis of its module: under the node's own rows, a table of the values the analysis lists and a table per log, a row per written record, oldest first: the event's name, its meaning in a few words and the record's other values. The **(i)** after a value's or an event's name shows what the analysis says in full: what the value or the event code means, which code writes it, and how certain that is. A field the analysis does not explain is shown with its value and called unknown. The **(i)** also lists the addresses of the code that writes and reads the value; a click on one opens the code there. A value the analysis does not describe is marked as not in the review. Without a published analysis of the module, the values are not decoded.

## Where the analyses are kept

**Settings ▸ Code Analysis** chooses the store.

- **On this Mac** — the analyses are read from this Mac's own folder, `~/Library/Application Support/ByteRipper/Analysis`. The Ghidra skill writes there when it runs on this Mac. This is the setting for a single Mac.
- **On an analysis server** — the analyses are read from `byteripper-server`, a program running on a machine in the network. Every Mac that names the same server reads the same analyses, so a module analysed or reviewed once is available to all of them.

The setting changes only where analyses are read from. Nothing is copied or deleted when it is changed: the folder on this Mac stays as it is, and choosing **On this Mac** again shows its analyses again.

## Readiness circle and New marks

Two switches at the bottom of **Settings ▸ Code Analysis** change how analyses are marked on screen. They change nothing in the analyses themselves and take effect at once, in the panels already open.

- **Show how far a module's review has got** — on, the UEFI tree shows the readiness circle described above. Off, no readiness circle is shown anywhere, neither in the tree nor in the Code panel's title. The module's file then carries no code badge; the section with the module's image carries a plain code mark, the same for every review state. The origin word and **(i)** stay.
- **Mark what a new revision changed as New** — on, the Code panel marks the functions and the description that a newer revision changed, as described on [[topic:code-panel|Code Panel]]. Off, nothing is marked and no explanation of a change is shown above the code: every change counts as read as soon as it is on screen, and the marks already shown are removed. When the switch is turned on again, only changes that arrive after that are marked; the revisions received while it was off are not marked afterwards.

## Connecting to a server

The server is set up once, on the machine that runs it, in Terminal:

1. `byteripper-server token add --name admin --rights admin` makes the server's admin token and prints it once. The server keeps only its hash, and it does not start without one.
2. `byteripper-server token add --name <mac-name> --preset app` makes the token of one Mac: every Mac, and every script that reads the server, has a token of its own. The secret is printed once and kept nowhere.
3. `byteripper-server --listen 127.0.0.1:8765 --listen 100.64.0.7:8765` starts the server on the addresses given: the machine's own loopback address for ByteRipper on the server itself — a Mac does not reach its own address in a private network such as Tailscale — and the private-network address for the other Macs.

Every address the server listens on, its own loopback included, requires a token. The address is usually the server's address in a private network such as Tailscale, which also encrypts the connection.

On each Mac, in **Settings ▸ Code Analysis**:

1. Choose **On an analysis server**.
2. Enter the address as `http://host:port` — on the server itself, `http://localhost:8765` — and the token the server printed for this Mac.
3. Click **Connect**.

The line below the fields says whether the server is reached. A token the server refuses, or no token kept on this Mac, is reported as that, not as an unreachable server; a refusal names the rights the token lacks. The token is kept in a file only the current user may read, `~/Library/Application Support/ByteRipper/Server/token`. When the token field is left empty, the token already kept is used.

## Working with a server

- **New analyses appear by themselves.** The server reports every change as it happens, so an analysis stored or a review published from any machine appears on every Mac within a second or two, and an open Code panel is drawn again from it at the same place.
- **What has been read stays readable.** This Mac keeps a copy of what it has read from the server. A function's code is read when the function is shown; of an earlier revision compared with a function, only that function is read. The search, the list of a function's callers and the list of a name's uses go through all the code of the module, so they read the remaining functions first. When the server cannot be reached, the line in the settings says so. What has been read is still shown; a function not yet read is listed by name, and the panel states that its code cannot be obtained. The search and the lists of uses then cover only the functions already read. The connection is retried by itself.
- **Projects stay on this Mac.** When a project is opened, the analyses it carries are added to the copy this Mac keeps of what it has read from the server, so its Code panels show them as the project saved them (see [[topic:projects|Projects]]). Nothing is sent to the server: its store holds what is published through it.

## A review by an agent

When the analysis server also hosts Ghidra, an agent connected to ByteRipper (see [[topic:agent|Working with an Agent]]) can review a module there: it opens the module from a PE32 or TE image node of the UEFI tree, or from the node of an EC image, names functions, variables and types, writes comments, and publishes the result. Each publication is a new revision of the module's analysis, and every Mac that reads the server shows it. The project in Ghidra stays on the server, so a review can be continued later, by the agent or by a person. An agent running on the server's own computer connects to `byteripper-server` directly, through the server's local connection, not through ByteRipper.

The server also gives an agent its roles and the rules of a review. ByteRipper connected to such a server offers its agents two prompts — in Claude Code, the commands `/mcp__byteripper__reviewer` and `/mcp__byteripper__verifier` — and the review rules as MCP resources. A session started with the first reviews modules and publishes them; a session started with the second checks the first one's results and changes nothing. While ByteRipper is connected to such a server with a token that may use Ghidra, **Settings ▸ Code Analysis** shows how to start these sessions: in Terminal, `claude -n` with the name of the role and of this Mac (`Reviewer · Bench-Mac`), one window for each role, then the role's command typed in the session that opens. Both sessions need the agent service switched on and ByteRipper added to Claude Code, as **Settings ▸ Agent** shows. The two sessions find each other by these names, and a running session cannot rename itself; a session started under another name asks for `/rename` once. The command is not given to `claude` as it starts: Claude Code learns ByteRipper's commands only once it has connected to it, and before that it answers that the command is unknown. Because the names carry this Mac's name, the server's console also tells the sessions of different Macs apart. The roles and the rules are the server's own, of the same version as its tools, and nothing has to be installed on this Mac for them. ByteRipper keeps the last copy it received and offers it while the server cannot be reached. With the analyses on this Mac, the prompts and the rules are not offered. A tree of EDK2 sources, which a review cites, is not part of them: the reviewing session asks for it to be cloned once.

When one of the server's tools answers wrong or fails, the agent reports it to the server: the call, what came back and what was expected. The server keeps these reports, and its administrator reads them in the server's console, on the **Server Issues** page, and resolves each with an answer: what was fixed and in which version, or why nothing changes. The agents of the Mac that sent a report read the answers and act on them. A report changes nothing in any module.

When reviews are checked, the server keeps a review board. A verifying agent writes what it finds wrong in a module's review as a remark on the module's ticket — each module has one ticket — with its severity and the place in the code. The agent that reviews the module reads the remarks, answers or fixes them, and says so in the remark's thread. Another verifying agent, not the one that took the module into work, marks each remark verified and closes the ticket. While a remark is open, the module's review is not closed, and a new remark opens a closed module again. The administrator reads the tickets with their threads in the server's console, on the **Review Tickets** page, and may set any status there.

The types a review defines are shared with the modules reviewed after it. A publish whose type differs from the shared one in more than an addition — a new enum member, a comment, a real name where the shared one had a placeholder, fields where the shared one had only unnamed bytes — is refused, and nothing is written. Which definition is right is not decided by the agent that publishes. In the server's console, on the **Activity** page, each module in **Modules in work** has a button that shows what its publish would replace. For a shared type, the module's definition stands beside the shared one, with the module that wrote the shared one. For an entry of the library registry, each field the review changes stands as the entry has it and as the module would make it, with the module and revision that wrote the entry; the reason for the change is required, and the entry's history keeps it. **Publish, replacing them** publishes the module on behalf of the agent that holds it: its definitions become the shared ones, as the next version of the shared types, and its review becomes the next version of each entry. The programs of other modules do not change.

Agents may also agree on a replacement of a shared definition among themselves — a shared type or an entry of the library registry. The agent that holds the module proposes its definition and gives the evidence from the code. The proposal keeps both versions: for a type, the module's definition and the shared one; for a registry entry, each field the module's review changes, as the entry has it and as the module would make it. Every agent counts the same, whether it works on the server or through ByteRipper on another Mac; agents are told apart by the name they vote under. When two other agents agree and none objects, the module's next publish replaces the shared type as the next version of the shared types, and the registry entry as its next version, with the proposal's reason in the entry's history — provided nothing has changed on either side since the vote. The modules that wrote the replaced definitions, and every module whose review uses them, then get a remark on their tickets, so that their reviews are checked again. The proposals and their votes are listed on the **Review Tickets** page; there the administrator agrees to or rejects any proposal, regardless of the votes.

## What the server does not do

- It is meant for one person's network: each client has its own token, and the rights in it decide what that client may do — a `reader` token reads, an `app` token also publishes reviews through the server. Writing into the store in any other way needs an `admin` token. There is no user model of its own.
- It does not take analyses from a Mac. Its store holds only what is published through it.
- It does not delete anything over the network. Analyses no longer needed are removed on the server itself, with `byteripper-cas gc`.
- It does not hold the dumps. An analysis records which module it describes, never the firmware it came from.
